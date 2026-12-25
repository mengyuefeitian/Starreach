import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hasEntry, InstalledExtension, parseRegistry, serializeRegistry } from './Registry';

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

  // 读不出来或内容已损坏时返回 undefined。要在旧列表上修改再保存时用这个，免得把读取失败当成空列表覆盖掉。
  readable(): InstalledExtension[] | undefined {
    if (this.storage === undefined) {
      return undefined;
    }
    try {
      const raw = this.storage.getSync(LIST_KEY, '');
      return typeof raw === 'string' ? parseRegistry(raw) : undefined;
    } catch {
      return undefined;
    }
  }

  // 包括信息读不懂的条目。读不出来时返回 true，免得误删它的数据
  has(id: string): boolean {
    try {
      const raw = this.storage?.getSync(LIST_KEY, '');
      return typeof raw !== 'string' || hasEntry(raw, id);
    } catch {
      return true;
    }
  }

  read(): InstalledExtension[] {
    return this.readable() ?? [];
  }

  // 返回 false 表示没有存进去，调用方不能当作保存成功。
  // 读不懂的旧条目会保留；删除扩展时用 removed 指明 ID，连同它读不懂的条目一起去掉。
  write(list: InstalledExtension[], removed: string = ''): boolean {
    if (this.storage === undefined) {
      return false;
    }
    // 读不出旧值就什么都不写，否则回滚时会把登记表清空
    let previous: preferences.ValueType = '';
    try {
      previous = this.storage.getSync(LIST_KEY, '');
    } catch {
      return false;
    }
    const text = typeof previous === 'string' ? serializeRegistry(previous, list, removed) : undefined;
    if (text === undefined) {
      return false;
    }
    try {
      this.storage.putSync(LIST_KEY, text);
    } catch {
      return false;
    }
    try {
      this.storage.flushSync();
      return true;
    } catch {
      // 落盘失败时把内存里的值也改回去，免得 read() 读到没存进去的登记表
      try {
        this.storage.putSync(LIST_KEY, previous);
      } catch {
        // 连内存都写不进，仍按保存失败返回
      }
      return false;
    }
  }
}
