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
  private readonly seedLoaded: Set<string> = new Set();
  private readonly selected: Set<string> = new Set();
  private readonly sessionAllowlist: Set<string> = new Set();

  constructor(context: common.Context) {
    this.context = context;
    this.storage = preferences.getPreferencesSync(context, { name: 'threat_rules' });
    const seedText = this.readSeed();
    for (const source of threatSources) {
      let loaded = '';
      const cache = this.path(source.id);
      try {
        if (fileIo.accessSync(cache)) {
          loaded = fileIo.readTextSync(cache);
        }
      } catch {
        loaded = '';
      }
      if (loaded) {
        this.domainSets.set(source.id, parseDomainList(loaded));
      } else if (seedText && source.id === 'hagezi-tif') {
        this.domainSets.set(source.id, parseDomainList(seedText));
        this.seedLoaded.add(source.id);
      } else {
        this.domainSets.set(source.id, new Set<string>());
      }
      if (this.storage.getSync('enabled_' + source.id, source.enabled) === true) {
        this.selected.add(source.id);
      }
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

  rows(): ThreatRuleRow[] {
    return threatSources.map(source => {
      const count = this.domainSets.get(source.id)?.size ?? 0;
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
        total += this.domainSets.get(source.id)?.size ?? 0;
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
      const parsed = parseDomainList(response.result);
      if (parsed.size === 0) {
        throw new Error('Empty threat list');
      }
      this.write(this.path(source.id), response.result);
      this.domainSets.set(source.id, parsed);
      this.seedLoaded.delete(source.id);
      this.storage.putSync('checked_' + source.id, Date.now());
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
