// 扩展消息路由：一问一答、长连接和事件推送。消息内容只转发，不解析。
// 传输格式见 Bridge.ets。传进来的会话都已由 Sessions.check 核对，方法权限已由 allowed 核对。
//
// 向已被移除的框架推送不会报错，所以清理靠三条：会话结束时调用 leave；
// 有消息等它回复的框架每 30 秒要确认一次，连续两次没有就不再等它；数量上限。
import type { Deliver, Outcome, OutcomeCode, Parcel, Session, TabTarget } from './Bridge'

// 由原生侧填写。扩展没有权限看到的字段不要填
export interface TabInfo {
  id: number
  index?: number
  windowId?: number
  active?: boolean
  // 总是以网页组件登记的为准，这里填的会被覆盖
  incognito?: boolean
  status?: string
  url?: string
  title?: string
}

export interface Sender {
  id: string
  url: string
  origin: string
  documentId: string
  // 发送方不在标签页里时没有这两项
  frameId?: number
  tab?: TabInfo
}

export interface RouterWork {
  // 确保扩展的后台在运行：后台脚本执行完（监听已经注册）或启动失败后结束。已在运行时立即结束。
  // 同一次启动期间的多次调用要等同一个结果，消息才能保持先后顺序
  wake: (id: string) => Promise<void>
  tab: (id: string, tabId: number) => TabInfo | undefined
  // 返回取消函数
  later: (run: () => void, ms: number) => () => void
}

interface Endpoint {
  session: Session
  deliver: Deliver
  events: string[]
}

// 一条在等后台启动的消息。单独保存，会话结束后仍计入额度，直到内容真正放开
interface Waiting {
  from: Session
  size: number
  finish: () => void
}

interface Receiver {
  token: string
  // 上次检查之后确认过
  acked: boolean
  misses: number
}

interface Pending {
  id: number
  from: Session
  // 发往哪个网页组件；发给扩展自己的页面时为空
  target: string
  receivers: Receiver[]
  // 有接收者没有答复就消失了
  lost: boolean
  resolve: (outcome: Outcome) => void
  cancel: () => void
}

interface Port {
  id: number
  opener: Session
  // 同 Pending.target
  target: string
  ref: number
  receivers: string[]
}

interface Head {
  type: string
  id?: number | string
  port?: number
  ref?: number
  name?: string
  event?: string
  sender?: Sender
}

const NO_RECEIVER = 'Could not establish connection. Receiving end does not exist.'
const CLOSED = 'The message port closed before a response was received.'
const ON_MESSAGE = 'runtime.onMessage'
const ON_CONNECT = 'runtime.onConnect'
const WAKE_LIMIT = 30000
const ACK_INTERVAL = 30000
// 不只看一次：应用刚从后台恢复时，计时器可能先于网页的确认触发。
// 也只放弃这一条消息，不结束会话：网页可能只是被 alert() 等挡住，之后还会继续运行
const MAX_MISSES = 2
// 以下都按每个网页组件里的每个扩展计算。发往标签页的再按目标网页组件分开，一个标签页不能用光后台的额度
const MAX_PENDING = 1000
const MAX_PORTS = 100
const MAX_WAITING_SIZE = 16 * 1024 * 1024

function failed(code: OutcomeCode, error: string): Outcome {
  const outcome: Outcome = { ok: false, code: code, error: error, data: '' }
  return outcome
}

function answered(code: OutcomeCode, data: string): Outcome {
  const outcome: Outcome = { ok: true, code: code, error: '', data: data }
  return outcome
}

function busy(): Outcome {
  return failed('busy', 'Too many pending messages.')
}

function parcelOf(from: Session | undefined): Parcel {
  const parcel: Parcel = { from: from, charges: new Map() }
  return parcel
}

function sameOwner(left: Session, right: Session): boolean {
  return left.webId === right.webId && left.extensionId === right.extensionId
}

function inTarget(session: Session, target: TabTarget): boolean {
  return session.tabId === target.tabId &&
    (target.frameId === undefined || target.frameId === session.frameId) &&
    (target.documentId === undefined || target.documentId === session.documentId)
}

export class Router {
  private readonly work: RouterWork
  private endpoints: Map<string, Endpoint> = new Map()
  private pending: Map<number, Pending> = new Map()
  private ports: Map<number, Port> = new Map()
  private waiting: Set<Waiting> = new Set()
  private lastId: number = 0

  constructor(work: RouterWork) {
    this.work = work
  }

  // 供 Bridge 使用，与 RouterWork.later 相同
  later(run: () => void, ms: number): () => void {
    return this.work.later(run, ms)
  }

