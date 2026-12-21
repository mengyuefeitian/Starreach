export class SitePermission {
  origin: string;
  kind: string;
  decision: string;

  constructor(origin: string, kind: string, decision: string) {
    this.origin = origin;
    this.kind = kind;
    this.decision = decision;
  }
}

export function findSiteDecision(rules: SitePermission[], origin: string, kind: string): string {
  return rules.find(rule => rule.origin === origin && rule.kind === kind)?.decision ?? 'ask';
}

export function upsertSitePermission(rules: SitePermission[], entry: SitePermission): SitePermission[] {
  return [...rules.filter(rule => rule.origin !== entry.origin || rule.kind !== entry.kind), entry]
    .sort((left, right) => left.origin.localeCompare(right.origin) || left.kind.localeCompare(right.kind));
}

export function filterSitePermissions(rules: SitePermission[], kind: string, decision: string): SitePermission[] {
  return rules.filter(rule => (kind === 'site' || rule.kind === kind) &&
    (decision === 'all' || rule.decision === decision));
}

export function siteContentAllowed(rules: SitePermission[], origin: string, kind: string): boolean {
  const decision = findSiteDecision(rules, origin, kind);
  return decision === 'allow' || (decision === 'ask' && kind === 'javascript');
}

function extractSiteHost(address: string): string {
  return address.match(/^https?:\/\/(?:[^/?#]*@)?(\[[^\]]+\]|[^:/?#]+)(?=[:/?#]|$)/i)?.[1].toLowerCase() ?? '';
}

function baseDomain(host: string): string {
  if (!host || host.startsWith('[') || /^\d+(?:\.\d+){3}$/.test(host)) {
    return host;
  }
  const parts = host.split('.');
  if (parts.length <= 2) {
    return host;
  }
  const tail = parts.slice(-2).join('.');
  const multiPartSuffixes = ['co.uk', 'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'com.hk', 'com.tw', 'co.jp'];
  return multiPartSuffixes.includes(tail) && parts.length >= 3 ? parts.slice(-3).join('.') : tail;
}

export function isCrossSitePopup(from: string, target: string): boolean {
  const sourceHost = extractSiteHost(from);
  const targetHost = extractSiteHost(target);
  if (!sourceHost || !targetHost) {
    return target === 'about:blank';
  }
  return baseDomain(sourceHost) !== baseDomain(targetHost);
}

const AD_POPUP_HOST_PATTERN = /(?:^|\.)(?:doubleclick|googlesyndication|googleadservices|adservice|popads|popcash|propellerads|adsterra|exoclick|juicyads|trafficjunky|trafficstars|clickadu|hilltopads|adcash|monetag|onclickalgo|syndication|adskeeper|mgid|taboola|outbrain|realsrv|magsrv|tsyndicate|a-ads)\./i;
const AD_POPUP_PATH_PATTERN = /(?:\/(?:popunder|popads|popup|adclick|clickad|redirect|track|aff(?:iliate)?|jump)\b|[?&](?:clickid|subid|aff_?id|zoneid|bannerid|campaignid|popunder|ad_id|utm_source=pop)=)/i;

export function isLikelyAdPopup(target: string): boolean {
  if (!target || target === 'about:blank') {
    return false;
  }
  const host = extractSiteHost(target);
  if (host && AD_POPUP_HOST_PATTERN.test(host)) {
    return true;
  }
  return AD_POPUP_PATH_PATTERN.test(target);
}

export function blockSitePopup(from: string, target: string, userTrigger: boolean,
  allowPopups: boolean, adBlocking: boolean, threatBlocked: boolean, recentCrossSiteCount: number): boolean {
  if (threatBlocked) {
    return true;
  }
  if (allowPopups) {
    return false;
  }
  if (!userTrigger) {
    return true;
  }
  if (!isCrossSitePopup(from, target)) {
    return false;
  }
  if (adBlocking && isLikelyAdPopup(target)) {
    return true;
  }
  return adBlocking && recentCrossSiteCount >= 1;
}

// Preserve browser-owned redirect chains (including sign-in/payment callbacks).
// A fresh, non-user-initiated navigation from HTTPS to a different HTTP host
// is the specific forced downgrade this policy handles.
export function blockSiteNavigation(from: string, destination: string, gesture: boolean,
  redirect: boolean, allowPopups: boolean): boolean {
  if (allowPopups || gesture || redirect || !/^https:\/\//i.test(from) || !/^http:\/\//i.test(destination)) {
    return false;
  }
  const sourceHost = extractSiteHost(from);
  const targetHost = extractSiteHost(destination);
  return !!sourceHost && !!targetHost && sourceHost !== targetHost;
}
