// 应用内共用的安装器和安装队列，不随扩展页面销毁。
import { common } from '@kit.AbilityKit';
import { ExtensionInstaller } from './ExtensionInstaller';
import { ExtensionStore } from './ExtensionStore';
import { BUILTIN_TRANSLATOR_ID, finishInstall, prepareInstall, Prepared } from './InstallFlow';
import { InstallQueue, QueueWork } from './InstallQueue';
import { addedAccess, ExtensionInfo, permissionLines, riskLines } from './Manifest';
import { InstalledExtension, withConsent, withSwitch } from './Registry';

// 正在运行的扩展。窗口关了也一直在，这样期间的更新和删除照样通知到
export interface ExtensionWatcher {
  // 替换或删除文件之前，停掉这个扩展并结束它的会话
  hold: (id: string) => void;
  // 无论成功与否都会调用，之后按登记表重新启动。done：文件确实已替换或删除
  release: (id: string, done: boolean) => void;
  // 开关变了
  changed: () => void;
  // 后台多次出错，已停止
  isStopped: (id: string) => boolean;
}

export class SharedExtensions {
  readonly installer: ExtensionInstaller;
  readonly store: ExtensionStore;
  readonly queue: InstallQueue;
  watcher: ExtensionWatcher | undefined = undefined;
  // 正在替换或删除文件的扩展，此时不能启动
  held: string[] = [];
  private recovery: Promise<void> | undefined = undefined;

  constructor(context: common.UIAbilityContext) {
    const installer = new ExtensionInstaller(context);
    const store = new ExtensionStore(context);
    const work: QueueWork = {
      readable: (): InstalledExtension[] | undefined => store.readable(),
      write: (list: InstalledExtension[]): boolean => {
        const saved = store.write(list);
        if (saved) {
          this.watcher?.changed();
        }
        return saved;
      },
      withSwitch: withSwitch,
      ready: (): Promise<void> => this.recovered(),
      prepare: (id: string): Promise<Prepared> => prepareInstall(id, installer),
      finish: (prepared: Prepared): Promise<boolean> =>
        this.paused(prepared.id, (): Promise<boolean> => finishInstall(prepared.id, prepared, installer)),
      discard: (prepared: Prepared): Promise<void> => installer.discard([prepared.folder]),
      remove: (id: string): Promise<boolean> => this.paused(id, (): Promise<boolean> => installer.remove(id)),
      allAccess: (info: ExtensionInfo): string[] => permissionLines(info.permissions, info.hosts),
      addedAccess: addedAccess,
      riskLines: riskLines,
      isBuiltin: (id: string): boolean => id === BUILTIN_TRANSLATOR_ID,
      withConsent: withConsent
    };
    this.installer = installer;
    this.store = store;
    this.queue = new InstallQueue(work);
  }

  private async paused(id: string, work: () => Promise<boolean>): Promise<boolean> {
    this.held = this.held.concat([id]);
    let done = false;
    try {
      this.watcher?.hold(id);
      done = await work();
      return done;
    } finally {
      // 同一个扩展可能同时有两次操作，只去掉自己的
      const at = this.held.indexOf(id);
      this.held = this.held.filter((item: string, index: number): boolean => index !== at);
      this.watcher?.release(id, done);
    }
  }

  // 恢复上次中断的安装，每次启动只做一次；完成之后扩展目录和登记表才可以使用。
  recovered(): Promise<void> {
    if (this.recovery === undefined) {
      this.recovery = this.installer.cleanUp().then((): Promise<void> => this.installBuiltin());
    }
    return this.recovery;
  }

  // 第一次启动和应用更新后装上自带扩展
  private async installBuiltin(): Promise<void> {
    if (!this.installer.hasBuiltin()) {
      await this.paused(BUILTIN_TRANSLATOR_ID, (): Promise<boolean> => this.installer.installBuiltin());
    }
  }
}

let shared: SharedExtensions | undefined = undefined;

export function sharedExtensions(context: common.UIAbilityContext): SharedExtensions {
  if (shared === undefined) {
    shared = new SharedExtensions(context);
  }
  return shared;
}