  join(session: Session, deliver: Deliver): void {
    const endpoint: Endpoint = { session: session, deliver: deliver, events: [] }
    this.endpoints.set(session.token, endpoint)
  }

  // 会话结束时调用：结束挂起的回复，断开连接，取消订阅
  leave(token: string): void {
    if (!this.endpoints.delete(token)) {
      return
    }
    this.waiting.forEach((item: Waiting): void => {
      if (item.from.token === token) {
        item.finish()
      }
    })
    for (const item of Array.from(this.pending.values())) {
      if (item.from.token === token) {
        this.settle(item, failed('closed', CLOSED))
      } else {
        this.dropReceiver(item, token, true)
      }
    }
    for (const port of Array.from(this.ports.values())) {
      this.leavePort(port, token)
    }
  }

  listen(session: Session, event: string, on: boolean): boolean {
    const endpoint = this.endpoints.get(session.token)
    if (endpoint === undefined) {
      return false
    }
    endpoint.events = endpoint.events.filter((item: string): boolean => item !== event).concat(on ? [event] : [])
    return true
  }

  // runtime.sendMessage：只发给本扩展自己的页面，不发给页面脚本，也不发给发送者
  // released：不再占着 data 时调用
  async send(from: Session, data: string, released: () => void): Promise<Outcome> {
    const sender = this.sender(from)
    if (!await this.awake(from, data.length)) {
      return busy()
    }
    const answer = this.dispatch(from, this.extensionPages(from, ON_MESSAGE), '', sender, data)
    released()
    return answer
  }

  // tabs.sendMessage：只发给指定标签页里本扩展的脚本和页面
  async tabsSend(from: Session, target: TabTarget, data: string): Promise<Outcome> {
    const targets = this.inTab(from, target, ON_MESSAGE)
    return this.dispatch(from, targets, targets.length === 0 ? '' : targets[0].session.webId, this.sender(from), data)
  }

  // 接收者声明稍后回复，或不回复。不是发给它的消息返回 false
  ack(session: Session, id: number, later: boolean): boolean {
    const item = this.pending.get(id)
    const receiver = item?.receivers.find((one: Receiver): boolean => one.token === session.token)
    if (item === undefined || receiver === undefined) {
      return false
    }
    receiver.acked = true
    if (!later) {
      this.dropReceiver(item, session.token, false)
    }
    return true
  }

  // 第一个回复生效
  reply(session: Session, id: number, data: string): boolean {
    const item = this.pending.get(id)
    if (item === undefined || !item.receivers.some((one: Receiver): boolean => one.token === session.token)) {
      return false
    }
    const outcome = answered('', data)
    outcome.payer = session
    this.settle(item, outcome)
    return true
  }

  // 额度用完，回复没有放进去：发送方得到错误，而不是“没有回复”
  refuseReply(session: Session, id: number): void {
    const item = this.pending.get(id)
    if (item !== undefined && item.receivers.some((one: Receiver): boolean => one.token === session.token)) {
      this.settle(item, busy())
    }
  }

  // target 为空时是 runtime.connect，否则是 tabs.connect。成功时数据为连接编号
  async connect(from: Session, name: string, ref: number, target: TabTarget | undefined): Promise<Outcome> {
    const sender = this.sender(from)
    if (target === undefined && !await this.awake(from, 0)) {
      return busy()
    }
    if (!this.endpoints.has(from.token)) {
      return failed('closed', CLOSED)
    }
    const receivers = target === undefined ? this.extensionPages(from, ON_CONNECT) : this.inTab(from, target, ON_CONNECT)
    if (receivers.length === 0) {
      return failed('receiver', NO_RECEIVER)
    }
    const web = target === undefined ? '' : receivers[0].session.webId
    const open = Array.from(this.ports.values()).filter((port: Port): boolean =>
      port.target === web && sameOwner(port.opener, from))
    if (open.length >= MAX_PORTS) {
      return busy()
    }
    const port: Port = {
      id: this.nextId(), opener: from, target: web, ref: ref,
      receivers: receivers.map((item: Endpoint): string => item.session.token)
    }
    this.ports.set(port.id, port)
    const head: Head = { type: 'connect', port: port.id, name: name, sender: sender }
    const parcel = parcelOf(from)
    const refused = receivers.filter((item: Endpoint): boolean => !this.deliver(item.session.token, head, '', parcel))
    if (refused.length === receivers.length) {
      this.ports.delete(port.id)
      return busy()
    }
    refused.forEach((item: Endpoint): void => this.leavePort(port, item.session.token))
    return answered('', String(port.id))
  }

