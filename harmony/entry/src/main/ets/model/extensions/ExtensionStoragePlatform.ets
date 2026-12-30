// chrome.storage 的文件读写，全部异步，只有删除是同步的。
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { CHUNK_BYTES, logFailure } from './PackagePlatform';
import { BUILTIN_TRANSLATOR_ID } from './InstallFlow';
import { Session } from './Bridge';
import { EmitEvent, ExtensionStorage, StorageFiles } from './StorageArea';

// 与安装目录分开：更新会整个替换安装目录
const FOLDER = '/extension-data';
const TEMPORARY_SUFFIX = '.new';
const DAMAGED_SUFFIX = '.damaged';
const FILE_NAME = /^[a-p]{32}$/;

async function writeText(fd: number, text: string): Promise<void> {
  // 系统的 encodeInto 对空文本返回 undefined
  if (text === '') {
    return;
  }
  const bytes = new util.TextEncoder().encodeInto(text);
  let at = 0;
  while (at < bytes.length) {
    const count = await fileIo.write(fd, bytes.slice(at, at + CHUNK_BYTES).buffer as ArrayBuffer);
    if (count <= 0) {
      throw new Error('Nothing was written');
    }
    at += count;
  }
}

// fsync 之后才算保存成功，应用随时可能被结束
async function writeFile(path: string, mode: number, parts: string[]): Promise<void> {
  const file = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | mode);
  try {
    for (const part of parts) {
      await writeText(file.fd, part);
    }
    await fileIo.fsync(file.fd);
  } finally {
    await fileIo.close(file);
  }
}

class PlatformFiles implements StorageFiles {
  private readonly folder: string;

  constructor(folder: string) {
    this.folder = folder;
  }

  read: (id: string) => Promise<string> = async (id: string): Promise<string> => {
    try {
      const path = this.path(id);
      return await fileIo.access(path) ? await fileIo.readText(path) : '';
    } catch (error) {
      logFailure('reading extension storage', error as Error);
      throw error as Error;
    }
  }

  append: (id: string, text: string) => Promise<void> = async (id: string, text: string): Promise<void> => {
    try {
      await writeFile(this.path(id), fileIo.OpenMode.APPEND, [text]);
    } catch (error) {
      logFailure('saving extension storage', error as Error);
      throw error as Error;
    }
  }

  replace: (id: string, parts: string[]) => Promise<void> = async (id: string, parts: string[]): Promise<void> => {
    try {
      const path = this.path(id);
      await writeFile(path + TEMPORARY_SUFFIX, fileIo.OpenMode.TRUNC, parts);
      await fileIo.rename(path + TEMPORARY_SUFFIX, path);
    } catch (error) {
      logFailure('rewriting extension storage', error as Error);
      throw error as Error;
    }
  }

  keep: (id: string) => Promise<void> = async (id: string): Promise<void> => {
    try {
      const path = this.path(id);
      await fileIo.copyFile(path, path + DAMAGED_SUFFIX);
    } catch (error) {
      logFailure('keeping damaged extension storage', error as Error);
      throw error as Error;
    }
  }

  remove: (id: string) => void = (id: string): void => {
    const path = this.path(id);
    for (const name of [path, path + TEMPORARY_SUFFIX, path + DAMAGED_SUFFIX]) {
      try {
        if (fileIo.accessSync(name)) {
          fileIo.unlinkSync(name);
        }
      } catch (error) {
        logFailure('removing extension storage', error as Error);
      }
    }
  }

  // ID 用作文件名，其他内容一律不放行
  private path(id: string): string {
    if (!FILE_NAME.test(id)) {
      throw new Error('Not an extension id');
    }
    if (!fileIo.accessSync(this.folder)) {
      fileIo.mkdirSync(this.folder, true);
    }
    return this.folder + '/' + id;
  }
}

let shared: ExtensionStorage | undefined = undefined;
let send: EmitEvent | undefined = undefined;

// 应用内共用一个。安装器删除扩展时也用它，那时扩展可能还没有运行
export function extensionStorage(context: common.UIAbilityContext): ExtensionStorage {
  if (shared === undefined) {
    shared = new ExtensionStorage(new PlatformFiles(context.filesDir + FOLDER),
      (id: string, event: string, data: string, toPages: boolean, from: Session): void =>
        send?.(id, event, data, toPages, from),
      (id: string): boolean => id === BUILTIN_TRANSLATOR_ID);
  }
  return shared;
}

// 建好 Router 后调用一次：(id, event, data, toPages, from) => router.emit(id, event, data, toPages, from)
export function connectStorageEvents(emit: EmitEvent): void {
  send = emit;
}
