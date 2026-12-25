// 扩展后台和 offscreen 文档的启停、重建和检查。只管决定，网页组件由 HostWork 建立。
//
// 每个网页组件只用一次：重建时换新的 webId，旧组件迟到的通知找不到对应的页面，自然忽略。
import type { OffscreenWork } from './NativeHandlers'
import type { InstalledExtension } from './Registry'

export interface LifecyclePlan {
  start: string[]
  stop: string[]
}

export type PageKind = 'background' | 'offscreen'

export interface HostedPage {
  webId: string
  id: string
  kind: PageKind
  // 应用用 ExpectedPage 声明并打开的地址
  address: string
  // 加在页面文件最前面的内容，没有时为空
  preface: string
  // 只在这个网页组件里提供的文件：包内路径 → 内容
  files: Map<string, string>
}

export interface HostWork {
  // 读取安装目录，登记网页组件并发放密钥，返回后台页面；扩展没有后台时返回 undefined
  background: (id: string) => Promise<HostedPage | undefined>
  // 同上。url 是本扩展的完整地址，文件不存在时抛错
  offscreen: (id: string, url: string) => Promise<HostedPage>
  // 界面按这个列表建立和移除网页组件
  show: (pages: HostedPage[]) => void
  // Sessions.closeWeb、Sessions.closeExtension
  closeWeb: (webId: string) => void
  closeExtension: (id: string) => void
  // 扩展停用、更新或删除：清掉只在运行期间保留的数据。重建后台时不调用
  ended: (id: string) => void
  // 网页还能执行脚本时结束，不能时抛错或一直不结束
  alive: (webId: string) => Promise<void>
  // 上次触发启动事件时的版本，没有时为空
  seen: (id: string) => string
  remember: (id: string, version: string) => void
  emit: (id: string, event: string, data: string) => void
  // isStopped 的结果变了
  changed: () => void
  now: () => number
  // 返回取消函数
  later: (run: () => void, ms: number) => () => void
}

interface Offscreen {
  page: HostedPage | undefined
  // 加载完成后为 undefined
  finish: ((error?: Error) => void) | undefined
}

interface Run {
  id: string
  version: string
  page: HostedPage | undefined
  // 后台页面主文档的会话
  token: string
  // 正在启动时，等它的调用者
  waiting: (() => void)[] | undefined
  stopped: boolean
  failures: Failures
  // 取消当前的启动时限或下一次检查
  cancel: () => void
  // 每次检查加一，之前的检查作废
  probe: number
  offscreen: Offscreen | undefined
}

interface InstalledDetails {
  reason: string
  previousVersion?: string
}

const CRASH_WINDOW = 60000
const MAX_FAILURES = 3
// 比 Messaging.ets 的 WAKE_LIMIT 短，等待的消息能赶上重建
const START_LIMIT = 25000
const CHECK_INTERVAL = 30000
const CHECK_LIMIT = 10000
// 应用刚恢复时，计时器可能先于网页的回答触发，所以不能只看一次
const MAX_MISSES = 2
const ON_INSTALLED = 'runtime.onInstalled'
const ON_STARTUP = 'runtime.onStartup'

// 更新不会出现在这里：替换文件之前已经用 PageHost.hold 停掉
export function plan(installed: InstalledExtension[], running: string[]): LifecyclePlan {
  const enabled = installed.filter((item: InstalledExtension): boolean => item.enabled)
    .map((item: InstalledExtension): string => item.id)
  const result: LifecyclePlan = {
    start: enabled.filter((id: string): boolean => running.indexOf(id) < 0),
    stop: running.filter((id: string): boolean => enabled.indexOf(id) < 0)
  }
  return result
}

// previousVersion 为空表示从没运行过
export function startupEvents(previousVersion: string, version: string): string[] {
  return [previousVersion === version ? ON_STARTUP : ON_INSTALLED]
}

// 事件参数的 JSON 数组
export function eventData(event: string, previousVersion: string): string {
  if (event !== ON_INSTALLED) {
    return '[]'
  }
  const details: InstalledDetails = previousVersion === '' ? { reason: 'install' } :
    { reason: 'update', previousVersion: previousVersion }
  return JSON.stringify([details])
}

// 一分钟内失败 3 次，或连续 3 次没能启动，就不再重试
export class Failures {
  private times: number[] = []
  private unstarted: number = 0

