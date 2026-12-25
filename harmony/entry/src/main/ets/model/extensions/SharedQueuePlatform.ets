// 应用内共用的安装器和安装队列，不随扩展页面销毁。
import { common } from '@kit.AbilityKit';
import { ExtensionInstaller } from './ExtensionInstaller';
import { ExtensionStore } from './ExtensionStore';
import { finishInstall, prepareInstall, Prepared } from './InstallFlow';
import { InstallQueue, QueueWork } from './InstallQueue';
import { addedAccess, ExtensionInfo, permissionLines } from './Manifest';
import { InstalledExtension, withSwitch } from './Registry';

export class SharedExtensions {
  readonly installer: ExtensionInstaller;
  readonly store: ExtensionStore;
  readonly queue: InstallQueue;
  private recovery: Promise<void> | undefined = undefined;

  constructor(context: common.UIAbilityContext) {
    const installer = new ExtensionInstaller(context);
    const store = new ExtensionStore(context);
    const work: QueueWork = {
      readable: (): InstalledExtension[] | undefined => store.readable(),
      write: (list: InstalledExtension[]): boolean => store.write(list),
      withSwitch: withSwitch,
      ready: (): Promise<void> => this.recovered(),
      prepare: (id: string): Promise<Prepared> => prepareInstall(id, installer),
      finish: (prepared: Prepared): Promise<boolean> => finishInstall(prepared.id, prepared, installer),
      discard: (prepared: Prepared): Promise<void> => installer.discard([prepared.folder]),
      remove: (id: string): Promise<boolean> => installer.remove(id),
      allAccess: (info: ExtensionInfo): string[] => permissionLines(info.permissions, info.hosts),
      addedAccess: addedAccess
    };
    this.installer = installer;
    this.store = store;
    this.queue = new InstallQueue(work);
  }

  // 恢复上次中断的安装，每次启动只做一次；完成之后扩展目录和登记表才可以使用。
  recovered(): Promise<void> {
    if (this.recovery === undefined) {
      this.recovery = this.installer.cleanUp();
    }
    return this.recovery;
  }
}

let shared: SharedExtensions | undefined = undefined;

export function sharedExtensions(context: common.UIAbilityContext): SharedExtensions {
  if (shared === undefined) {
    shared = new SharedExtensions(context);
  }
  return shared;
}
