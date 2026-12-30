// 扩展后台和 offscreen 文档的启停、重建和检查。只管决定，网页组件由 HostWork 建立。
//
// 手机上所有网页共用一个渲染进程：一个标签页卡住、弹着 alert() 或崩溃，全部后台都会跟着没有反应或退出。
// 所以另放一个空白的对照网页：它也没有反应时只等待，不重建；它也退出时，每个后台都只算一次共同的退出。
//
// 重建不能没有尽头：失败和被系统结束各自累计，正常运行一段时间才清零，刚就绪不算。
// 累计到上限就停止，之后只在回到前台时再试，隔的时间一次比一次长。
//
// 每个网页组件只用一次：重建时换新的 webId，旧组件迟到的通知找不到对应的页面，自然忽略。
import type { OffscreenWork } from './NativeHandlers'
import type { InstalledExtension } from './Registry'

export interface LifecyclePlan {
  start: string[]
  stop: string[]
}

// options 是扩展的设置页，由 SettingsPage.ets 管理，不归 PageHost
export type PageKind = 'background' | 'offscreen' | 'options'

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
  // 界面按这个列表建立和移除网页组件。control 是对照网页的 webId，变了就换新的组件，为空时不需要
  show: (pages: HostedPage[], control: string) => void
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
  // 后台已就绪，可以接收事件
  started: (id: string) => void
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
  stoppedAt: number
  // 上次正常运行一段时间之后，连续失败、被系统结束、因此停止的次数
  failures: number
  reclaims: number
  halts: number
  // 就绪以来通过的定时检查次数
  healthy: number
  // 取消当前的启动时限或下一次检查
  cancel: () => void
  // 每次启动、检查和移除页面时加一，之前的作废
  probe: number
  offscreen: Offscreen | undefined
}

// 刚失去页面、还没决定怎么处理的后台
interface Lost {
  run: Run
  probe: number
  // 渲染进程自己崩溃为 true，被系统结束为 false；只知道会话没了时为 undefined
  isCrash: boolean | undefined
}

interface InstalledDetails {
  reason: string
  previousVersion?: string
}

// 连续失败这么多次就停止
const MAX_FAILURES = 3
// 第几次连续被系统结束时，等多久再重建；用完就停止。多半是内存不够，马上重建又会被结束
const RECLAIM_DELAYS = [0, 30000, 60000, 120000, 240000]
// 停止之后隔这么久，回到前台时再试。每再停止一次加倍
const COOL_DOWN = 5 * 60000
const MAX_COOL_DOWN = 60 * 60000
// 同一个进程退出时，各个网页组件的通知先后到达
const EXIT_WINDOW = 1000
// 时限按这么长一段一段地数。应用挂起时计时器不走，恢复后最多多算一段
const STEP = 5000
// 比 Messaging.ets 的 WAKE_LIMIT 短，等待的消息能赶上重建
const START_STEPS = 5
const CHECK_STEPS = 2
const CHECK_INTERVAL = 30000
// 连续通过这么多次定时检查，才算正常运行了一段时间。按次数而不看时间，应用挂起的时间就不会算进去
const STABLE_CHECKS = 4
// 应用刚恢复时，计时器可能先于网页的回答触发，所以不能只看一次
const MAX_MISSES = 2
const ON_INSTALLED = 'runtime.onInstalled'
const ON_STARTUP = 'runtime.onStartup'

// 更新不会出现在这里：替换文件之前已经用 PageHost.stop 停掉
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

function nothing(): void {
}

export class PageHost implements OffscreenWork {
  private readonly work: HostWork
  private runs: Map<string, Run> = new Map()
  private control: string = ''
  private controls: number = 0
  private lost: Lost[] = []
  private controlLost: boolean = false
  private controlCrashed: boolean = false
  private cancelDecision: () => void = nothing

  constructor(work: HostWork) {
    this.work = work
  }

  // 登记表变化后调用。held 是正在替换或删除文件的扩展，此时不能启动
  sync(installed: InstalledExtension[], held: string[] = []): void {
    const free = installed.filter((item: InstalledExtension): boolean => held.indexOf(item.id) < 0)
    const next = plan(free, Array.from(this.runs.keys()))
    next.stop.forEach((id: string): void => this.stop(id))
    for (const id of next.start) {
      const run: Run = {
        id: id, version: free.find((item: InstalledExtension): boolean => item.id === id)?.info.version ?? '',
        page: undefined, token: '', waiting: undefined, stopped: false, stoppedAt: 0,
        failures: 0, reclaims: 0, halts: 0, healthy: 0, cancel: nothing, probe: 0, offscreen: undefined
      }
      this.runs.set(id, run)
      this.launch(run)
    }
  }

