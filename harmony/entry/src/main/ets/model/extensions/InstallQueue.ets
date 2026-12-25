// 正在进行的安装和更新。整个应用共用一个实例：页面关闭后安装继续，重新打开时接着显示。
// 具体操作由参数注入，这里不写运行时 import。
import type { Prepared } from './InstallFlow'
import type { ExtensionInfo } from './Manifest'
import type { InstalledExtension } from './Registry'

export interface QueueWork {
  // 读不出登记表时返回 undefined
  readable: () => InstalledExtension[] | undefined
  write: (list: InstalledExtension[]) => boolean
  withSwitch: (list: InstalledExtension[], id: string, key: 'enabled' | 'incognito',
    value: boolean) => InstalledExtension[]
  // 启动时的恢复完成后才能安装
  ready: () => Promise<void>
  prepare: (id: string) => Promise<Prepared>
  finish: (prepared: Prepared) => Promise<boolean>
  discard: (prepared: Prepared) => Promise<void>
  remove: (id: string) => Promise<boolean>
  allAccess: (info: ExtensionInfo) => string[]
  addedAccess: (before: ExtensionInfo, after: ExtensionInfo) => string[]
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
  lines: string[]
}

interface Waiting {
  prepared: Prepared
  question: AccessQuestion
}

const NOT_SAVED = '没有保存成功，请重试'
const UNREADABLE = '无法读取扩展列表，请重试'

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
    if (current !== undefined && current.info.version === info.version) {
      await this.drop(prepared, '已是最新版本')
      return
    }
    const lines = current === undefined ? this.work.allAccess(info) : this.work.addedAccess(current.info, info)
    if (current !== undefined && lines.length === 0) {
      await this.finish(prepared, true)
      return
    }
    const question: AccessQuestion = {
      id: id, name: info.name, version: info.version, update: current !== undefined, lines: lines
    }
    const waiting: Waiting = { prepared: prepared, question: question }
    this.waiting = this.waiting.concat([waiting])
    this.changed()
  }

  async confirm(id: string): Promise<void> {
    const waiting = this.take(id)
    if (waiting !== undefined) {
      await this.finish(waiting.prepared, waiting.question.update)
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
    this.notice(removed ? '已删除' : NOT_SAVED)
    this.changed()
  }

  // 返回 false 表示没有存进去，界面要恢复原来的状态
  setSwitch(id: string, key: 'enabled' | 'incognito', value: boolean): boolean {
    const list = this.work.readable()
    if (list === undefined) {
      this.notice(UNREADABLE)
      return false
    }
    const item = list.find((known: InstalledExtension): boolean => known.id === id)
    if (item !== undefined && (key === 'enabled' ? item.enabled : item.incognito) === value) {
      return true
    }
    if (item === undefined || !this.work.write(this.work.withSwitch(list, id, key, value))) {
      this.notice(NOT_SAVED)
      return false
    }
    this.changed()
    return true
  }

  // 先移出再处理：重复点击时第二次取不到，不会装两次或清理两次
  private take(id: string): Waiting | undefined {
    const found = this.waiting.find((item: Waiting): boolean => item.question.id === id)
    this.waiting = this.waiting.filter((item: Waiting): boolean => item !== found)
    return found
  }

  private async finish(prepared: Prepared, update: boolean): Promise<void> {
    let done = false
    try {
      done = await this.work.finish(prepared)
    } catch (error) {
      done = false
    }
    this.release(prepared.id, done ? (update ? '更新完成' : '安装完成') : NOT_SAVED)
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