  // started：这次失败之前已经启动完成。返回能否再次启动
  record(now: number, started: boolean): boolean {
    this.times = this.times.filter((time: number): boolean => now - time < CRASH_WINDOW).concat([now])
    this.unstarted = started ? 0 : this.unstarted + 1
    return this.times.length < MAX_FAILURES && this.unstarted < MAX_FAILURES
  }
}

function nothing(): void {
}

export class PageHost implements OffscreenWork {
  private readonly work: HostWork
  private runs: Map<string, Run> = new Map()
  // 正在替换或删除文件的扩展，此时不能启动
  private held: Set<string> = new Set()

  constructor(work: HostWork) {
    this.work = work
  }

  // 登记表变化后调用
  sync(installed: InstalledExtension[]): void {
    const free = installed.filter((item: InstalledExtension): boolean => !this.held.has(item.id))
    const next = plan(free, Array.from(this.runs.keys()))
    next.stop.forEach((id: string): void => this.stop(id))
    for (const id of next.start) {
      const run: Run = {
        id: id, version: free.find((item: InstalledExtension): boolean => item.id === id)?.info.version ?? '',
        page: undefined, token: '', waiting: undefined, stopped: false, failures: new Failures(), cancel: nothing,
        probe: 0, offscreen: undefined
      }
      this.runs.set(id, run)
      this.launch(run)
    }
  }

  // 更新或删除扩展的文件之前调用，没有在运行的也要调用。之后用 release，再 sync
  hold(id: string): void {
    this.held.add(id)
    this.stop(id)
  }

  release(id: string): void {
    this.held.delete(id)
  }

  // RouterWork.wake
  wake(id: string): Promise<void> {
    const waiting = this.runs.get(id)?.waiting
    return waiting === undefined ? Promise.resolve() :
      new Promise<void>((resolve: () => void): void => { waiting.push(resolve) })
  }

  // 页面的脚本都执行过了，监听已经注册。token 是主文档的会话
  ready(webId: string, token: string): void {
    const run = this.owner(webId)
    if (run === undefined) {
      return
    }
    if (run.page?.webId !== webId) {
      run.offscreen?.finish?.()
      return
    }
    if (run.waiting === undefined) {
      return
    }
    run.token = token
    const previous = this.work.seen(run.id)
    for (const event of startupEvents(previous, run.version)) {
      this.work.emit(run.id, event, eventData(event, previous))
    }
    // 推送失败会结束会话并重建，此时已不是这个页面
    if (run.page?.webId !== webId) {
      return
    }
    this.work.remember(run.id, run.version)
    this.settle(run)
    this.checkLater(run)
  }

  // 渲染进程退出，或页面没有加载出来
  failed(webId: string): void {
    const run = this.owner(webId)
    if (run === undefined) {
      return
    }
    if (run.page?.webId === webId) {
      this.restart(run)
    } else {
      this.dropOffscreen(run, new Error('The offscreen document failed.'))
    }
  }

  // Sessions 的 closed 回调。后台的会话没了而页面还在时收不到任何消息，只能重建
  sessionEnded(token: string): void {
    const run = Array.from(this.runs.values()).find((item: Run): boolean => item.token === token)
    if (token !== '' && run !== undefined) {
      this.restart(run)
    }
  }

  // 回到前台时调用：马上检查一遍
  check(): void {
    this.runs.forEach((run: Run): void => {
      if (run.page !== undefined && run.waiting === undefined) {
        this.ask(run, 0)
      }
    })
  }

  // 多次失败后已停止，要停用再启用才会重试
  isStopped(id: string): boolean {
    return this.runs.get(id)?.stopped ?? false
  }

  pages(): HostedPage[] {
    const pages: HostedPage[] = []
    this.runs.forEach((run: Run): void => {
      if (run.page !== undefined) {
        pages.push(run.page)
      }
      if (run.offscreen?.page !== undefined) {
        pages.push(run.offscreen.page)
      }
    })
    return pages
  }

  // 界面没有了，扩展并没有停用
  shutdown(): void {
    const all = Array.from(this.runs.values())
    this.runs.clear()
    all.forEach((run: Run): void => this.dismiss(run))
    this.show()
  }

  // ---- OffscreenWork ----
  has(id: string): boolean {
    return this.runs.get(id)?.offscreen !== undefined
  }