  // 停用时，以及更新或删除扩展的文件之前调用，没有在运行的也要调用
  stop(id: string): void {
    const run = this.runs.get(id)
    this.runs.delete(id)
    this.work.closeExtension(id)
    if (run !== undefined) {
      this.dismiss(run)
      this.show()
    }
    this.work.ended(id)
  }

  // 后台的监听已经注册，或者这个扩展没有后台
  isReady(id: string): boolean {
    const run = this.runs.get(id)
    return run !== undefined && !run.stopped && run.waiting === undefined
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
    this.work.started(run.id)
  }

  // 页面没有加载出来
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

  // 渲染进程退出，对照网页的也要通知。isCrash：进程自己出错，不是被系统结束
  exited(webId: string, isCrash: boolean): void {
    if (webId !== '' && webId === this.control) {
      this.controlLost = true
      this.lose(undefined, isCrash)
      return
    }
    const run = this.owner(webId)
    if (run !== undefined && run.page?.webId === webId) {
      this.lose(run, isCrash)
    } else if (run !== undefined) {
      this.dropOffscreen(run, new Error('The offscreen document failed.'))
    }
  }

  // Sessions 的 closed 回调。后台的会话没了而页面还在时收不到任何消息，只能重建。
  // 进程退出时可能先走到这里，所以和退出一起判断
  sessionEnded(token: string): void {
    const run = Array.from(this.runs.values()).find((item: Run): boolean => item.token === token)
    if (token !== '' && run !== undefined) {
      this.lose(run, undefined)
    }
  }

  // 回到前台时调用：马上检查一遍，停止了一段时间的再试一次
  check(): void {
    const now = this.work.now()
    Array.from(this.runs.values()).forEach((run: Run): void => {
      if (run.stopped && now - run.stoppedAt >= Math.min(COOL_DOWN * Math.pow(2, run.halts - 1), MAX_COOL_DOWN)) {
        run.stopped = false
        run.failures = 0
        run.reclaims = 0
        this.launch(run)
        this.work.changed()
      } else if (run.page !== undefined && run.waiting === undefined) {
        this.ask(run, 0)
      }
    })
  }

