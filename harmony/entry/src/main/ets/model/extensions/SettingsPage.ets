// 扩展的设置页：同时最多一个，用户在扩展中心打开。扩展停用、更新、删除时，连同网页组件一起结束。
// 它不重建也不做定时检查，所以不归 PageHost。网页组件见 components/extensions/ExtensionSettings.ets。
import type { HostedPage } from './Lifecycle'

export interface SettingsWork {
  // 扩展启用、可以运行、没有在更新
  isRunnable: (id: string) => boolean
  // 登记网页组件并发放密钥，返回页面；打不开时抛错
  build: (id: string, url: string) => Promise<HostedPage>
  // 结束页面的会话，断开网页组件
  close: (webId: string) => void
}

export class SettingsHost {
  private readonly work: SettingsWork
  private page: HostedPage | undefined = undefined
  private id: string = ''
  // 通知界面页面已经结束，同时用来认出是哪个界面打开的
  private ended: (() => void) | undefined = undefined
  // 打开和关闭时加一，之前还没建好的页面作废
  private generation: number = 0

  constructor(work: SettingsWork) {
    this.work = work
  }

  // 换掉已经打开的页面。没有打开时返回 undefined
  async open(id: string, url: string, ended: () => void): Promise<HostedPage | undefined> {
    this.drop()
    this.id = id
    this.ended = ended
    const generation = this.generation
    if (!this.work.isRunnable(id)) {
      return undefined
    }
    let page: HostedPage
    try {
      page = await this.work.build(id, url)
    } catch {
      return undefined
    }
    if (generation !== this.generation || !this.work.isRunnable(id)) {
      this.work.close(page.webId)
      return undefined
    }
    this.page = page
    return page
  }

  has(webId: string): boolean {
    return this.page?.webId === webId
  }

  // 界面自己关闭。别的界面打开的不受影响
  close(ended: () => void): void {
    if (this.ended === ended) {
      this.ended = undefined
      this.drop()
    }
  }

  // 网页组件出错，或页面关闭了自己。不是当前页面时返回 false
  end(webId: string): boolean {
    if (!this.has(webId)) {
      return false
    }
    this.shutdown()
    return true
  }

  stop(id: string): void {
    if (this.id === id) {
      this.shutdown()
    }
  }

  // 登记表变化后调用
  sync(): void {
    if (this.id !== '' && !this.work.isRunnable(this.id)) {
      this.shutdown()
    }
  }

  shutdown(): void {
    const ended = this.ended
    this.ended = undefined
    this.drop()
    ended?.()
  }

  private drop(): void {
    this.generation++
    this.id = ''
    const page = this.page
    this.page = undefined
    if (page !== undefined) {
      this.work.close(page.webId)
    }
  }
}
