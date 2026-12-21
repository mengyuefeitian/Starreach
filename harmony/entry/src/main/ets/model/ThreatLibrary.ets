import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { matchThreatDomain, parseDomainList, ThreatMatch, ThreatSource, threatSources } from './ThreatPolicy';

export class ThreatRuleRow {
  id: string;
  title: string;
  description: string;
  enabled: boolean;
  count: number;
  checked: number;
  usingSeed: boolean;

  constructor(
    id: string,
    title: string,
    description: string,
    enabled: boolean,
    count: number,
    checked: number,
    usingSeed: boolean
  ) {
    this.id = id;
    this.title = title;
    this.description = description;
    this.enabled = enabled;
    this.count = count;
    this.checked = checked;
    this.usingSeed = usingSeed;
  }
}

export class ThreatLibrary {
  private readonly context: common.Context;
  private readonly storage: preferences.Preferences;
  private readonly domainSets: Map<string, Set<string>> = new Map();
  private readonly cachedCounts: Map<string, number> = new Map();
  private readonly hasFullCache: Set<string> = new Set();
  private readonly seedLoaded: Set<string> = new Set();
  private readonly selected: Set<string> = new Set();
  private readonly sessionAllowlist: Set<string> = new Set();
  private loadingPromise?: Promise<ThreatMatch | undefined>;
  private fullLoaded: boolean = false;

  constructor(context: common.Context) {
    this.context = context;
    this.storage = preferences.getPreferencesSync(context, { name: 'threat_rules' });
    const seedText = this.readSeed();
    for (const source of threatSources) {
      const cache = this.path(source.id);
      let exists = false;
      try {
        exists = fileIo.accessSync(cache);
      } catch {
        exists = false;
      }
      if (exists) {
        this.hasFullCache.add(source.id);
        this.cachedCounts.set(source.id, Number(this.storage.getSync('count_' + source.id, 0)));
        this.domainSets.set(source.id, source.id === 'hagezi-tif' && seedText ?
          parseDomainList(seedText) : new Set<string>());
      } else if (seedText && source.id === 'hagezi-tif') {
        const seed = parseDomainList(seedText);
        this.domainSets.set(source.id, seed);
        this.cachedCounts.set(source.id, seed.size);
        this.seedLoaded.add(source.id);
      } else {
        this.domainSets.set(source.id, new Set<string>());
        this.cachedCounts.set(source.id, 0);
      }
      if (this.storage.getSync('enabled_' + source.id, source.enabled) === true) {
        this.selected.add(source.id);
      }
    }
    if (this.hasFullCache.size === 0) {
      this.fullLoaded = true;
    }
  }

  private path(id: string): string {
    return this.context.filesDir + '/starreach-threat-' + id + '.txt';
  }

