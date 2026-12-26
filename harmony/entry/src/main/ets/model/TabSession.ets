export const TAB_LIMIT_PER_MODE = 50;

export interface SessionTab {
  id: number;
  address: string;
  title: string;
  privateMode?: boolean;
  preview?: string;
  previewAddress?: string;
  lastUsedAt?: number;
}

interface Session {
  version: number;
  selected: number;
  lastOrdinary?: number;
  tabs: SessionTab[];
}

export function tabExpiryDays(input: string): number | undefined {
  const value = input.trim();
  if (!/^\d+$/.test(value)) {
    return undefined;
  }
  const days = Number(value);
  return days >= 1 && days <= 3650 ? days : undefined;
}

export function expiredTabIds(tabs: SessionTab[], active: number, days: number, now: number): number[] {
  const cutoff = now - days * 86_400_000;
  return tabs.filter(tab => tab.id !== active && tab.lastUsedAt !== undefined && tab.lastUsedAt <= cutoff)
    .map(tab => tab.id);
}

interface TabRecency {
  id: number;
  lastUsedAt?: number;
}

export function newestFirst<T extends TabRecency>(tabs: T[]): T[] {
  return tabs.slice().sort((a, b) => (b.lastUsedAt ?? 0) - (a.lastUsedAt ?? 0) || b.id - a.id);
}

export function nextTabActivation(tabs: TabRecency[], now: number): number {
  return tabs.reduce((time, tab) => Math.max(time, (tab.lastUsedAt ?? 0) + 1), now);
}

export function retainRecentTabs<T extends SessionTab>(tabs: T[], selected: number = 0,
  lastOrdinary: number = 0): T[] {
  const sorted = newestFirst(tabs);
  const retained: T[] = [];
  for (const privateMode of [false, true]) {
    const modeTabs = sorted.filter(tab => (tab.privateMode === true) === privateMode);
    const preferred = modeTabs.find(tab => tab.id === selected) ??
      (privateMode ? undefined : modeTabs.find(tab => tab.id === lastOrdinary));
    const pages = modeTabs.filter(tab => tab.address !== '');
    const recent = pages.slice(0, TAB_LIMIT_PER_MODE);
    if (preferred?.address && !recent.some(tab => tab.id === preferred.id)) {
      recent.pop();
      recent.push(preferred);
    }
    const blank = preferred?.address === '' ? preferred : modeTabs.find(tab => tab.address === '');
    retained.push(...recent);
    if (blank) {
      retained.push(blank);
    }
  }
  return retained.sort((a, b) => a.id - b.id);
}

// 加上 added 之后，原有的网页和它自己都留得下
export function canAddTab<T extends SessionTab>(tabs: T[], added: T): boolean {
  const all = tabs.concat([added]);
  const kept = retainRecentTabs(all);
  return all.every(tab => tab.address === '' || kept.some(item => item.id === tab.id));
}

export function serializeTabs(tabs: SessionTab[], selected: number, lastOrdinary: number = 0): string {
  const retained = retainRecentTabs(tabs, selected, lastOrdinary).map((tab): SessionTab => ({
    id: tab.id, address: tab.address, title: tab.title, privateMode: tab.privateMode === true,
    lastUsedAt: tab.lastUsedAt,
    preview: tab.previewAddress === undefined || tab.previewAddress === tab.address ? tab.preview : undefined
  }));
  const normal = retained.filter(tab => !tab.privateMode);
  const session: Session = {
    version: 2,
    selected: retained.some(tab => tab.id === selected) ? selected : retained[retained.length - 1]?.id ?? 0,
    lastOrdinary: normal.some(tab => tab.id === lastOrdinary) ? lastOrdinary : normal[normal.length - 1]?.id ?? 0,
    tabs: retained
  };
  return JSON.stringify(session);
}

export function restoreTabs(raw: string, validAddress: (address: string) => boolean): Session | undefined {
  try {
    const session = JSON.parse(raw) as Session;
    if (!session || (session.version !== 1 && session.version !== 2) || !Array.isArray(session.tabs)) {
      return undefined;
    }
    const seen = new Set<number>();
    const tabs = retainRecentTabs(session.tabs.filter(tab => {
      if (!tab || (session.version === 1 && tab.privateMode) ||
        !Number.isSafeInteger(tab.id) || tab.id < 1 || seen.has(tab.id) ||
        typeof tab.title !== 'string' || typeof tab.address !== 'string' ||
        (tab.address !== '' && !validAddress(tab.address))) {
        return false;
      }
      seen.add(tab.id);
      return true;
    }), session.selected, session.lastOrdinary).map((tab): SessionTab => ({
      id: tab.id, address: tab.address, title: tab.title, privateMode: tab.privateMode === true,
      lastUsedAt: Number.isSafeInteger(tab.lastUsedAt) && (tab.lastUsedAt ?? 0) > 0 ? tab.lastUsedAt : undefined,
      preview: typeof tab.preview === 'string' && /^preview-\d+-[a-f\d-]+\.jpg$/i.test(tab.preview) ? tab.preview : undefined
    }));
    if (tabs.length === 0) {
      return undefined;
    }
    return {
      version: 2,
      selected: tabs.some(tab => tab.id === session.selected) ? session.selected : tabs[0].id,
      lastOrdinary: tabs.some(tab => tab.id === session.lastOrdinary && !tab.privateMode) ?
        session.lastOrdinary : tabs.find(tab => !tab.privateMode)?.id,
      tabs: tabs
    };
  } catch {
    return undefined;
  }
}
