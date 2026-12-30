// 正在进行的安装和更新。整个应用共用一个实例：页面关闭后安装继续，重新打开时接着显示。
// 具体操作由参数注入，这里不写运行时 import。
import type { Prepared } from './InstallFlow'
import type { ExtensionInfo } from './Manifest'
import type { ExtensionSwitch, InstalledExtension } from './Registry'

export interface QueueWork {
  // 读不出登记表时返回 undefined
  readable: () => InstalledExtension[] | undefined
  write: (list: InstalledExtension[]) => boolean
  withSwitch: (list: InstalledExtension[], id: string, key: ExtensionSwitch, value: boolean) => InstalledExtension[]
  // 启动时的恢复完成后才能安装
  ready: () => Promise<void>
  prepare: (id: string) => Promise<Prepared>
  finish: (prepared: Prepared) => Promise<boolean>
  discard: (prepared: Prepared) => Promise<void>
  remove: (id: string) => Promise<boolean>
  allAccess: (info: ExtensionInfo) => string[]
  addedAccess: (before: ExtensionInfo, after: ExtensionInfo) => string[]
  riskLines: (info: ExtensionInfo) => string[]
  // 随应用自带的扩展：不能安装和删除，启用前要同意它自己的告知
  isBuiltin?: (id: string) => boolean
  withConsent?: (list: InstalledExtension[], id: string) => InstalledExtension[]
}

export interface QueuePage {
  changed: () => void
  notice: (text: string) => void
}

export interface AccessQuestion {
  id: string
  name: string
  version: string
  update: boolean
  // 更新时：新版本要了更多权限
  moreAccess: boolean
  // 权限说明，后面接风险说明
  lines: string[]
}

interface Waiting {
  prepared: Prepared
  question: AccessQuestion
}

const AFTER_RELOAD = '刷新网页后生效'
const NOT_RUNNING = '还没有运行，请到扩展页面查看风险说明'
const NOT_SAVED = '没有保存成功，请重试'
const UNREADABLE = '无法读取扩展列表，请重试'
const BUILTIN = '这是自带扩展，随应用更新，不能删除'

// 按数字逐段比较，缺少或不是数字的段算 0。返回负数时 one 较旧
function compareVersions(one: string, other: string): number {
  const left = one.split('.').map(Number)
  const right = other.split('.').map(Number)
  for (let i = 0; i < Math.max(left.length, right.length); i++) {
    const difference = (left[i] || 0) - (right[i] || 0)
    if (difference !== 0) {
      return difference
    }
  }
  return 0
}

function failureText(prepared: Prepared): string {
  if (prepared.problem === 'space') {
    return '存储空间不足'
  }
  switch (prepared.stage) {
    case 'download':
      return '下载失败'
    case 'verify':
      return '安装包校验未通过'
    case 'unpack':
      return '解压失败（请检查存储空间）'
    default:
      return '此扩展暂不支持'
  }
}

export class InstallQueue {
  private readonly work: QueueWork
  private busy: string[] = []
  private waiting: Waiting[] = []
  private page: QueuePage | undefined = undefined
  // 没有页面时的结果，留到下次打开
  private unread: string[] = []

  constructor(work: QueueWork) {
    this.work = work
  }

  attach(page: QueuePage): void {
    this.page = page
    if (this.unread.length > 0) {
      const text = this.unread.join('\n')
      this.unread = []
      page.notice(text)
    }
  }

  // 新页面可能先于旧页面销毁出现，只摘掉自己
  detach(page: QueuePage): void {
    if (this.page === page) {
      this.page = undefined
    }
  }

  // 从点下“获取”到装完、取消或失败为止，包括等待用户确认
  isBusy(id: string): boolean {
    return this.busy.indexOf(id) >= 0
  }

  next(): AccessQuestion | undefined {
    return this.waiting.length > 0 ? this.waiting[0].question : undefined
  }

  // 安装和更新走同一流程
  async start(id: string): Promise<void> {
    if (this.isBusy(id)) {
      return
    }
    if (this.isBuiltin(id)) {
      this.notice(BUILTIN)
      return
    }
    if (this.work.readable() === undefined) {
      this.notice(UNREADABLE)
      return
    }
    this.busy = this.busy.concat([id])
    this.changed()
    let prepared: Prepared
    try {
      await this.work.ready()
      prepared = await this.work.prepare(id)
    } catch (error) {
      const failed: Prepared = { id: id, stage: 'download', folder: '', problem: 'error' }
      prepared = failed
    }
    const info = prepared.info
    if (prepared.stage !== 'ready' || info === undefined) {
      this.release(id, failureText(prepared))
      return
    }
    // 下载期间登记表可能变了，重新读
    const list = this.work.readable()
    if (list === undefined) {
      await this.drop(prepared, UNREADABLE)
      return
    }
    const current = list.find((item: InstalledExtension): boolean => item.id === id)
    const newer = current === undefined ? 1 : compareVersions(info.version, current.info.version)
    if (newer <= 0) {
      await this.drop(prepared, newer === 0 ? '已是最新版本' : '商店里的版本比已安装的旧，没有更新')
      return
    }
    const access = current === undefined ? this.work.allAccess(info) : this.work.addedAccess(current.info, info)
    const risks = this.work.riskLines(info)
    if (current !== undefined && access.length === 0 && (risks.length === 0 || current.riskAccepted)) {
      await this.finish(prepared, true)
      return
    }
    const question: AccessQuestion = {
      id: id, name: info.name, version: info.version, update: current !== undefined,
      moreAccess: current !== undefined && access.length > 0, lines: access.concat(risks)
    }
    const waiting: Waiting = { prepared: prepared, question: question }
    this.waiting = this.waiting.concat([waiting])
    this.changed()
  }

