export class ThreatSource {
  id: string;
  title: string;
  description: string;
  category: string;
  address: string;
  enabled: boolean;

  constructor(id: string, title: string, description: string, category: string, address: string, enabled: boolean = true) {
    this.id = id;
    this.title = title;
    this.description = description;
    this.category = category;
    this.address = address;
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
    'https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.txt',
    true
  )
];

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

export function parseDomainList(raw: string): Set<string> {
  const result = new Set<string>();
  const lines = raw.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const domain = normalizeDomain(lines[i]);
    if (domain) {
      result.add(domain);
    }
  }
  return result;
}

export function matchThreatDomain(
  address: string,
  domainSets: Map<string, Set<string>>,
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
    const set = domainSets.get(source.id);
    if (!set || set.size === 0) {
      continue;
    }
    for (let i = 0; i <= labels.length - 2; i++) {
      const candidate = labels.slice(i).join('.');
      if (set.has(candidate)) {
        if (allowlist.has(candidate)) {
          return undefined;
        }
        return new ThreatMatch(host, source.id, source.title, source.category, candidate);
      }
    }
  }
  return undefined;
}