  // 对方积压太多、放不进去时断开它，而不是悄悄丢掉一条。断开后返回 false，双方都会收到 disconnect
  post(from: Session, id: number, data: string): boolean {
    const port = this.portOf(from, id)
    if (port === undefined) {
      return false
    }
    const parcel = parcelOf(from)
    const others = port.opener.token === from.token ? port.receivers.slice() : [port.opener.token]
    others.filter((one: string): boolean => !this.deliver(one, this.portHead(port, one, 'port'), data, parcel))
      .forEach((one: string): void => this.cut(port, one))
    return this.ports.has(port.id)
  }

  // 额度用完，from 发的一条没有放进去：断开它自己，对方也会知道
  refusePost(from: Session, id: number): void {
    const port = this.portOf(from, id)
    if (port !== undefined) {
      this.cut(port, from.token)
    }
  }

  private cut(port: Port, token: string): void {
    this.deliver(token, this.portHead(port, token, 'disconnect'), '')
    this.leavePort(port, token)
  }

  closePort(from: Session, id: number): boolean {
    const port = this.portOf(from, id)
    if (port === undefined) {
      return false
    }
    this.leavePort(port, from.token)
    return true
  }

  // 推送事件给订阅了它的会话。toPages 为 false 时只给扩展自己的页面（例如 storage.session 的变化）。
  // from 是引起它的会话，由应用引起的没有。积压太多的会话收不到这一次
  emit(id: string, event: string, data: string, toPages: boolean, from?: Session): void {
    const head: Head = { type: 'event', event: event }
    const parcel = parcelOf(from)
    for (const item of Array.from(this.endpoints.values())) {
      if (item.session.extensionId === id && item.events.indexOf(event) >= 0 &&
        (toPages || item.session.caller === 'extension')) {
        this.deliver(item.session.token, head, data, parcel)
      }
    }
  }

  // 扩展在这个标签页主框架里的内容脚本所在的文档。换页时新旧会话可能同时在，会有不止一个
  documentsIn(id: string, tabId: number): string[] {
    const found: string[] = []
    this.endpoints.forEach((item: Endpoint): void => {
      const session = item.session
      if (session.extensionId === id && session.tabId === tabId && session.frameId === 0 && session.caller === 'page') {
        found.push(session.documentId)
      }
    })
    return found
  }

  // 扩展自己的页面里有没有订阅以 prefix 开头的事件
  isHeard(id: string, prefix: string): boolean {
    return Array.from(this.endpoints.values()).some((item: Endpoint): boolean => item.session.extensionId === id &&
      item.session.caller === 'extension' && item.events.some((event: string): boolean => event.startsWith(prefix)))
  }

  // 推送给一个会话，例如代发请求的分块。会话已结束或已从头开始时返回 false，调用者应停止
  push(token: string, type: string, id: string, data: string): boolean {
    const head: Head = { type: type, id: id }
    return this.deliver(token, head, data)
  }

  private nextId(): number {
    this.lastId++
    return this.lastId
  }

  private sender(from: Session): Sender {
    const sender: Sender = { id: from.extensionId, url: from.url, origin: from.origin, documentId: from.documentId }
    if (from.tabId >= 0) {
      const info = this.work.tab(from.extensionId, from.tabId)
      const tab: TabInfo = {
        id: from.tabId, index: info?.index, windowId: info?.windowId, active: info?.active,
        incognito: from.incognito, status: info?.status, url: info?.url, title: info?.title
      }
      sender.frameId = from.frameId
      sender.tab = tab
    }
    return sender
  }

  private listeners(from: Session, event: string): Endpoint[] {
    return Array.from(this.endpoints.values()).filter((item: Endpoint): boolean =>
      item.session.extensionId === from.extensionId && item.session.token !== from.token &&
        item.events.indexOf(event) >= 0)
  }

  private extensionPages(from: Session, event: string): Endpoint[] {
    return this.listeners(from, event).filter((item: Endpoint): boolean => item.session.caller === 'extension')
  }

  private inTab(from: Session, target: TabTarget, event: string): Endpoint[] {
    return this.listeners(from, event).filter((item: Endpoint): boolean => inTarget(item.session, target))
  }

  // 等后台就绪，最多 30 秒，之后照常发送，没有接收者就报错。会话结束时立即停止等待。等待中的消息太多时返回 false
  private async awake(from: Session, size: number): Promise<boolean> {
    if (!this.endpoints.has(from.token)) {
      return true
    }
    let count = this.pendingCount(from, '')
    let total = size
    this.waiting.forEach((item: Waiting): void => {
      if (sameOwner(item.from, from)) {
        count++
        total += item.size
      }
    })
    if (count >= MAX_PENDING || total > MAX_WAITING_SIZE) {
      return false
    }
    const item: Waiting = { from: from, size: size, finish: (): void => {} }
    this.waiting.add(item)
    await this.wakeWithin(item)
    this.waiting.delete(item)
    return true
  }

