import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { InstalledExtension, parseRegistry } from './Registry';

const STORE_NAME = 'extensions';
const LIST_KEY = 'installed';

// 登记表的落盘。存储出错不抛给界面：读不到按没有装扩展处理。
export class ExtensionStore {
  private readonly storage?: preferences.Preferences;

  constructor(context: common.UIAbilityContext) {
    try {
      this.storage = preferences.getPreferencesSync(context, { name: STORE_NAME });
    } catch {
      this.storage = undefined;
    }
  }

  read(): InstalledExtension[] {
    try {
      const raw = this.storage?.getSync(LIST_KEY, '');
      return typeof raw === 'string' ? parseRegistry(raw) : [];
    } catch {
      return [];
    }
  }

  write(list: InstalledExtension[]): void {
    try {
      this.storage?.putSync(LIST_KEY, JSON.stringify(list));
      void this.storage?.flush().catch(() => {});
    } catch {
      // 保存失败时沿用磁盘上的旧登记表
    }
  }
}
