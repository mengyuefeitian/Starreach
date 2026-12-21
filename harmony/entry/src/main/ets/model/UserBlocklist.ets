import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';

export class UserBlockRule {
  domain: string;
  createdAt: number;
  enabled: boolean;

  constructor(domain: string, createdAt: number = Date.now(), enabled: boolean = true) {
    this.domain = domain;
    this.createdAt = createdAt;
    this.enabled = enabled;
  }
}

export function normalizeBlockDomain(input: string): string {
  const raw = input.trim().toLowerCase();
  if (!raw) {
    return '';
  }
  let candidate = raw;
  if (candidate.includes('://')) {
    const match = candidate.match(/^https?:\/\/(?:[^/?#]*@)?(\[[^\]]+\]|[^:/?#]+)(?=[:/?#]|$)/i);
    candidate = match ? match[1] : '';
  } else {
    candidate = candidate.split(/[/?#]/)[0].split(':')[0];
  }
  candidate = candidate.replace(/^\*\./, '').replace(/\.+$/, '').trim();
  if (!candidate || candidate.length > 253 || candidate === 'localhost' || candidate === 'about:blank') {
    return '';
  }
  if (/^\d+(?:\.\d+){3}$/.test(candidate) || /^\[.+\]$/.test(candidate)) {
    return candidate;
  }
  if (!/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/.test(candidate)) {
    return '';
  }
  return candidate;
}

export function extractBlockHost(address: string): string {
  return normalizeBlockDomain(address);
}

export function matchesUserBlocklist(enabledDomains: Set<string>, address: string): string {
  if (enabledDomains.size === 0) {
    return '';
  }
  const host = extractBlockHost(address);
  if (!host) {
    return '';
  }
  if (enabledDomains.has(host)) {
    return host;
  }
  if (/^\d+(?:\.\d+){3}$/.test(host) || host.startsWith('[')) {
    return '';
  }
  const parts = host.split('.');
  for (let i = 1; i < parts.length - 1; i++) {
    const parent = parts.slice(i).join('.');
    if (enabledDomains.has(parent)) {
      return parent;
    }
  }
  return '';
}

interface RawUserBlockRule {
  domain?: string;
  createdAt?: number;
  enabled?: boolean;
}

export function parseUserBlocklist(raw: string): UserBlockRule[] {
  if (!raw.trim()) {
    return [];
  }
  try {
    const parsed = JSON.parse(raw) as RawUserBlockRule[];
    if (!Array.isArray(parsed)) {
      return [];
    }
    const seen = new Set<string>();
    const result: UserBlockRule[] = [];
    for (const item of parsed) {
      if (!item || typeof item.domain !== 'string') {
        continue;
      }
      const domain = normalizeBlockDomain(item.domain);
      if (!domain || seen.has(domain)) {
        continue;
      }
      seen.add(domain);
      const createdAt = typeof item.createdAt === 'number' && Number.isFinite(item.createdAt) ? item.createdAt : Date.now();
      const enabled = item.enabled !== false;
      result.push(new UserBlockRule(domain, createdAt, enabled));
    }
    return result.sort((a, b) => b.createdAt - a.createdAt || a.domain.localeCompare(b.domain));
  } catch {
    return [];
  }
}

export function serializeUserBlocklist(rules: UserBlockRule[]): string {
  return JSON.stringify(rules);
}

// Separate local JSON store for user-defined domain blocks.
// Kept isolated from downloaded cloud rules to support future Huawei Cloud Backup sync.
export class UserBlocklistStore {
  private readonly filePath: string;
  private entries: UserBlockRule[] = [];
  private activeSet: Set<string> = new Set();

  constructor(context: common.Context) {
    this.filePath = context.filesDir + '/starreach-user-blocklist.json';
    this.load();
  }

  private rebuildSet(): void {
    const next = new Set<string>();
    for (const rule of this.entries) {
      if (rule.enabled) {
        next.add(rule.domain);
      }
    }
    this.activeSet = next;
  }

  private load(): void {
    try {
      const content = fileIo.readTextSync(this.filePath);
      this.entries = parseUserBlocklist(content);
    } catch {
      this.entries = [];
    }
    this.rebuildSet();
  }

  private persist(): void {
    const tmp = this.filePath + '.tmp';
    try {
      const stream = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(stream.fd, serializeUserBlocklist(this.entries));
      } finally {
        fileIo.closeSync(stream);
      }
      fileIo.renameSync(tmp, this.filePath);
    } catch {
      try { fileIo.unlinkSync(tmp); } catch { /* ignore cleanup error */ }
    }
  }

  rules(): UserBlockRule[] {
    return this.entries.slice();
  }

  count(): number {
    return this.activeSet.size;
  }

  matchedDomain(address: string): string {
    return matchesUserBlocklist(this.activeSet, address);
  }

  isBlocked(address: string): boolean {
    return !!this.matchedDomain(address);
  }

  add(input: string): UserBlockRule | undefined {
    const domain = normalizeBlockDomain(input);
    if (!domain) {
      return undefined;
    }
    const existing = this.entries.find(rule => rule.domain === domain);
    if (existing) {
      existing.enabled = true;
      existing.createdAt = Date.now();
      this.entries = [existing, ...this.entries.filter(rule => rule.domain !== domain)];
      this.rebuildSet();
      this.persist();
      return existing;
    }
    const created = new UserBlockRule(domain, Date.now(), true);
    this.entries = [created, ...this.entries];
    this.rebuildSet();
    this.persist();
    return created;
  }

  toggle(domain: string, enabled: boolean): void {
    const target = normalizeBlockDomain(domain);
    if (!target) {
      return;
    }
    this.entries = this.entries.map(rule => rule.domain === target ?
      new UserBlockRule(rule.domain, rule.createdAt, enabled) : rule);
    this.rebuildSet();
    this.persist();
  }

  remove(domain: string): void {
    const target = normalizeBlockDomain(domain);
    if (!target) {
      return;
    }
    this.entries = this.entries.filter(rule => rule.domain !== target);
    this.rebuildSet();
    this.persist();
  }
}