  // 多次失败后已停止，停用再启用，或过一段时间回到前台才会重试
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
    this.cancelDecision()
    this.lost = []
    this.controlLost = false
    this.controlCrashed = false
    all.forEach((run: Run): void => this.dismiss(run))
    this.show()
  }

  // ---- OffscreenWork ----
  has(id: string): boolean {
    return this.runs.get(id)?.offscreen !== undefined
  }

  create(id: string, url: string): Promise<void> {
    const run = this.runs.get(id)
    if (run === undefined || run.stopped || run.offscreen !== undefined) {
      return Promise.reject(new Error('Only a single offscreen document may be created.'))
    }
    return new Promise<void>((resolve: () => void, reject: (error: Error) => void): void => {
      const made: Offscreen = { page: undefined, finish: undefined }
      const cancel = this.within(START_STEPS, (): void => {
        this.dropOffscreen(run, new Error('The offscreen document did not load.'))
      })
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
    const pages = this.pages()
    // 重建期间没有页面也要保留：它的退出通知可能还没到
    const isNeeded = pages.length > 0 ||
      Array.from(this.runs.values()).some((run: Run): boolean => run.waiting !== undefined)
    if (!isNeeded) {
      this.control = ''
    } else if (this.control === '' && pages.length > 0) {
      this.newControl()
    }
    this.work.show(pages, this.control)
  }

  private newControl(): void {
    this.controls++
    this.control = 'control:' + this.controls
  }

  // 应用在运行的时间满 steps 段后调用一次。返回取消函数
  private within(steps: number, run: () => void): () => void {
    let left = steps
    let cancel = nothing
    const next = (): void => {
      if (left-- > 0) {
        cancel = this.work.later(next, STEP)
      } else {
        run()
      }
    }
    next()
    return (): void => cancel()
  }

  // 在时限内能不能执行脚本。reply 只调用一次，取消后不调用
  private probe(webId: string, reply: (alive: boolean) => void): () => void {
    let done = false
    let cancel = nothing
    const finish = (alive: boolean): void => {
      if (!done) {
        done = true
        cancel()
        reply(alive)
      }
    }
    cancel = this.within(CHECK_STEPS, (): void => finish(false))
    this.work.alive(webId).then((): void => finish(true), (): void => finish(false))
    return (): void => {
      done = true
      cancel()
    }
  }

  private launch(run: Run): void {
    run.waiting = run.waiting ?? []
    run.probe++
    const probe = run.probe
    // 停用、重建之后 probe 会变，这次读取的结果就作废
    const isCurrent = (): boolean => run.probe === probe
    this.limitStart(run)
    this.work.background(run.id).then((page: HostedPage | undefined): void => {
      if (!isCurrent()) {
        if (page !== undefined) {
          this.work.closeWeb(page.webId)
        }
        return
      }
      run.page = page
      if (page === undefined) {
        run.cancel()
        this.settle(run)
        this.work.started(run.id)
      }
      this.show()
    }).catch((): void => {
      if (isCurrent()) {
        this.restart(run)
      }
    })
  }

  // 到时限还没就绪时，先看是不是大家都没有反应
  private limitStart(run: Run): void {
    run.cancel = this.within(START_STEPS, (): void => {
      if (run.page === undefined) {
        this.restart(run)
        return
      }
      run.cancel = this.probe(this.control, (alive: boolean): void => {
        if (alive) {
          this.restart(run)
        } else {
          this.limitStart(run)
        }
      })
    })
  }

  // 先从表里去掉再关闭，关闭引起的 sessionEnded 才不会被当成意外
  private removePage(run: Run): void {
    const webId = run.page?.webId
    run.page = undefined
    run.token = ''
    run.healthy = 0
    run.cancel()
    run.cancel = nothing
    run.probe++
    if (webId !== undefined) {
      this.work.closeWeb(webId)
    }
  }

  private restart(run: Run): void {
    this.removePage(run)
    // 启动失败时不让消息继续等，重建后的消息重新等
    this.settle(run)
    this.retry(run)
    this.show()
  }

  // 失败了一次，还没到上限就马上重建
  private retry(run: Run): void {
    run.failures++
    if (run.failures < MAX_FAILURES) {
      this.launch(run)
    } else {
      this.halt(run)
    }
  }

  private halt(run: Run): void {
    run.stopped = true
    run.stoppedAt = this.work.now()
    run.halts++
    this.settle(run)
    this.dropOffscreen(run, new Error('The extension was stopped.'))
    this.work.changed()
  }

  // 页面已经没用了，马上去掉，消息先等着；等同一次退出的通知都到了再决定。run 为空表示对照网页
  private lose(run: Run | undefined, isCrash: boolean | undefined): void {
    if (this.lost.length === 0) {
      this.cancelDecision()
      this.cancelDecision = this.work.later((): void => this.decide(), EXIT_WINDOW)
    }
    if (run !== undefined) {
      run.waiting = run.waiting ?? []
      this.removePage(run)
      const item: Lost = { run: run, probe: run.probe, isCrash: isCrash }
      this.lost.push(item)
      this.show()
    } else if (isCrash) {
      this.controlCrashed = true
    }
  }

  private decide(): void {
    const isShared = this.controlLost
    const lost = this.lost.filter((item: Lost): boolean => item.run.probe === item.probe)
    const hasCrashed = this.controlCrashed || this.lost.some((item: Lost): boolean => item.isCrash === true)
    this.lost = []
    this.controlLost = false
    this.controlCrashed = false
    this.cancelDecision = nothing
    if (isShared) {
      // 有后台重新显示时才换新的。等待期间也建立的话，它会一直被系统结束又重建
      this.control = ''
    }
    for (const item of lost) {
      // 是谁弄崩了共用的进程无法知道，所以每个后台都算一次失败
      if (isShared ? !hasCrashed : item.isCrash === false) {
        this.reclaim(item.run)
      } else {
        this.retry(item.run)
      }
    }
    this.show()
  }

  // 被系统结束不算失败，但连续发生时越等越久，直到停止
  private reclaim(run: Run): void {
    const wait: number | undefined = RECLAIM_DELAYS[run.reclaims]
    run.reclaims++
    if (wait === undefined) {
      this.halt(run)
    } else if (wait === 0) {
      this.launch(run)
    } else {
      run.cancel = this.work.later((): void => this.launch(run), wait)
    }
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
    run.cancel = this.work.later((): void => this.ask(run, 0, true), CHECK_INTERVAL)
  }

  private passed(run: Run): void {
    run.healthy++
    if (run.healthy >= STABLE_CHECKS) {
      run.failures = 0
      run.reclaims = 0
      run.halts = 0
    }
  }

  // 自己没有反应而对照网页有，连续两次才算。isTimed：定时检查，不是回到前台时加的
  private ask(run: Run, misses: number, isTimed: boolean = false): void {
    run.cancel()
    run.probe++
    const probe = run.probe
    const isCurrent = (): boolean => run.probe === probe
    run.cancel = this.probe(run.page?.webId ?? '', (alive: boolean): void => {
      if (!isCurrent()) {
        return
      }
      if (alive) {
        if (isTimed) {
          this.passed(run)
        }
        this.checkLater(run)
        return
      }
      // 没有回答就不是一直正常
      run.healthy = 0
      run.cancel = this.probe(this.control, (isOthersAlive: boolean): void => {
        if (!isCurrent()) {
          return
        }
        if (!isOthersAlive) {
          this.checkLater(run)
        } else if (misses + 1 >= MAX_MISSES) {
          this.restart(run)
        } else {
          this.ask(run, misses + 1)
        }
      })
    })
  }
}
