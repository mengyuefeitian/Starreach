import { common } from '@kit.AbilityKit';
import { taskpool } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { zlib } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { BUILTIN_TRANSLATOR_FILES } from './Builtin';
import { extensionStorage } from './ExtensionStoragePlatform';
import { ExtensionStore } from './ExtensionStore';
import {
  BUILTIN_TRANSLATOR_ID, InstalledFiles, InstallSteps, isExtensionId, isPackagePath, kernelVersion, NO_SPACE, planRecovery, replaceInstalled,
  settleUpdate
} from './InstallFlow';
import { defaultLocale, ExtensionInfo, ManifestResult, readManifest } from './Manifest';
import { CHUNK_BYTES, logFailure, MAX_PACKAGE_BYTES } from './PackagePlatform';
import { isUnpackedTask, verifyPackageTask } from './PackageTasksPlatform';
import { addBuiltin, InstalledExtension, upsert, without } from './Registry';
import { ExtensionStorage } from './StorageArea';
import { downloadAddress } from './StoreSource';

const STAGING = '.staging';
const BACKUP_SUFFIX = '.old';
// manifest.json 和语言文件实际只有几十 KB
const MAX_TEXT_BYTES = 1024 * 1024;
// 系统的 readTimeout 算的是整个请求的总时间；十几 MB 的包在慢网络下要几分钟
const DOWNLOAD_TIMEOUT_MS = 10 * 60 * 1000;
// 恢复时只看目录是否完整，不因内核版本否定已装好的扩展
const ANY_KERNEL = Number.MAX_SAFE_INTEGER;
// 临时文件名带本次进程的标记：清理时只删以前留下的，不碰正在进行的安装
const SESSION: string = Date.now().toString(36) + '-';
let created = 0;

function archiveOf(path: string): string {
  return path + '.zip';
}

async function removePath(path: string): Promise<void> {
  try {
    if (!fileIo.accessSync(path)) {
      return;
    }
    if (fileIo.lstatSync(path).isDirectory()) {
      await fileIo.rmdir(path);
    } else {
      await fileIo.unlink(path);
    }
  } catch (error) {
    // 留在临时目录里，下次启动再删
    logFailure('removing a temporary file', error as Error);
  }
}

// 写不进去基本都是空间不足，用单独的标记和下载失败区分开
async function savePackage(path: string, content: ArrayBuffer): Promise<void> {
  try {
    await writePackage(path, content);
  } catch (error) {
    logFailure('saving the package', error as Error);
    throw new Error(NO_SPACE);
  }
}

function readBytes(path: string): Uint8Array {
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const content = new ArrayBuffer(fileIo.statSync(file.fd).size);
    fileIo.readSync(file.fd, content);
    return new Uint8Array(content);
  } finally {
    fileIo.closeSync(file);
  }
}

async function writePackage(path: string, content: ArrayBuffer): Promise<void> {
  const file = await fileIo.open(path,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    let at = 0;
    while (at < content.byteLength) {
      const count = await fileIo.write(file.fd, content.slice(at, at + CHUNK_BYTES));
      if (count <= 0) {
        throw new Error('Nothing was written');
      }
      at += count;
    }
  } finally {
    await fileIo.close(file);
  }
}

