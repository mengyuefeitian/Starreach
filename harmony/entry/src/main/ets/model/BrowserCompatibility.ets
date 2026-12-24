export function cleanUserAgent(value: string): string {
  if (value.length > 512 || /[^\x20-\x7e]/.test(value)) {
    return '';
  }
  return value.trim();
}

// 网页内部协议和能读本地内容、执行脚本的协议，一律不交给系统
const INTERNAL_SCHEMES: string[] = ['http', 'https', 'about', 'javascript', 'data', 'file', 'blob', 'content',
  'resource', 'chrome', 'arkweb', 'view-source', 'ws', 'wss', 'intent'];

/** 链接要交给其他应用时返回用于提示的应用名称，否则返回空串。 */
export function externalAppName(address: string): string {
  const match = address.match(/^([a-z][a-z0-9+.-]*):/i);
  const scheme = match ? match[1].toLowerCase() : '';
  if (!scheme || INTERNAL_SCHEMES.includes(scheme)) {
    return '';
  }
  return scheme === 'store' ? '应用市场' : scheme === 'tel' ? '电话' : scheme === 'mailto' ? '邮件' : '其他应用';
}

export interface CustomUserAgent {
  title: string;
  ua: string;
}

const MAX_CUSTOM_USER_AGENTS = 20;
const MAX_USER_AGENT_TITLE = 20;

function nextUserAgentTitle(list: CustomUserAgent[]): string {
  let index = 1;
  while (list.some(item => item.title === '自定义 UA ' + index)) {
    index++;
  }
  return '自定义 UA ' + index;
}

/** 返回新列表；列表已满时原样返回传入的列表。 */
export function addUserAgent(list: CustomUserAgent[], title: string, ua: string): CustomUserAgent[] {
  const value = cleanUserAgent(ua);
  if (!value) {
    return list;
  }
  const existing = list.find(item => item.ua === value);
  if (!existing && list.length >= MAX_CUSTOM_USER_AGENTS) {
    return list;
  }
  const name = title.trim().slice(0, MAX_USER_AGENT_TITLE) || (existing ? existing.title : nextUserAgentTitle(list));
  const entry: CustomUserAgent = { title: name, ua: value };
  return existing ? list.map(item => item.ua === value ? entry : item) : list.concat([entry]);
}

export function removeUserAgent(list: CustomUserAgent[], ua: string): CustomUserAgent[] {
  return list.filter(item => item.ua !== ua);
}

/** raw 为空表示还没有列表，把旧版保存的单个自定义 UA 迁进来。 */
export function parseUserAgentList(raw: string, legacy: string): CustomUserAgent[] {
  const migrated = addUserAgent([], '', legacy);
  if (!raw) {
    return migrated;
  }
  try {
    const stored = JSON.parse(raw) as CustomUserAgent[];
    let list: CustomUserAgent[] = [];
    for (const item of stored) {
      list = addUserAgent(list, item?.title ?? '', item?.ua ?? '');
    }
    return list;
  } catch {
    return migrated;
  }
}

export function userAgentFor(profile: string, custom: string, native: string): string {
  if (profile === 'custom') {
    return cleanUserAgent(custom) || native;
  }
  if (profile === 'chrome' || profile === 'edge') {
    const major = native.match(/Chrome\/(\d+)/)?.[1];
    if (!major) {
      return native;
    }
    const version = major + '.0.0.0';
    const mobile = 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/' +
      version + ' Mobile Safari/537.36';
    return profile === 'edge' ? mobile + ' EdgA/' + version : mobile;
  }
  return native;
}

interface HttpRequestHeader {
  headerKey: string;
  headerValue: string;
}

export function shouldDisplayHttpError(mainFrame: boolean, requestUrl: string, pageUrl: string,
  headers: HttpRequestHeader[] = []): boolean {
  if (!mainFrame || !pageUrl || requestUrl.split('#')[0] !== pageUrl.split('#')[0]) {
    return false;
  }
  // ArkWeb may report a speculative navigation as a main-frame error.
  return !headers.some(header => {
    const name = header.headerKey.toLowerCase();
    return (name === 'sec-purpose' || name === 'purpose') && /\b(?:prefetch|prerender)\b/i.test(header.headerValue);
  });
}

export function isChallengeHttpError(status: number, headers: HttpRequestHeader[] = [], mimeType: string = ''): boolean {
  if (status !== 403 && status !== 429 && status !== 503) {
    return false;
  }
  const hasMitigatedChallenge = headers.some(header =>
    header.headerKey.toLowerCase() === 'cf-mitigated' && /challenge/i.test(header.headerValue));
  if (hasMitigatedChallenge) {
    return true;
  }
  if (status === 403 || status === 503) {
    const isHtml = !mimeType || /text\/html|application\/xhtml\+xml/i.test(mimeType);
    const isCloudflare = headers.some(header => {
      const name = header.headerKey.toLowerCase();
      return (name === 'server' && /cloudflare/i.test(header.headerValue)) || name === 'cf-ray';
    });
    if (isHtml && isCloudflare) {
      return true;
    }
  }
  return false;
}

export function transientErrorDelayMs(isHttpError: boolean, code: number): number {
  if (isHttpError && code === 503) {
    return 450;
  }
  if (!isHttpError && (code === -102 || code === -101 || code === -7)) {
    return 250;
  }
  return 0;
}
