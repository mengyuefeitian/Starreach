import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { webview } from '@kit.ArkWeb';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { compileRules, readRuleMetadata, ruleSources, RuleMetadata, RuleSource } from './AdRulePolicy';

export class AdRuleRow {
  id: string;
  title: string;
  description: string;
  enabled: boolean;
  version: string;
  updated: string;
  checked: number;

  constructor(id: string, title: string, description: string, enabled: boolean,
    version: string, updated: string, checked: number) {
    this.id = id;
    this.title = title;
    this.description = description;
    this.enabled = enabled;
    this.version = version;
    this.updated = updated;
    this.checked = checked;
  }
}

export class AdRuleLibrary {
  private readonly storage: preferences.Preferences;
  private readonly texts: Map<string, string> = new Map();
  private readonly metadata: Map<string, RuleMetadata> = new Map();
  private readonly selected: Set<string> = new Set();

  private readonly context: common.Context;

  constructor(context: common.Context) {
    this.context = context;
    this.storage = preferences.getPreferencesSync(context, { name: 'ad_rules' });
    const decoder = util.TextDecoder.create('utf-8');
    for (const source of ruleSources) {
      let content = '';
      const cache = this.path(source.id);
      try {
        if (fileIo.accessSync(cache)) {
          content = fileIo.readTextSync(cache);
          readRuleMetadata(content);
        }
      } catch {
        content = '';
      }
      if (!content && source.id !== 'acceptable') {
        content = decoder.decodeToString(context.resourceManager.getRawFileContentSync('ad-' + source.id + '.txt'));
      }
      if (content) {
        this.texts.set(source.id, content);
        this.metadata.set(source.id, readRuleMetadata(content));
        if (this.storage.getSync('enabled_' + source.id, source.enabled) === true) {
          this.selected.add(source.id);
        }
      }
    }
  }

  private path(id: string): string {
    return this.context.filesDir + '/starreach-ad-' + id + '.txt';
  }

  rows(): AdRuleRow[] {
    return ruleSources.map(source => {
      const info = this.metadata.get(source.id);
      return new AdRuleRow(source.id, source.title, source.description, this.selected.has(source.id),
        info?.version ?? '', info?.updated ?? '', Number(this.storage.getSync('checked_' + source.id, 0)));
    });
  }

  apply(): void {
    const enabled = ruleSources.filter(source => this.selected.has(source.id));
    if (!enabled.length) {
      return;
    }
    const signature = 'lists-v2:' + enabled.map(source => source.id + '=' + this.metadata.get(source.id)?.version).join(',');
    const combined = this.path('active');
    if (this.storage.getSync('active_signature', '') === signature && fileIo.accessSync(combined)) {
      return;
    }
    const blocking = enabled.filter(source => source.id !== 'acceptable' && source.id !== 'anti')
      .map(source => this.texts.get(source.id) ?? '');
    const rules = compileRules(blocking, this.selected.has('anti') ? this.texts.get('anti') ?? '' : '',
      this.selected.has('acceptable') ? this.texts.get('acceptable') ?? '' : '');
    this.storage.putSync('active_signature', '');
    this.flush();
    this.write(combined, rules);
    webview.AdsBlockManager.setAdsBlockRules(combined, true);
    this.storage.putSync('active_signature', signature);
    this.flush();
  }

  async toggle(id: string, enabled: boolean): Promise<void> {
    const source = ruleSources.find(item => item.id === id);
    if (!source) {
      return;
    }
    if (enabled && !this.texts.has(id)) {
      await this.download(source);
    }
    const wasEnabled = this.selected.has(id);
    this.select(id, enabled);
    try {
      this.apply();
    } catch (error) {
      this.select(id, wasEnabled);
      throw new Error(String(error));
    }
    this.storage.putSync('enabled_' + id, enabled);
    this.flush();
  }

  async update(): Promise<number> {
    let failed = 0;
    for (const source of ruleSources) {
      if (!source.address || (source.id === 'acceptable' && !this.texts.has(source.id))) {
        continue;
      }
      try {
        await this.download(source);
      } catch {
        failed++;
      }
    }
    this.apply();
    this.flush();
    return failed;
  }

  private select(id: string, enabled: boolean): void {
    if (enabled) {
      this.selected.add(id);
    } else {
      this.selected.delete(id);
    }
  }

  private async download(source: RuleSource): Promise<void> {
    const request = http.createHttp();
    try {
      const response = await request.request(source.address, { method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING, connectTimeout: 8000, readTimeout: 15000,
        maxLimit: 24 * 1024 * 1024 });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        throw new Error('Subscription download failed');
      }
      const info = readRuleMetadata(response.result);
      const prior = this.metadata.get(source.id);
      if (prior && info.version < prior.version) {
        throw new Error('Subscription version regressed');
      }
      if (this.texts.get(source.id) !== response.result) {
        this.write(this.path(source.id), response.result);
        if (this.selected.has(source.id)) {
          this.storage.putSync('active_signature', '');
        }
      }
      this.texts.set(source.id, response.result);
      this.metadata.set(source.id, info);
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
        throw new Error('Incomplete filter write');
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
