export class ThreatSource {
  id: string;
  title: string;
  description: string;
  category: string;
  // 依次尝试，前一个下载不下来就换下一个
  addresses: string[];
  enabled: boolean;

  constructor(id: string, title: string, description: string, category: string, addresses: string[], enabled: boolean = true) {
    this.id = id;
    this.title = title;
    this.description = description;
    this.category = category;
    this.addresses = addresses;
    this.enabled = enabled;
  }
}

export class ThreatMatch {
  domain: string;
  sourceId: string;
  sourceTitle: string;
  category: string;
  matchedRule: string;

  constructor(domain: string, sourceId: string, sourceTitle: string, category: string, matchedRule: string) {
    this.domain = domain;
    this.sourceId = sourceId;
    this.sourceTitle = sourceTitle;
    this.category = category;
    this.matchedRule = matchedRule;
  }
}

export const threatSources: ThreatSource[] = [
  new ThreatSource(
    'hagezi-tif',
    'HaGeZi 威胁情报（TIF）',
    '覆盖恶意软件、钓鱼、诈骗、挖矿与 C2 域名，支持本地离线匹配与手动更新',
    '疑似恶意/钓鱼网站',
    [
      'https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.txt',
      'https://fastly.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.txt',
      // HaGeZi 自己维护的两个镜像，不经过 jsDelivr
      'https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/wildcard/tif.txt',
      'https://codeberg.org/hagezi/mirror2/raw/branch/main/dns-blocklists/wildcard/tif.txt'
    ],
    true
  )
];

export async function tryAddresses<T>(addresses: string[], attempt: (address: string) => Promise<T>): Promise<T> {
  let failure: Error = new Error('No address to try');
  for (const address of addresses) {
    try {
      return await attempt(address);
    } catch (error) {
      failure = error as Error;
    }
  }
  throw failure;
}

export function extractHostname(address: string): string {
  const trimmed = address.trim();
  const schemeEnd = trimmed.indexOf('://');
  if (schemeEnd === -1) {
    return '';
  }
  const rest = trimmed.slice(schemeEnd + 3);
  const slash = rest.search(/[/?#]/);
  let authority = slash >= 0 ? rest.slice(0, slash) : rest;
  const at = authority.lastIndexOf('@');
  if (at >= 0) {
    authority = authority.slice(at + 1);
  }
  if (authority.startsWith('[')) {
    const close = authority.indexOf(']');
    return close > 1 ? authority.slice(1, close).toLowerCase() : '';
  }
  const colon = authority.indexOf(':');
  if (colon >= 0) {
    authority = authority.slice(0, colon);
  }
  return authority.replace(/\.+$/, '').toLowerCase();
}

function normalizeDomain(candidate: string): string {
  let value = candidate.trim().toLowerCase();
  if (!value || value.startsWith('#') || value.startsWith('!')) {
    return '';
  }
  if (value.startsWith('0.0.0.0 ') || value.startsWith('127.0.0.1 ')) {
    const parts = value.split(/\s+/);
    value = parts.length >= 2 ? parts[1] : '';
  }
  if (value.startsWith('||')) {
    value = value.slice(2);
    const caret = value.indexOf('^');
    if (caret >= 0) {
      value = value.slice(0, caret);
    }
  }
  if (value.startsWith('*.')) {
    value = value.slice(2);
  }
  value = value.replace(/^\.+|\.+$/g, '');
  if (!value || value.length > 253 || !value.includes('.')) {
    return '';
  }
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(value)) {
    return '';
  }
  if (!/^[a-z0-9.-]+$/.test(value)) {
    return '';
  }
  if (value === 'localhost') {
    return '';
  }
  return value;
}

// 53 位哈希：百万条域名只占几 MB，撞上一条正常域名的概率约为十亿分之一
function hashDomain(domain: string): number {
  let h1 = 0xdeadbeef;
  let h2 = 0x41c6ce57;
  for (let i = 0; i < domain.length; i++) {
    const code = domain.charCodeAt(i);
    h1 = Math.imul(h1 ^ code, 2654435761);
    h2 = Math.imul(h2 ^ code, 1597334677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
  return 4294967296 * (2097151 & h2) + (h1 >>> 0);
}

// 规则文本变成排好序的哈希数组；逐行读，不先把整个列表切成数组
export function buildThreatIndex(raw: string): Float64Array {
  let size = 1;
  for (let at = raw.indexOf('\n'); at >= 0; at = raw.indexOf('\n', at + 1)) {
    size++;
  }
  const hashes = new Float64Array(size);
  let count = 0;
  let start = 0;
  while (start < raw.length) {
    let end = raw.indexOf('\n', start);
    if (end < 0) {
      end = raw.length;
    }
    const domain = normalizeDomain(raw.slice(start, end));
    if (domain) {
      hashes[count++] = hashDomain(domain);
    }
    start = end + 1;
  }
  return hashes.slice(0, count).sort();
}

export function indexHasDomain(index: Float64Array, domain: string): boolean {
  const target = hashDomain(domain);
  let low = 0;
  let high = index.length - 1;
  while (low <= high) {
    const middle = (low + high) >> 1;
    if (index[middle] === target) {
      return true;
    }
    if (index[middle] < target) {
      low = middle + 1;
    } else {
      high = middle - 1;
    }
  }
  return false;
}

export function matchThreatDomain(
  address: string,
  indexes: Map<string, Float64Array[]>,
  sources: ThreatSource[],
  allowlist: Set<string>
): ThreatMatch | undefined {
  const host = extractHostname(address);
  if (!host || allowlist.has(host)) {
    return undefined;
  }
  const labels = host.split('.');
  if (labels.length < 2) {
    return undefined;
  }
  for (let s = 0; s < sources.length; s++) {
    const source = sources[s];
    const lists = indexes.get(source.id) ?? [];
    for (let i = 0; i <= labels.length - 2; i++) {
      const candidate = labels.slice(i).join('.');
      if (lists.some((list: Float64Array): boolean => indexHasDomain(list, candidate))) {
        if (allowlist.has(candidate)) {
          return undefined;
        }
        return new ThreatMatch(host, source.id, source.title, source.category, candidate);
      }
    }
  }
  return undefined;
}
