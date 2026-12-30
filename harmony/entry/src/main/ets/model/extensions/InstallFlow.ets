// 安装顺序、失败清理和中断后的恢复。系统能力全部由参数注入，这里不写运行时 import。
import type { ExtensionInfo, ManifestResult } from './Manifest'

export interface InstallSteps {
  // 返回临时安装包路径；出错时自行清理并抛出
  download(id: string): Promise<string>
  // 检查签名和压缩包内容，'' 表示通过
  verify(path: string, id: string): Promise<string>
  // 解到临时目录并返回路径；出错时自行清理并抛出
  unpack(path: string, id: string): Promise<string>
  inspect(folder: string): Promise<ManifestResult>
  // 换上新目录并保存登记表；返回 false 或抛错时，原来的版本和登记表保持不变
  commit(folder: string, id: string, info: ExtensionInfo): Promise<boolean>
  discard(paths: string[]): Promise<void>
}

export type InstallStage = 'ready' | 'download' | 'verify' | 'unpack' | 'manifest'

// stage 为 'ready' 时等待用户确认权限；用户取消时要调用 steps.discard([prepared.folder])
export interface Prepared {
  id: string
  stage: InstallStage
  folder: string
  info?: ExtensionInfo
  // 'id'、'signature'、'mv2' 等具体原因；安装包写不进存储时为 NO_SPACE，其他意外为 'error'
  problem: string
}

export interface Recovery {
  remove: string[]
  restore: string[]
}

// 替换安装目录用到的操作，路径都是完整路径。全部是同步的：
// 整个替换在一次执行里做完，同一扩展的安装、删除和恢复不会交错。
export interface InstalledFiles {
  exists: (path: string) => boolean
  // 改名，失败时抛错
  move: (from: string, to: string) => void
  // 用改名把目录移出安装区，之后再慢慢删；失败时抛错
  trash: (path: string) => void
  // 保存登记表，返回是否成功
  save: () => boolean
}

// 写文件失败的标记：作为 problem 返回，或作为 Error 的 message 抛出
export const NO_SPACE = 'space'

const EXTENSION_ID = /^[a-p]{32}$/
const STAGING = '.staging'
const BACKUP_SUFFIX = '.old'
const FALLBACK_KERNEL = 132

// 随应用自带的微软翻译扩展，任何安装途径都不能用这个 ID
export const BUILTIN_TRANSLATOR_ID = 'bingbingbingbingbingbingbingbing'

// 扩展 ID 会用作目录名，其他内容一律不放行
export function isExtensionId(id: string): boolean {
  return EXTENSION_ID.test(id)
}