  private readSeed(): string {
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync('threat-seed.txt');
      return util.TextDecoder.create('utf-8').decodeToString(bytes);
    } catch {
      return '';
    }
  }

  private async parseDomainListChunked(content: string): Promise<Set<string>> {
    const result = new Set<string>();
    const lines = content.split(/\r?\n/);
    const chunkSize = 20000;
    for (let i = 0; i < lines.length; i += chunkSize) {
      const end = Math.min(lines.length, i + chunkSize);
      const chunk = lines.slice(i, end).join('\n');
      const parsed = parseDomainList(chunk);
      parsed.forEach(domain => result.add(domain));
      if (end < lines.length) {
        await new Promise<void>(resolve => setTimeout(() => resolve(), 0));
      }
    }
    return result;
  }

  // Load cached full threat lists asynchronously after first frame so cold launch stays instant.
  // If priorityUrl is provided (e.g. restored last-opened tab), returns an immediate match if hit.
  async loadCachedAsync(priorityUrl: string = ''): Promise<ThreatMatch | undefined> {
    if (this.fullLoaded) {
      return priorityUrl ? this.match(priorityUrl) : undefined;
    }
    if (this.loadingPromise) {
      return this.loadingPromise;
    }
    this.loadingPromise = (async (): Promise<ThreatMatch | undefined> => {
      let priorityMatch: ThreatMatch | undefined = undefined;
      for (const source of threatSources) {
        if (!this.hasFullCache.has(source.id) || !this.selected.has(source.id)) {
          continue;
        }
        try {
          const content = await fileIo.readText(this.path(source.id));
          if (!content) {
            continue;
          }
          const parsed = await this.parseDomainListChunked(content);
          if (parsed.size > 0) {
            this.domainSets.set(source.id, parsed);
            this.cachedCounts.set(source.id, parsed.size);
            this.seedLoaded.delete(source.id);
            this.storage.putSync('count_' + source.id, parsed.size);
            this.flush();
          }
          if (priorityUrl && !priorityMatch) {
            const tempMap = new Map<string, Set<string>>();
            tempMap.set(source.id, parsed);
            priorityMatch = matchThreatDomain(priorityUrl, tempMap, [source], this.sessionAllowlist);
          }
        } catch {
          // Keep existing seed set if async cache read fails.
        }
      }
      this.fullLoaded = true;
      return priorityMatch;
    })();
    try {
      return await this.loadingPromise;
    } finally {
      this.loadingPromise = undefined;
    }
  }

  rows(): ThreatRuleRow[] {
    return threatSources.map(source => {
      const loadedCount = this.domainSets.get(source.id)?.size ?? 0;
      const count = this.fullLoaded ? loadedCount : Math.max(loadedCount, this.cachedCounts.get(source.id) ?? 0);
      const checked = Number(this.storage.getSync('checked_' + source.id, 0));
      return new ThreatRuleRow(
        source.id,
        source.title,
        source.description,
        this.selected.has(source.id),
        count,
        checked,
        this.seedLoaded.has(source.id)
      );
    });
  }

  totalDomains(): number {
    let total = 0;
    for (const source of threatSources) {
      if (this.selected.has(source.id)) {
        const loadedCount = this.domainSets.get(source.id)?.size ?? 0;
        total += this.fullLoaded ? loadedCount : Math.max(loadedCount, this.cachedCounts.get(source.id) ?? 0);
      }
    }
    return total;
  }

  match(address: string): ThreatMatch | undefined {
    const activeSources = threatSources.filter(source => this.selected.has(source.id));
    if (!activeSources.length) {
      return undefined;
    }
    return matchThreatDomain(address, this.domainSets, activeSources, this.sessionAllowlist);
  }

  allowSessionHost(host: string): void {
    const normalized = host.trim().toLowerCase();
    if (normalized) {
      this.sessionAllowlist.add(normalized);
    }
  }

  toggle(id: string, enabled: boolean): void {
    if (!threatSources.some(item => item.id === id)) {
      return;
    }
    if (enabled) {
      this.selected.add(id);
    } else {
      this.selected.delete(id);
    }
    this.storage.putSync('enabled_' + id, enabled);
    this.flush();
    if (enabled && this.hasFullCache.has(id) && this.seedLoaded.has(id)) {
      this.fullLoaded = false;
      void this.loadCachedAsync();
    }
  }

  async update(): Promise<number> {
    let failed = 0;
    for (const source of threatSources) {
      if (!this.selected.has(source.id)) {
        continue;
      }
      try {
        await this.download(source);
      } catch {
        failed++;
      }
    }
    return failed;
  }

  private async download(source: ThreatSource): Promise<void> {
    const request = http.createHttp();
    try {
      const response = await request.request(source.address, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 20000,
        maxLimit: 24 * 1024 * 1024
      });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        throw new Error('Threat list download failed');
      }
      const parsed = await this.parseDomainListChunked(response.result);
      if (parsed.size === 0) {
        throw new Error('Empty threat list');
      }
      this.write(this.path(source.id), response.result);
      this.domainSets.set(source.id, parsed);
      this.cachedCounts.set(source.id, parsed.size);
      this.hasFullCache.add(source.id);
      this.seedLoaded.delete(source.id);
      this.fullLoaded = true;
      this.storage.putSync('checked_' + source.id, Date.now());
      this.storage.putSync('count_' + source.id, parsed.size);
      this.flush();
    } finally {
      request.destroy();
    }
  }

  private write(path: string, content: string): void {
    const data = new util.TextEncoder().encodeInto(content);
    const temporary = path + '.tmp';
    const file = fileIo.openSync(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      if (fileIo.writeSync(file.fd, data.buffer) !== data.byteLength) {
        throw new Error('Incomplete threat list write');
      }
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(temporary, path);
  }

  private flush(): void {
    void this.storage.flush().catch(() => {});
  }
}
