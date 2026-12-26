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

/** 原位修改；UA 无效、与另一项重复或原项不存在时原样返回传入的列表。 */
export function editUserAgent(list: CustomUserAgent[], previous: string, title: string,
  ua: string): CustomUserAgent[] {
  const value = cleanUserAgent(ua);
  const current = list.find(item => item.ua === previous);
  if (!value || !current || (value !== previous && list.some(item => item.ua === value))) {
    return list;
  }
  const entry: CustomUserAgent = { title: title.trim().slice(0, MAX_USER_AGENT_TITLE) || current.title, ua: value };
  return list.map(item => item.ua === previous ? entry : item);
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

export interface HostUserAgent {
  host: string;
  profile: string;
  // 只有 profile 为 custom 时有值
  ua: string;
}

export interface HostUserAgentUpdate {
  ua: string;
  hosts: string[];
}

const MAX_HOST_BINDINGS = 200;
const USER_AGENT_PROFILES: string[] = ['system', 'chrome', 'edge', 'custom'];

/** 从域名或整条网址里取出精确域名；不是网页域名时返回空串。 */
// 网站常跳到 www. 或 m. 子域名，图标仍算这个网站的（只用于图标，UA 仍按完整域名匹配）
export function sharesSiteIcon(bound: string, visited: string): boolean {
  return visited === bound || visited === 'www.' + bound || visited === 'm.' + bound;
}

export function normalizeHost(input: string): string {
  let value = input.trim().toLowerCase();
  const scheme = value.match(/^([a-z][a-z0-9+.-]*):\/\//);
  if (scheme) {
    if (scheme[1] !== 'http' && scheme[1] !== 'https') {
      return '';
    }
    value = value.slice(scheme[0].length);
  }
  value = value.split(/[\/?#]/)[0];
  value = value.slice(value.lastIndexOf('@') + 1).replace(/:\d+$/, '').replace(/\.$/, '');
  const valid = value.length <= 253 &&
    /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$/.test(value);
  return valid ? value : '';
}

export function unbindHost(list: HostUserAgent[], host: string): HostUserAgent[] {
  return list.filter(item => item.host !== host);
}

export function unbindUserAgent(list: HostUserAgent[], ua: string): HostUserAgent[] {
  return list.filter(item => item.profile !== 'custom' || item.ua !== ua);
}

/** 自定义 UA 改了内容后，绑定它的网站跟着改。 */
export function rebindUserAgent(list: HostUserAgent[], previous: string, ua: string): HostUserAgent[] {
  return list.map((item): HostUserAgent => item.profile === 'custom' && item.ua === previous ?
    { host: item.host, profile: item.profile, ua } : item);
}

/** 修改一条绑定，可以连域名一起改；新值无效时原样返回传入的列表。 */
export function replaceHostBinding(list: HostUserAgent[], previous: string, input: string, profile: string,
  ua: string): HostUserAgent[] {
  const host = normalizeHost(input);
  const merged = list.filter(item => item.host === previous || item.host !== host)
    .map((item): HostUserAgent => item.host === previous ? { host, profile: item.profile, ua: item.ua } : item);
  const next = bindHostUserAgent(merged, input, profile, ua);
  return next === merged ? list : next;
}

/** 返回新列表；域名或 UA 无效、数量已满时原样返回传入的列表。 */
export function bindHostUserAgent(list: HostUserAgent[], input: string, profile: string,
  ua: string): HostUserAgent[] {
  const host = normalizeHost(input);
  const value = profile === 'custom' ? cleanUserAgent(ua) : '';
  if (!host || !USER_AGENT_PROFILES.includes(profile) || (profile === 'custom' && !value)) {
    return list;
  }
  const entry: HostUserAgent = { host, profile, ua: value };
  if (list.some(item => item.host === host)) {
    return list.map(item => item.host === host ? entry : item);
  }
  return list.length >= MAX_HOST_BINDINGS ? list : list.concat([entry]);
}

/** 给内核的列表补一个用默认 UA 的域名；用户自己绑定过就不动。结果只用于下发，不保存，所以不受数量上限限制。 */
export function withDefaultHost(list: HostUserAgent[], host: string): HostUserAgent[] {
  if (list.some(item => item.host === host)) {
    return list;
  }
  const entry: HostUserAgent = { host, profile: 'system', ua: '' };
  return list.concat([entry]);
}

/** 保存失败时给用户看的原因。 */
export function hostBindingProblem(list: HostUserAgent[], input: string): string {
  const host = normalizeHost(input);
  if (!host) {
    return '请输入一个域名，例如 appgallery.huawei.com';
  }
  if (list.length >= MAX_HOST_BINDINGS && !list.some(item => item.host === host)) {
    return `最多绑定 ${MAX_HOST_BINDINGS} 个域名，请先解除不用的`;
  }
  return '当前无法保存';
}

export function parseHostUserAgents(raw: string): HostUserAgent[] {
  try {
    const stored = JSON.parse(raw) as HostUserAgent[];
    let list: HostUserAgent[] = [];
    for (const item of stored) {
      if (typeof item?.host === 'string' && typeof item.profile === 'string' && typeof item.ua === 'string') {
        list = bindHostUserAgent(list, item.host, item.profile, item.ua);
      }
    }
    return list;
  } catch {
    return [];
  }
}

function hostUserAgentGroups(list: HostUserAgent[], native: string): HostUserAgentUpdate[] {
  let groups: HostUserAgentUpdate[] = [];
  for (const item of list) {
    const ua = userAgentFor(item.profile, item.ua, native);
    const group = groups.find(entry => entry.ua === ua);
    if (group) {
      group.hosts.push(item.host);
    } else {
      const created: HostUserAgentUpdate = { ua, hosts: [item.host] };
      groups.push(created);
    }
  }
  return groups;
}

/** 内核按 UA 存域名列表：不再使用的 UA 要先清空，再写入现有分组。 */
export function hostUserAgentUpdates(previous: HostUserAgent[], next: HostUserAgent[],
  native: string): HostUserAgentUpdate[] {
  const groups = hostUserAgentGroups(next, native);
  const stale = hostUserAgentGroups(previous, native)
    .filter(old => !groups.some(group => group.ua === old.ua))
    .map((old): HostUserAgentUpdate => { return { ua: old.ua, hosts: [] }; });
  return stale.concat(groups);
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
  return !isSpeculative(headers);
}

/** ArkWeb may report a speculative navigation as a main-frame error. */
export function isSpeculative(headers: HttpRequestHeader[]): boolean {
  return headers.some(header => {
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
