import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { taskpool, util } from '@kit.ArkTS';
import { buildThreatIndex, matchThreatDomain, ThreatMatch, ThreatSource, threatSources,
  tryAddresses } from './ThreatPolicy';

// 返回值是索引的缓冲区，跨线程时直接移交不复制
@Concurrent
function indexThreatFile(filePath: string): ArrayBuffer {
  return buildThreatIndex(fileIo.readTextSync(filePath)).buffer as ArrayBuffer;
}

@Concurrent
function indexThreatBytes(bytes: Uint8Array): ArrayBuffer {
  return buildThreatIndex(util.TextDecoder.create('utf-8').decodeToString(bytes)).buffer as ArrayBuffer;
}

// 比这更短的下载结果不会是完整库，多半是网络返回了别的内容
const MIN_LIST_ENTRIES = 1000;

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
  // 随应用带的测试域名，启动时就能匹配
  private readonly seeds: Map<string, Float64Array> = new Map();
  // 精简库或完整库的索引，首帧之后在后台建好
  private readonly lists: Map<string, Float64Array> = new Map();
  private readonly hasFullCache: Set<string> = new Set();
  private readonly selected: Set<string> = new Set();
  private readonly sessionAllowlist: Set<string> = new Set();
  private loading?: Promise<void>;

  constructor(context: common.Context) {
    this.context = context;
    this.storage = preferences.getPreferencesSync(context, { name: 'threat_rules' });
    const seedText = this.readSeed();
    for (const source of threatSources) {
      let exists = false;
      try {
        exists = fileIo.accessSync(this.path(source.id));
      } catch {
        exists = false;
      }
      if (exists) {
        this.hasFullCache.add(source.id);
      }
      if (seedText && source.id === 'hagezi-tif') {
        this.seeds.set(source.id, buildThreatIndex(seedText));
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

  // 在 taskpool 里建索引，冷启动不卡界面；priorityUrl 是启动时恢复的页面，建好后立即核对
  async loadCachedAsync(priorityUrl: string = ''): Promise<ThreatMatch | undefined> {
    if (!this.loading) {
      this.loading = this.loadSelected();
    }
    try {
      await this.loading;
    } finally {
      this.loading = undefined;
    }
    return priorityUrl ? this.match(priorityUrl) : undefined;
  }

  private async loadSelected(): Promise<void> {
    for (const source of threatSources) {
      if (!this.selected.has(source.id) || this.lists.has(source.id)) {
        continue;
      }
      let index: Float64Array | undefined = undefined;
      if (this.hasFullCache.has(source.id)) {
        try {
          index = new Float64Array(await taskpool.execute(indexThreatFile, this.path(source.id)) as ArrayBuffer);
        } catch {
          index = undefined;
        }
      }
      if (!index || index.length === 0) {
        // 没下载过完整库，或下载的那份读不出来：用随应用带的精简库
        this.hasFullCache.delete(source.id);
        try {
          index = await this.bundledIndex();
        } catch {
          continue;
        }
      }
      // 建索引期间手动更新过的话，新的那份留着
      if (!this.lists.has(source.id)) {
        this.lists.set(source.id, index);
      }
    }
  }

  private async bundledIndex(): Promise<Float64Array> {
    const bytes = await this.context.resourceManager.getRawFileContent('threat-hagezi-mini.txt');
    return new Float64Array(await taskpool.execute(indexThreatBytes, bytes) as ArrayBuffer);
  }

  private count(id: string): number {
    const list = this.lists.get(id);
    if (list) {
      return list.length;
    }
    if (this.hasFullCache.has(id)) {
      return Number(this.storage.getSync('count_' + id, 0));
    }
    return this.seeds.get(id)?.length ?? 0;
  }

  private indexes(): Map<string, Float64Array[]> {
    const result: Map<string, Float64Array[]> = new Map();
    for (const source of threatSources) {
      const parts: Float64Array[] = [];
      const seed = this.seeds.get(source.id);
      if (seed) {
        parts.push(seed);
      }
      const list = this.lists.get(source.id);
      if (list) {
        parts.push(list);
      }
      result.set(source.id, parts);
    }
    return result;
  }

  rows(): ThreatRuleRow[] {
    return threatSources.map(source => {
      const checked = Number(this.storage.getSync('checked_' + source.id, 0));
      return new ThreatRuleRow(
        source.id,
        source.title,
        source.description,
        this.selected.has(source.id),
        this.count(source.id),
        checked,
        !this.hasFullCache.has(source.id)
      );
    });
  }

  match(address: string): ThreatMatch | undefined {
    const activeSources = threatSources.filter(source => this.selected.has(source.id));
    if (!activeSources.length) {
      return undefined;
    }
    return matchThreatDomain(address, this.indexes(), activeSources, this.sessionAllowlist);
  }

  allowSessionHost(host: string): void {
    const normalized = host.trim().toLowerCase();
    if (normalized) {
      this.sessionAllowlist.add(normalized);
    }
  }

  async toggle(id: string, enabled: boolean): Promise<void> {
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
    if (enabled) {
      await this.loadCachedAsync();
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
    const index = await tryAddresses(source.addresses,
      (address: string): Promise<Float64Array> => this.fetchIndex(source.id, address));
    this.lists.set(source.id, index);
    this.hasFullCache.add(source.id);
    this.storage.putSync('checked_' + source.id, Date.now());
    this.storage.putSync('count_' + source.id, index.length);
    this.flush();
  }

  // 下载一个地址，内容完整才替换缓存文件
  private async fetchIndex(id: string, address: string): Promise<Float64Array> {
    const request = http.createHttp();
    const temporary = this.path(id) + '.tmp';
    try {
      const response = await request.request(address, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 120000,
        maxLimit: 24 * 1024 * 1024
      });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        throw new Error('Threat list download failed');
      }
      await this.write(temporary, response.result);
      const index = new Float64Array(await taskpool.execute(indexThreatFile, temporary) as ArrayBuffer);
      if (index.length < MIN_LIST_ENTRIES) {
        throw new Error('Incomplete threat list');
      }
      fileIo.renameSync(temporary, this.path(id));
      return index;
    } catch (error) {
      try {
        fileIo.unlinkSync(temporary);
      } catch {
        // 还没写出文件
      }
      throw error as Error;
    } finally {
      request.destroy();
    }
  }

  private async write(path: string, content: string): Promise<void> {
    const data = new util.TextEncoder().encodeInto(content);
    const file = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      if (await fileIo.write(file.fd, data.buffer) !== data.byteLength) {
        throw new Error('Incomplete threat list write');
      }
    } finally {
      await fileIo.close(file);
    }
  }

  private flush(): void {
    void this.storage.flush().catch(() => {});
  }
}