// 包内相对路径。界面会把它拼成文件地址，所以能被当作转义、查询或锚点的字符也不收
export function isPackagePath(path: string): boolean {
  return !/[\\%?#\x00]/.test(path) &&
    path.split('/').every((part: string): boolean => part !== '' && part !== '.' && part !== '..')
}

export function kernelVersion(userAgent: string): number {
  const found = /Chrome\/(\d+)/.exec(userAgent)
  return found === null ? FALLBACK_KERNEL : parseInt(found[1], 10)
}

async function discardQuietly(paths: string[], steps: InstallSteps): Promise<void> {
  try {
    await steps.discard(paths)
  } catch (error) {
    // 临时文件下次启动还会清理，不影响这次的结果
  }
}

async function fail(id: string, stage: InstallStage, problem: string, paths: string[],
  steps: InstallSteps): Promise<Prepared> {
  if (paths.length > 0) {
    await discardQuietly(paths, steps)
  }
  const failed: Prepared = { id: id, stage: stage, folder: '', problem: problem }
  return failed
}

// 下载、校验、解压并读出权限，到用户确认为止；不动现有安装
export async function prepareInstall(id: string, steps: InstallSteps): Promise<Prepared> {
  if (!isExtensionId(id) || id === BUILTIN_TRANSLATOR_ID) {
    return fail(id, 'download', 'id', [], steps)
  }
  const paths: string[] = []
  let stage: InstallStage = 'download'
  try {
    const crx = await steps.download(id)
    paths.push(crx)
    stage = 'verify'
    const untrusted = await steps.verify(crx, id)
    if (untrusted !== '') {
      return fail(id, stage, untrusted, paths, steps)
    }
    stage = 'unpack'
    const folder = await steps.unpack(crx, id)
    paths.push(folder)
    stage = 'manifest'
    const result = await steps.inspect(folder)
    if (result.problem !== '' || result.info === undefined) {
      return fail(id, stage, result.problem === '' ? 'format' : result.problem, paths, steps)
    }
    await discardQuietly([crx], steps)
    const ready: Prepared = { id: id, stage: 'ready', folder: folder, info: result.info, problem: '' }
    return ready
  } catch (error) {
    return fail(id, stage, (error as Error).message === NO_SPACE ? NO_SPACE : 'error', paths, steps)
  }
}

export async function finishInstall(id: string, prepared: Prepared, steps: InstallSteps): Promise<boolean> {
  if (!isExtensionId(id) || id === BUILTIN_TRANSLATOR_ID || prepared.id !== id || prepared.stage !== 'ready' || prepared.folder === '' ||
    prepared.info === undefined) {
    return false
  }
  let done = false
  try {
    done = await steps.commit(prepared.folder, id, prepared.info)
  } catch (error) {
    done = false
  }
  if (!done) {
    await discardQuietly([prepared.folder], steps)
  }
  return done
}

function tryRun(action: () => void): boolean {
  try {
    action()
    return true
  } catch (error) {
    return false
  }
}

// 旧目录改名备份 → 新目录就位 → 保存登记表 → 移走备份。
// 保存成功之前的任何失败都换回旧版本（全新安装则移走新目录）；保存成功之后不再回退。
export function replaceInstalled(folder: string, target: string, files: InstalledFiles): boolean {
  const backup = target + BACKUP_SUFFIX
  let backedUp = false
  let placed = false
  let saved = false
  try {
    if (!files.exists(folder)) {
      return false
    }
    // 上次中断留下的备份：有正式目录时它已过时，没有时它是唯一的版本
    if (files.exists(backup)) {
      if (files.exists(target)) {
        files.trash(backup)
      } else {
        files.move(backup, target)
      }
    }
    if (files.exists(target)) {
      files.move(target, backup)
      backedUp = true
    }
    files.move(folder, target)
    placed = true
    saved = files.save()
  } catch (error) {
    saved = false
  }
  if (saved) {
    if (backedUp) {
      // 移不走也不算失败，下次启动会再处理
      tryRun((): void => files.trash(backup))
    }
    return true
  }
  // 新目录移不走时备份也留在原处，由下次启动的恢复处理
  const cleared = !placed || tryRun((): void => files.trash(target))
  if (cleared && backedUp) {
    tryRun((): void => files.move(backup, target))
  }
  return false
}

// names 是安装目录下的条目名，备份目录名为 <id>.old
export function planRecovery(names: string[]): Recovery {
  const recovery: Recovery = { remove: [], restore: [] }
  for (const name of names) {
    if (name === STAGING) {
      recovery.remove.push(name)
    } else if (name.endsWith(BACKUP_SUFFIX)) {
      const current = name.slice(0, -BACKUP_SUFFIX.length)
      if (names.indexOf(current) >= 0) {
        recovery.remove.push(name)
      } else {
        recovery.restore.push(name)
      }
    }
  }
  return recovery
}

// 处理一个遗留的备份。正式目录只会整个改名就位，且内容已校验、权限已确认，所以两者都在时采用新版本，
// 并补存登记表；登记表存好之前不丢备份。新版本缺失或读不出来（usable 为 false）时换回备份。
// 登记表里没有的扩展（listed 为 false）不补登记。
export function settleUpdate(target: string, listed: boolean, usable: boolean, files: InstalledFiles): void {
  const backup = target + BACKUP_SUFFIX
  if (!usable) {
    if (files.exists(target)) {
      files.trash(target)
    }
    files.move(backup, target)
  }
  const saved = !listed || files.save()
  if (usable && saved) {
    files.trash(backup)
  }
}