  private wakeWithin(item: Waiting): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      const cancel = this.work.later(resolve, WAKE_LIMIT)
      item.finish = (): void => {
        cancel()
        resolve()
      }
      try {
        this.work.wake(item.from.extensionId).then(item.finish, item.finish)
      } catch (error) {
        item.finish()
      }
    })
  }

  private pendingCount(from: Session, target: string): number {
    let count = 0
    this.pending.forEach((item: Pending): void => { count += item.target === target && sameOwner(item.from, from) ? 1 : 0 })
    return count
  }

  private dispatch(from: Session, targets: Endpoint[], web: string, sender: Sender, data: string): Promise<Outcome> {
    // 等待期间发送者可能已经关闭
    if (!this.endpoints.has(from.token)) {
      return Promise.resolve(failed('closed', CLOSED))
    }
    if (targets.length === 0) {
      return Promise.resolve(failed('receiver', NO_RECEIVER))
    }
    if (this.pendingCount(from, web) >= MAX_PENDING) {
      return Promise.resolve(busy())
    }
    return new Promise<Outcome>((resolve: (outcome: Outcome) => void): void => {
      const id = this.nextId()
      const item: Pending = {
        id: id, from: from, target: web, lost: false, resolve: resolve,
        receivers: targets.map((target: Endpoint): Receiver => {
          const receiver: Receiver = { token: target.session.token, acked: false, misses: 0 }
          return receiver
        }),
        cancel: this.checkLater(id)
      }
      this.pending.set(id, item)
      const head: Head = { type: 'message', id: id, sender: sender }
      const parcel = parcelOf(from)
      const refused = targets.filter((target: Endpoint): boolean => !this.deliver(target.session.token, head, data, parcel))
      if (refused.length === targets.length) {
        this.settle(item, busy())
      } else {
        refused.forEach((target: Endpoint): void => this.dropReceiver(item, target.session.token, true))
      }
    })
  }

  private checkLater(id: number): () => void {
    return this.work.later((): void => this.check(id), ACK_INTERVAL)
  }

  // 还在等回复时定期询问接收者是否还在，回复本身没有时限
  private check(id: number): void {
    const item = this.pending.get(id)
    if (item === undefined) {
      return
    }
    item.cancel = this.checkLater(id)
    const head: Head = { type: 'ping', id: id }
    for (const receiver of item.receivers.slice()) {
      receiver.misses = receiver.acked ? 0 : receiver.misses + 1
      receiver.acked = false
      if (receiver.misses >= MAX_MISSES) {
        this.dropReceiver(item, receiver.token, true)
      } else {
        this.deliver(receiver.token, head, '')
      }
    }
  }

  private dropReceiver(item: Pending, token: string, lost: boolean): void {
    const rest = item.receivers.filter((one: Receiver): boolean => one.token !== token)
    if (rest.length === item.receivers.length) {
      return
    }
    item.receivers = rest
    item.lost = item.lost || lost
    if (rest.length === 0) {
      this.settle(item, item.lost ? failed('closed', CLOSED) : answered('none', ''))
    }
  }

  private settle(item: Pending, outcome: Outcome): void {
    if (this.pending.delete(item.id)) {
      item.cancel()
      item.resolve(outcome)
    }
  }

  private portOf(session: Session, id: number): Port | undefined {
    const port = this.ports.get(id)
    return port !== undefined &&
      (port.opener.token === session.token || port.receivers.indexOf(session.token) >= 0) ? port : undefined
  }

  private portHead(port: Port, to: string, type: string): Head {
    const plain: Head = { type: type, port: port.id }
    const opener: Head = { type: type, port: port.id, ref: port.ref }
    return port.opener.token === to ? opener : plain
  }

  // 发起方离开，或最后一个接收方离开，连接就断开
  private leavePort(port: Port, token: string): void {
    const rest = port.receivers.filter((one: string): boolean => one !== token)
    if (port.opener.token !== token) {
      if (rest.length === port.receivers.length) {
        return
      }
      port.receivers = rest
    }
    if ((port.opener.token === token || rest.length === 0) && this.ports.delete(port.id)) {
      const others = port.opener.token === token ? port.receivers : [port.opener.token]
      others.forEach((one: string): void => { this.deliver(one, this.portHead(port, one, 'disconnect'), '') })
    }
  }

  // 没有 parcel 的是一定要送到的短内容，和由发送方等着取的代发请求
  private deliver(token: string, head: Head, data: string, parcel?: Parcel): boolean {
    return this.endpoints.get(token)?.deliver(JSON.stringify(head), data, parcel) ?? false
  }
}
