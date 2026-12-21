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

// Preserve browser-owned redirect chains (including sign-in/payment callbacks).
// A fresh, non-user-initiated navigation from HTTPS to a different HTTP host
// is the specific forced downgrade this policy handles.
export function blockSiteNavigation(from: string, destination: string, gesture: boolean,
  redirect: boolean, allowPopups: boolean): boolean {
  if (allowPopups || gesture || redirect || !/^https:\/\//i.test(from) || !/^http:\/\//i.test(destination)) {
    return false;
  }
  const host = (address: string): string => {
    return address.match(/^https?:\/\/(?:[^/?#]*@)?(\[[^\]]+\]|[^:/?#]+)(?=[:/?#]|$)/i)?.[1].toLowerCase() ?? '';
  };
  const sourceHost = host(from);
  const targetHost = host(destination);
  return !!sourceHost && !!targetHost && sourceHost !== targetHost;
}
