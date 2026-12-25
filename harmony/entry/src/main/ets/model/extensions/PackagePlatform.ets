// 安装包的读写、验签和解压后的核对。在 taskpool 线程里运行，只能引入线程安全的模块。
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CrxCrypto, keyAlgorithm, parseCrx, verifyCrx } from './CrxPackage';
import { entriesProblem, listEntries } from './ZipEntries';

export const MAX_PACKAGE_BYTES: number = 60 * 1024 * 1024;
export const CHUNK_BYTES: number = 1024 * 1024;

export function logFailure(action: string, error: Error): void {
  hilog.error(0x0000, 'Extensions', '%{public}s failed: %{public}s %{public}s', action,
    String((error as BusinessError).code), error.message);
}

export function readBytes(file: string, limit: number): Uint8Array {
  const handle = fileIo.openSync(file, fileIo.OpenMode.READ_ONLY);
  try {
    const size = fileIo.statSync(handle.fd).size;
    if (size > limit) {
      throw new Error('File too large');
    }
    const bytes = new Uint8Array(size);
    let at = 0;
    while (at < size) {
      const chunk = new ArrayBuffer(Math.min(CHUNK_BYTES, size - at));
      const count = fileIo.readSync(handle.fd, chunk);
      if (count <= 0) {
        throw new Error('File ended early');
      }
      bytes.set(new Uint8Array(chunk, 0, count), at);
      at += count;
    }
    return bytes;
  } finally {
    fileIo.closeSync(handle);
  }
}

// bytes 可能只是大缓冲区的一段，所以逐块复制后再写，不能直接用 bytes.buffer
function writeBytes(file: string, bytes: Uint8Array): void {
  const handle = fileIo.openSync(file,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    let at = 0;
    while (at < bytes.length) {
      const chunk = bytes.slice(at, at + CHUNK_BYTES);
      const count = fileIo.writeSync(handle.fd, chunk.buffer as ArrayBuffer);
      if (count <= 0) {
        throw new Error('Nothing was written');
      }
      at += count;
    }
  } finally {
    fileIo.closeSync(handle);
  }
}

// 解压由系统按原始字节写文件名，这里看到的名字必须与之一一对应：
// 非法 UTF-8 和开头的 BOM（解码器可能去掉）都抛错，listEntries 会因此拒绝整个包
function decodeName(name: Uint8Array): string {
  if (name.length === 0) {
    return '';
  }
  if (name.length >= 3 && name[0] === 0xEF && name[1] === 0xBB && name[2] === 0xBF) {
    throw new Error('Name starts with a BOM');
  }
  return util.TextDecoder.create('utf-8', { fatal: true, ignoreBOM: true }).decodeToString(name.slice());
}

class PlatformCrypto implements CrxCrypto {
  async sha256(data: Uint8Array): Promise<Uint8Array> {
    try {
      const digest = cryptoFramework.createMd('SHA256');
      for (let at = 0; at < data.length; at += CHUNK_BYTES) {
        digest.updateSync({ data: data.slice(at, at + CHUNK_BYTES) });
      }
      return digest.digestSync().data;
    } catch (error) {
      logFailure('digest', error as Error);
      throw error as Error;
    }
  }

  // RSA 为 PKCS#1 v1.5，ECDSA 签名为 DER 格式，摘要都是 SHA-256
  async verify(algorithm: string, publicKey: Uint8Array, parts: Uint8Array[], signature: Uint8Array): Promise<boolean> {
    const keyType = keyAlgorithm(algorithm, publicKey);
    if (keyType === '') {
      return false;
    }
    try {
      const key = cryptoFramework.createAsyKeyGenerator(keyType).convertKeySync({ data: publicKey.slice() }, null);
      const verifier = cryptoFramework.createVerify(keyType + (algorithm === 'rsa' ? '|PKCS1|SHA256' : '|SHA256'));
      verifier.initSync(key.pubKey);
      for (const part of parts) {
        for (let at = 0; at < part.length; at += CHUNK_BYTES) {
          verifier.updateSync({ data: part.slice(at, at + CHUNK_BYTES) });
        }
      }
      return verifier.verifySync(null, { data: signature.slice() });
    } catch (error) {
      logFailure('signature check', error as Error);
      throw error as Error;
    }
  }
}

// 安装包只读一次：验签、目录检查和写出 archive 用的是同一份内存，之后的解压只碰 archive。
// 返回 '' 表示通过。
export async function verifyPackage(path: string, id: string, archive: string): Promise<string> {
  const bytes = readBytes(path, MAX_PACKAGE_BYTES);
  const crx = parseCrx(bytes);
  if (crx === undefined) {
    return 'format';
  }
  const untrusted = await verifyCrx(crx, bytes, id, new PlatformCrypto());
  if (untrusted !== '') {
    return untrusted;
  }
  const payload = bytes.subarray(crx.zipOffset);
  const entries = listEntries(payload, decodeName);
  if (entries === undefined) {
    return 'archive';
  }
  const unsafe = entriesProblem(entries);
  if (unsafe !== '') {
    return unsafe;
  }
  try {
    writeBytes(archive, payload);
  } catch (error) {
    // 多半是空间不足，不是包的问题：删掉残缺文件，让解压那一步报错
    logFailure('writing the archive', error as Error);
    if (fileIo.accessSync(archive)) {
      fileIo.unlinkSync(archive);
    }
  }
  return '';
}

// 系统解压不保证报告每一种失败。逐个核对目录里的条目：都在、是普通文件、大小与声明一致
export function isUnpacked(archive: string, folder: string): boolean {
  const entries = listEntries(readBytes(archive, MAX_PACKAGE_BYTES), decodeName);
  if (entries === undefined || entriesProblem(entries) !== '') {
    return false;
  }
  for (const entry of entries) {
    const isFolder = entry.name.endsWith('/');
    const state = fileIo.lstatSync(folder + '/' + (isFolder ? entry.name.slice(0, -1) : entry.name));
    if (isFolder ? !state.isDirectory() : (!state.isFile() || state.size !== entry.size)) {
      return false;
    }
  }
  return true;
}