  async confirm(id: string): Promise<void> {
    const waiting = this.take(id)
    if (waiting !== undefined) {
      const info = waiting.prepared.info
      await this.finish(waiting.prepared, waiting.question.update,
        info !== undefined && this.work.riskLines(info).length > 0)
    }
  }

  async cancel(id: string): Promise<void> {
    const waiting = this.take(id)
    if (waiting !== undefined) {
      await this.drop(waiting.prepared, '')
    }
  }

  // 更新途中删除的话，更新完成时会把它重新装上
  async remove(id: string): Promise<void> {
    if (this.isBuiltin(id)) {
      this.notice(BUILTIN)
      return
    }
    if (this.isBusy(id)) {
      this.notice('正在更新，请稍后再试')
      return
    }
    let removed = false
    try {
      removed = await this.work.remove(id)
    } catch (error) {
      removed = false
    }
    this.notice(removed ? '已删除，' + AFTER_RELOAD : NOT_SAVED)
    this.changed()
  }

  // 返回 false 表示没有存进去，界面要恢复原来的状态
  setSwitch(id: string, key: ExtensionSwitch, value: boolean): boolean {
    const list = this.work.readable()
    if (list === undefined) {
      this.notice(UNREADABLE)
      return false
    }
    const item = list.find((known: InstalledExtension): boolean => known.id === id)
    if (item !== undefined && (key === 'enabled' ? item.enabled : key === 'incognito' ? item.incognito :
      item.riskAccepted) === value) {
      return true
    }
    // 自带扩展每次启用都只能走 consent
    if (item !== undefined && this.isBuiltin(id) && ((key === 'riskAccepted' && !item.riskAccepted) || (key === 'enabled' && value))) {
      return false
    }
    if (item === undefined || !this.work.write(this.work.withSwitch(list, id, key, value))) {
      this.notice(NOT_SAVED)
      return false
    }
    const isWaiting = key !== 'riskAccepted' && this.needsConsent(item)
    // 停用自带翻译时，网页那边自己提示“刷新可恢复原文”，这里不再提示，免得把它盖掉
    const isSilent = this.isBuiltin(id) && key === 'enabled' && !value
    if (isWaiting && (key === 'enabled' ? value : item.enabled)) {
      this.notice(NOT_RUNNING)
    } else if (!isWaiting && !isSilent && item.info.hasPageScripts) {
      // 已经打开的网页里还是原来的样子
      this.notice(AFTER_RELOAD)
    }
    this.changed()
    return true
  }

  // 用户同意了自带扩展的告知内容，只有界面上的确认框调用
  consent(id: string): boolean {
    const list = this.work.readable()
    if (list === undefined || !this.isBuiltin(id) || this.work.withConsent === undefined ||
      !this.work.write(this.work.withConsent(list, id))) {
      this.notice(NOT_SAVED)
      return false
    }
    // 已经打开的网页里还没有内容脚本
    this.notice(AFTER_RELOAD)
    this.changed()
    return true
  }

  private isBuiltin(id: string): boolean {
    return this.work.isBuiltin?.(id) ?? false
  }

  private needsConsent(item: InstalledExtension): boolean {
    return !item.riskAccepted && this.work.riskLines(item.info).length > 0
  }

  // 先移出再处理：重复点击时第二次取不到，不会装两次或清理两次
  private take(id: string): Waiting | undefined {
    const found = this.waiting.find((item: Waiting): boolean => item.question.id === id)
    this.waiting = this.waiting.filter((item: Waiting): boolean => item !== found)
    return found
  }

  // accepted：用户刚看过风险说明并同意。没记下来时扩展先不运行，扩展页面会再问
  private async finish(prepared: Prepared, update: boolean, accepted: boolean = false): Promise<void> {
    let done = false
    try {
      done = await this.work.finish(prepared)
    } catch (error) {
      done = false
    }
    const list = done && accepted ? this.work.readable() : undefined
    if (list !== undefined) {
      this.work.write(this.work.withSwitch(list, prepared.id, 'riskAccepted', true))
    }
    const item = done ? this.work.readable()?.find((one: InstalledExtension): boolean => one.id === prepared.id) : undefined
    const pending = item !== undefined && item.enabled && this.needsConsent(item) ? '，' + NOT_RUNNING : ''
    this.release(prepared.id, done ? (update ? '更新完成' : '安装完成') + pending : NOT_SAVED)
  }

  private async drop(prepared: Prepared, text: string): Promise<void> {
    try {
      await this.work.discard(prepared)
    } catch (error) {
      // 临时文件留到应用下次启动后清理
    }
    this.release(prepared.id, text)
  }

  private release(id: string, text: string): void {
    this.busy = this.busy.filter((item: string): boolean => item !== id)
    if (text !== '') {
      this.notice(text)
    }
    this.changed()
  }

  private notice(text: string): void {
    if (this.page === undefined) {
      this.unread = this.unread.concat([text])
    } else {
      this.page.notice(text)
    }
  }

  // 安装状态、开关或后台的运行状态变了，页面要重画
  changed(): void {
    this.page?.changed()
  }
}