// 用系统接口实现安装流程。目录：extensions/<id> 是正式安装，extensions/<id>.old 是更新时的备份，
// extensions/.staging 放临时文件和等待删除的旧目录。
export class ExtensionInstaller implements InstallSteps {
  private readonly context: common.UIAbilityContext;
  private readonly root: string;
  private readonly store: ExtensionStore;
  private readonly storage: ExtensionStorage;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.root = context.filesDir + '/extensions';
    this.store = new ExtensionStore(context);
    this.storage = extensionStorage(context);
  }

  async download(id: string): Promise<string> {
    if (!isExtensionId(id) || id === BUILTIN_TRANSLATOR_ID) {
      throw new Error('Not an extension id');
    }
    const path = this.temporaryPath() + '.crx';
    const request = http.createHttp();
    try {
      const response = await request.request(downloadAddress(id), {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: 15000,
        readTimeout: DOWNLOAD_TIMEOUT_MS,
        maxLimit: MAX_PACKAGE_BYTES
      });
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer) ||
        response.result.byteLength > MAX_PACKAGE_BYTES) {
        throw new Error('Unexpected response ' + response.responseCode);
      }
      await savePackage(path, response.result);
      return path;
    } catch (error) {
      logFailure('download', error as Error);
      await removePath(path);
      throw error as Error;
    } finally {
      request.destroy();
    }
  }

  async verify(path: string, id: string): Promise<string> {
    try {
      return await taskpool.execute(verifyPackageTask, path, id, archiveOf(path)) as string;
    } catch (error) {
      logFailure('package check', error as Error);
      throw error as Error;
    }
  }

  // 只解压 verify 写出的压缩包，不再读下载的安装包
  async unpack(path: string, id: string): Promise<string> {
    const archive = archiveOf(path);
    const folder = this.temporaryPath();
    try {
      fileIo.mkdirSync(folder);
      await zlib.decompressFile(archive, folder);
      if (!(await taskpool.execute(isUnpackedTask, archive, folder) as boolean)) {
        throw new Error('Incomplete files for ' + id);
      }
      return folder;
    } catch (error) {
      logFailure('unpacking', error as Error);
      await removePath(folder);
      throw error as Error;
    } finally {
      await removePath(archive);
    }
  }

  async inspect(folder: string): Promise<ManifestResult> {
    let userAgent = '';
    try {
      userAgent = webview.WebviewController.getDefaultUserAgent();
    } catch (error) {
      logFailure('reading the user agent', error as Error);
    }
    return this.manifestOf(folder, kernelVersion(userAgent));
  }

  async commit(folder: string, id: string, info: ExtensionInfo): Promise<boolean> {
    if (!isExtensionId(id) || id === BUILTIN_TRANSLATOR_ID) {
      return false;
    }
    // 没有登记却有数据，是上次卸载在中途被打断留下的
    if (!this.store.has(id)) {
      this.storage.remove(id);
    }
    const done = replaceInstalled(folder, this.installedPath(id), this.filesFor((): boolean => this.saveInfo(id, info)));
    if (done) {
      this.storage.installed(id);
    }
    return done;
  }

  async discard(paths: string[]): Promise<void> {
    for (const path of paths) {
      await removePath(path);
      // verify 之后没有走到 unpack 时，压缩包还在
      await removePath(archiveOf(path));
    }
  }

  // 先存登记表再删掉存储数据和文件；没存成功时什么都不删，返回 false
  async remove(id: string): Promise<boolean> {
    const list = isExtensionId(id) && id !== BUILTIN_TRANSLATOR_ID ? this.store.readable() : undefined;
    if (list === undefined || !this.store.write(without(list, id), id)) {
      return false;
    }
    this.storage.remove(id);
    const target = this.installedPath(id);
    // 先移备份：中途被杀时，剩下的只会是登记表里没有的正式目录
    for (const path of [target + BACKUP_SUFFIX, target]) {
      try {
        if (fileIo.accessSync(path)) {
          this.trash(path);
        }
      } catch (error) {
        logFailure('removing an extension', error as Error);
      }
    }
    return true;
  }

  // 自带扩展已经登记，安装目录与应用里的文件一致。读不出登记表时按一致处理，不去动它
  hasBuiltin(): boolean {
    const list = this.store.readable();
    if (list === undefined) {
      return true;
    }
    if (!list.some((item: InstalledExtension): boolean => item.id === BUILTIN_TRANSLATOR_ID)) {
      return false;
    }
    try {
      return BUILTIN_TRANSLATOR_FILES.every((name: string): boolean => {
        const wanted = this.bundled(name);
        const found = readBytes(this.installedPath(BUILTIN_TRANSLATOR_ID) + '/' + name);
        return found.length === wanted.length && found.every((byte: number, at: number): boolean => byte === wanted[at]);
      });
    } catch {
      return false;
    }
  }

  // 把应用里的自带扩展装到和其他扩展一样的位置。新登记时是关闭的，已有的开关保留
  async installBuiltin(): Promise<boolean> {
    let folder = '';
    try {
      folder = this.temporaryPath();
      fileIo.mkdirSync(folder);
      for (const name of BUILTIN_TRANSLATOR_FILES) {
        const bytes = this.bundled(name);
        await writePackage(folder + '/' + name,
          bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer);
      }
      const info = this.installedInfo(folder);
      return info !== undefined && replaceInstalled(folder, this.installedPath(BUILTIN_TRANSLATOR_ID),
        this.filesFor((): boolean => {
          const list = this.store.readable();
          return list !== undefined && this.store.write(addBuiltin(list, BUILTIN_TRANSLATOR_ID, info));
        }));
    } catch (error) {
      logFailure('installing the bundled extension', error as Error);
      return false;
    } finally {
      if (folder !== '') {
        await removePath(folder);
      }
    }
  }

  private bundled(name: string): Uint8Array {
    return this.context.resourceManager.getRawFileContentSync('extension/translator/' + name);
  }

  // ID 或路径不合规时返回空字符串
  iconPath(id: string, icon: string): string {
    return isExtensionId(id) && isPackagePath(icon) ? this.installedPath(id) + '/' + icon : '';
  }

  // 处理上次中断留下的备份和临时文件，可以重复调用，不会抛错。恢复备份是同步做完的；
  // 旧的临时文件可能很大，放到后面删，不让安装等着。
  // 登记表里没有的目录不删：读取登记表失败时看起来也是空的，那样会删掉全部扩展。
  async cleanUp(): Promise<void> {
    const stale: string[] = [];
    try {
      if (!fileIo.accessSync(this.root)) {
        return;
      }
      const plan = planRecovery(fileIo.listFileSync(this.root));
      const backups = plan.restore.concat(plan.remove).filter((name: string): boolean => name !== STAGING);
      for (const name of backups) {
        this.recover(name.slice(0, -BACKUP_SUFFIX.length));
      }
      if (plan.remove.indexOf(STAGING) >= 0) {
        const staging = this.root + '/' + STAGING;
        for (const name of fileIo.listFileSync(staging)) {
          if (!name.startsWith(SESSION)) {
            stale.push(staging + '/' + name);
          }
        }
      }
    } catch (error) {
      logFailure('clean-up', error as Error);
    }
    void this.removeStale(stale);
  }

  private async removeStale(paths: string[]): Promise<void> {
    for (const path of paths) {
      await removePath(path);
    }
  }

  private recover(id: string): void {
    const list = this.store.readable();
    if (!isExtensionId(id) || list === undefined) {
      return;
    }
    const target = this.installedPath(id);
    const listed = list.some((item: InstalledExtension): boolean => item.id === id);
    try {
      settleUpdate(target, listed, this.installedInfo(target) !== undefined, this.filesFor((): boolean => {
        const info = this.installedInfo(target);
        return info !== undefined && this.saveInfo(id, info);
      }));
    } catch (error) {
      logFailure('recovering an extension', error as Error);
    }
  }

  private installedInfo(folder: string): ExtensionInfo | undefined {
    try {
      return this.manifestOf(folder, ANY_KERNEL).info;
    } catch (error) {
      logFailure('reading an installed manifest', error as Error);
      return undefined;
    }
  }

  private manifestOf(folder: string, kernel: number): ManifestResult {
    const manifest = this.readText(folder + '/manifest.json');
    const locale = defaultLocale(manifest);
    const messages = folder + '/_locales/' + locale + '/messages.json';
    return readManifest(manifest, locale !== '' && fileIo.accessSync(messages) ? this.readText(messages) : '', kernel);
  }

  private readText(path: string): string {
    const state = fileIo.lstatSync(path);
    if (!state.isFile() || state.size > MAX_TEXT_BYTES) {
      throw new Error('Unreadable text file');
    }
    return fileIo.readTextSync(path);
  }

  // 读不出登记表时按失败处理，不能拿空列表去覆盖
  private saveInfo(id: string, info: ExtensionInfo): boolean {
    const list = this.store.readable();
    return list !== undefined && this.store.write(upsert(list, id, info));
  }

  private filesFor(save: () => boolean): InstalledFiles {
    const files: InstalledFiles = {
      exists: (path: string): boolean => fileIo.accessSync(path),
      move: (from: string, to: string): void => fileIo.renameSync(from, to),
      trash: (path: string): void => this.trash(path),
      save: save
    };
    return files;
  }

  private installedPath(id: string): string {
    return this.root + '/' + id;
  }

  private temporaryPath(): string {
    const staging = this.root + '/' + STAGING;
    if (!fileIo.accessSync(staging)) {
      fileIo.mkdirSync(staging, true);
    }
    created++;
    return staging + '/' + SESSION + created;
  }

  // 改名是一步完成的，不会留下删了一半的正式目录；真正的删除放到后面
  private trash(path: string): void {
    const discarded = this.temporaryPath();
    fileIo.renameSync(path, discarded);
    removePath(discarded);
  }
}
