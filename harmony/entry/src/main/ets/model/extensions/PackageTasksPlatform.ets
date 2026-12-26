// taskpool 入口。并发函数不能调用同文件的其他函数，且线程会初始化本文件引入的全部模块，所以单独成文件。
// 只传路径：跨线程序列化上限是 16 MB，安装包可能更大。
import { isUnpacked, verifyPackage } from './PackagePlatform';
import { moduleScripts } from './PagePackagePlatform';

@Concurrent
export async function verifyPackageTask(path: string, id: string, archive: string): Promise<string> {
  return await verifyPackage(path, id, archive);
}

@Concurrent
export function isUnpackedTask(archive: string, folder: string): boolean {
  return isUnpacked(archive, folder);
}

@Concurrent
export function moduleScriptsTask(folder: string): string[] {
  return moduleScripts(folder);
}
