export const AD_BLOCK_STATS_VERSION = 1;
export const AD_BLOCK_STATS_MAX_SITES = 200;

export type AdBlockKind = 'requests' | 'slots' | 'popups' | 'threats' | 'custom';

export class AdBlockTotals {
  requests: number;
  slots: number;
  popups: number;
  threats: number;
  custom: number;

  constructor(
    requests: number = 0,
    slots: number = 0,
    popups: number = 0,
    threats: number = 0,
    custom: number = 0
  ) {
    this.requests = requests;
    this.slots = slots;
    this.popups = popups;
    this.threats = threats;
    this.custom = custom;
  }
}

export class AdSiteCount {
  host: string;
  requests: number;
  slots: number;
  popups: number;
  threats: number;
  custom: number;

  constructor(
    host: string,
    requests: number = 0,
    slots: number = 0,
    popups: number = 0,
    threats: number = 0,
    custom: number = 0
  ) {
    this.host = host;
    this.requests = requests;
    this.slots = slots;
    this.popups = popups;
    this.threats = threats;
    this.custom = custom;
  }
}

export class AdBlockStatsSnapshot {
  version: number;
  updatedAt: number;
  totals: AdBlockTotals;
  sites: AdSiteCount[];

  constructor(
    version: number = AD_BLOCK_STATS_VERSION,
    updatedAt: number = 0,
    totals: AdBlockTotals = new AdBlockTotals(),
    sites: AdSiteCount[] = []
  ) {
    this.version = version;
    this.updatedAt = updatedAt;
    this.totals = totals;
    this.sites = sites;
  }
}

interface RawTotals {
  requests?: number;
  slots?: number;
  popups?: number;
  threats?: number;
  custom?: number;
}

interface RawSiteCount {
  host?: string;
  requests?: number;
  slots?: number;
  popups?: number;
  threats?: number;
  custom?: number;
}

interface RawStatsSnapshot {
  version?: number;
  updatedAt?: number;
  totals?: RawTotals;
  sites?: RawSiteCount[];
}

function safeCount(value: number | undefined): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) {
    return 0;
  }
  return Math.floor(value);
}

export function totalAdBlocks(totals: AdBlockTotals): number {
  return safeCount(totals.requests) +
    safeCount(totals.slots) +
    safeCount(totals.popups) +
    safeCount(totals.threats) +
    safeCount(totals.custom);
}

// 网站信息面板里的一行。isReady 为 false 时网页还在加载，系统还没有报告过拦截数
export function adBlockSummary(blocked: number, hidden: number, isReady: boolean): string {
  return (blocked === 0 && !isReady ? '正在统计拦截数' : '拦截 ' + blocked + ' 条资源') + ' · 隐藏 ' + hidden + ' 个广告位';
}

export function siteAdBlockTotal(site: AdSiteCount): number {
  return safeCount(site.requests) +
    safeCount(site.slots) +
    safeCount(site.popups) +
    safeCount(site.threats) +
    safeCount(site.custom);
}