  create(id: string, url: string): Promise<void> {
    const run = this.runs.get(id)
    if (run === undefined || run.offscreen !== undefined) {
      return Promise.reject(new Error('Only a single offscreen document may be created.'))
    }
    return new Promise<void>((resolve: () => void, reject: (error: Error) => void): void => {
      const cancel = this.work.later((): void => {
        this.dropOffscreen(run, new Error('The offscreen document did not load.'))
      }, START_LIMIT)
      const made: Offscreen = { page: undefined, finish: undefined }
      made.finish = (error?: Error): void => {
        made.finish = undefined
        cancel()
        if (error === undefined) {
          resolve()
        } else {
          reject(error)
        }
      }
      run.offscreen = made
      this.work.offscreen(id, url).then((page: HostedPage): void => {
        if (run.offscreen !== made) {
          this.work.closeWeb(page.webId)
          return
        }
        made.page = page
        this.show()
      }).catch((error: Error): void => {
        if (run.offscreen === made) {
          this.dropOffscreen(run, error)
        }
      })
    })
  }

  close(id: string): Promise<boolean> {
    const run = this.runs.get(id)
    const found = run?.offscreen !== undefined
    if (run !== undefined && found) {
      this.dropOffscreen(run, new Error('The offscreen document was closed.'))
    }
    return Promise.resolve(found)
  }

  private owner(webId: string): Run | undefined {
    return Array.from(this.runs.values()).find((run: Run): boolean =>
      run.page?.webId === webId || run.offscreen?.page?.webId === webId)
  }

  private show(): void {
    this.work.show(this.pages())
  }

  private launch(run: Run): void {
    run.waiting = run.waiting ?? []
    let expired = false
    const cancel = this.work.later((): void => {
      expired = true
      this.restart(run)
    }, START_LIMIT)
    run.cancel = cancel
    // 停用、重建之后 cancel 会换掉，这次读取的结果就作废
    const isCurrent = (): boolean => !expired && run.cancel === cancel
    this.work.background(run.id).then((page: HostedPage | undefined): void => {
      if (!isCurrent()) {
        if (page !== undefined) {
          this.work.closeWeb(page.webId)
        }
        return
      }
      if (page === undefined) {
        cancel()
        this.settle(run)
        return
      }
      run.page = page
      this.show()
    }).catch((): void => {
      if (isCurrent()) {
        this.restart(run)
      }
    })
  }

  // 先从表里去掉再关闭，关闭引起的 sessionEnded 才不会被当成意外
  private removePage(run: Run): void {
    const webId = run.page?.webId
    run.page = undefined
    run.token = ''
    run.cancel()
    run.cancel = nothing
    run.probe++
    if (webId !== undefined) {
      this.work.closeWeb(webId)
    }
  }

  private restart(run: Run): void {
    const wasStarted = run.waiting === undefined
    this.removePage(run)
    // 启动失败时不让消息继续等，重建后的消息重新等
    this.settle(run)
    if (run.failures.record(this.work.now(), wasStarted)) {
      this.launch(run)
    } else {
      run.stopped = true
      this.work.changed()
    }
    this.show()
  }

  private stop(id: string): void {
    const run = this.runs.get(id)
    this.runs.delete(id)
    this.work.closeExtension(id)
    if (run !== undefined) {
      this.dismiss(run)
      this.show()
    }
    this.work.ended(id)
  }

  private dismiss(run: Run): void {
    this.removePage(run)
    this.settle(run)
    this.dropOffscreen(run, new Error('The extension was stopped.'))
  }

  private settle(run: Run): void {
    const waiting = run.waiting ?? []
    run.waiting = undefined
    waiting.forEach((resolve: () => void): void => resolve())
  }

  private dropOffscreen(run: Run, error: Error): void {
    const offscreen = run.offscreen
    if (offscreen === undefined) {
      return
    }
    run.offscreen = undefined
    offscreen.finish?.(error)
    if (offscreen.page !== undefined) {
      this.work.closeWeb(offscreen.page.webId)
      this.show()
    }
  }

  private checkLater(run: Run): void {
    run.cancel()
    run.cancel = this.work.later((): void => this.ask(run, 0), CHECK_INTERVAL)
  }

  private ask(run: Run, misses: number): void {
    const webId = run.page?.webId ?? ''
    run.probe++
    const probe = run.probe
    const answer = (alive: boolean): void => {
      if (run.probe !== probe) {
        return
      }
      if (alive) {
        this.checkLater(run)
      } else if (misses + 1 >= MAX_MISSES) {
        this.restart(run)
      } else {
        this.ask(run, misses + 1)
      }
    }
    run.cancel()
    run.cancel = this.work.later((): void => answer(false), CHECK_LIMIT)
    this.work.alive(webId).then((): void => answer(true), (): void => answer(false))
  }
}