export function extractStatsHost(address: string): string {
  const match = /^https?:\/\/([^\/:?#]+)/i.exec(address.trim());
  if (!match || !match[1]) {
    return '';
  }
  return match[1].toLowerCase().replace(/\.$/, '');
}

function isSameOrSubdomain(a: string, b: string): boolean {
  if (!a || !b) {
    return false;
  }
  if (a === b) {
    return true;
  }
  return a.endsWith('.' + b) || b.endsWith('.' + a);
}

/**
 * Relaxed match for ArkWeb `onAdsBlocked`: accepts trailing-slash differences,
 * hash fragments, http/https upgrades, subdomains, and subframes reported while
 * the page is actively loading.
 */
export function shouldAcceptAdBlockReport(
  adBlocking: boolean,
  detailsUrl: string,
  tabAddress: string,
  loading: boolean = false
): boolean {
  if (!adBlocking) {
    return false;
  }
  const detailHost = extractStatsHost(detailsUrl);
  const tabHost = extractStatsHost(tabAddress);
  if (!detailHost && !tabHost) {
    return false;
  }
  if (!detailHost || !tabHost) {
    return loading;
  }
  if (isSameOrSubdomain(detailHost, tabHost)) {
    return true;
  }
  return loading;
}

export function addToAdBlockTotals(totals: AdBlockTotals, kind: AdBlockKind, delta: number): AdBlockTotals {
  const add = safeCount(delta);
  return new AdBlockTotals(
    totals.requests + (kind === 'requests' ? add : 0),
    totals.slots + (kind === 'slots' ? add : 0),
    totals.popups + (kind === 'popups' ? add : 0),
    totals.threats + (kind === 'threats' ? add : 0),
    totals.custom + (kind === 'custom' ? add : 0)
  );
}

export function addToAdSiteCounts(
  sites: AdSiteCount[],
  host: string,
  kind: AdBlockKind,
  delta: number,
  maxSites: number = AD_BLOCK_STATS_MAX_SITES
): AdSiteCount[] {
  const cleanHost = host.trim().toLowerCase().replace(/\.$/, '');
  const add = safeCount(delta);
  if (!cleanHost || add <= 0) {
    return sites;
  }
  const previous = sites.find(item => item.host === cleanHost);
  const updated = new AdSiteCount(
    cleanHost,
    (previous?.requests ?? 0) + (kind === 'requests' ? add : 0),
    (previous?.slots ?? 0) + (kind === 'slots' ? add : 0),
    (previous?.popups ?? 0) + (kind === 'popups' ? add : 0),
    (previous?.threats ?? 0) + (kind === 'threats' ? add : 0),
    (previous?.custom ?? 0) + (kind === 'custom' ? add : 0)
  );
  return sites
    .filter(item => item.host !== cleanHost)
    .concat([updated])
    .sort((a, b) => siteAdBlockTotal(b) - siteAdBlockTotal(a) || a.host.localeCompare(b.host))
    .slice(0, maxSites);
}

export function recordAdBlockEvent(
  stats: AdBlockStatsSnapshot,
  kind: AdBlockKind,
  address: string,
  count: number,
  privateMode: boolean,
  now: number = Date.now()
): AdBlockStatsSnapshot {
  const add = safeCount(count);
  if (add <= 0) {
    return stats;
  }
  const nextTotals = addToAdBlockTotals(stats.totals, kind, add);
  const host = extractStatsHost(address);
  // Incognito blocks always count toward lifetime totals, without persisting domains.
  const nextSites = privateMode || !host
    ? stats.sites
    : addToAdSiteCounts(stats.sites, host, kind, add);
  return new AdBlockStatsSnapshot(AD_BLOCK_STATS_VERSION, now, nextTotals, nextSites);
}

export function parseAdBlockStats(raw: string): AdBlockStatsSnapshot {
  if (!raw) {
    return new AdBlockStatsSnapshot();
  }
  try {
    const parsed = JSON.parse(raw) as RawStatsSnapshot;
    if (!parsed || typeof parsed !== 'object') {
      return new AdBlockStatsSnapshot();
    }
    const rawTotals = parsed.totals;
    const totals = new AdBlockTotals(
      safeCount(rawTotals?.requests),
      safeCount(rawTotals?.slots),
      safeCount(rawTotals?.popups),
      safeCount(rawTotals?.threats),
      safeCount(rawTotals?.custom)
    );
    const sites: AdSiteCount[] = [];
    if (Array.isArray(parsed.sites)) {
      for (let i = 0; i < parsed.sites.length; i++) {
        const entry = parsed.sites[i];
        if (!entry || typeof entry.host !== 'string') {
          continue;
        }
        const host = entry.host.trim().toLowerCase().replace(/\.$/, '');
        if (!host) {
          continue;
        }
        const countItem = new AdSiteCount(
          host,
          safeCount(entry.requests),
          safeCount(entry.slots),
          safeCount(entry.popups),
          safeCount(entry.threats),
          safeCount(entry.custom)
        );
        if (siteAdBlockTotal(countItem) > 0) {
          sites.push(countItem);
        }
      }
    }
    sites.sort((a, b) => siteAdBlockTotal(b) - siteAdBlockTotal(a) || a.host.localeCompare(b.host));
    const updatedAt = typeof parsed.updatedAt === 'number' && Number.isFinite(parsed.updatedAt) && parsed.updatedAt > 0
      ? Math.floor(parsed.updatedAt)
      : 0;
    return new AdBlockStatsSnapshot(
      AD_BLOCK_STATS_VERSION,
      updatedAt,
      totals,
      sites.slice(0, AD_BLOCK_STATS_MAX_SITES)
    );
  } catch {
    return new AdBlockStatsSnapshot();
  }
}

export function serializeAdBlockStats(stats: AdBlockStatsSnapshot): string {
  return JSON.stringify(new AdBlockStatsSnapshot(
    AD_BLOCK_STATS_VERSION,
    stats.updatedAt,
    stats.totals,
    stats.sites.slice(0, AD_BLOCK_STATS_MAX_SITES)
  ));
}
