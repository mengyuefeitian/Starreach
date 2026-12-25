// 扩展消息路由：一问一答、长连接和事件推送。消息内容只转发，不解析。
// 传输格式见 Bridge.ets。传进来的会话都已由 Sessions.check 核对，方法权限已由 allowed 核对。
//
// 向已被移除的框架推送不会报错，所以清理靠三条：会话结束时调用 leave；
// 有消息等它回复的框架每 30 秒要确认一次，连续两次没有就结束会话；数量上限。
import type { Deliver, Outcome, OutcomeCode, Session, TabTarget } from './Bridge'

// 由原生侧填写。扩展没有权限看到的字段不要填
export interface TabInfo {
  id: number
  index?: number
  windowId?: number
  active?: boolean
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
  // 框架已不存在：调用 Sessions.close(token)。后台页面的会话这样结束时要重建后台
  gone: (token: string) => void
  // 返回取消函数
  later: (run: () => void, ms: number) => () => void
}

interface Endpoint {
  session: Session
  deliver: Deliver
  events: string[]
  // 等后台启动的消息
  waiting: number
  waitingSize: number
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
  receivers: Receiver[]
  // 有接收者没有答复就消失了
  lost: boolean
  resolve: (outcome: Outcome) => void
  cancel: () => void
}

interface Port {
  id: number
  opener: Session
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
// 不只看一次：应用刚从后台恢复时，计时器可能先于网页的确认触发
const MAX_MISSES = 2
// 以下都按每个网页组件里的每个扩展计算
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
  private lastId: number = 0

  constructor(work: RouterWork) {
    this.work = work
  }

  join(session: Session, deliver: Deliver): void {
    const endpoint: Endpoint = { session: session, deliver: deliver, events: [], waiting: 0, waitingSize: 0 }
    this.endpoints.set(session.token, endpoint)
  }

  // 会话结束时调用：结束挂起的回复，断开连接，取消订阅
  leave(token: string): void {
    if (!this.endpoints.delete(token)) {
      return
    }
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
  async send(from: Session, data: string): Promise<Outcome> {
    const sender = this.sender(from)
    if (!await this.awake(from, data.length)) {
      return busy()
    }
    return this.dispatch(from, this.extensionPages(from, ON_MESSAGE), sender, data)
  }

  // tabs.sendMessage：只发给指定标签页里本扩展的脚本和页面
  async tabsSend(from: Session, target: TabTarget, data: string): Promise<Outcome> {
    return this.dispatch(from, this.inTab(from, target, ON_MESSAGE), this.sender(from), data)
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
    this.settle(item, answered('', data))
    return true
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
    const open = Array.from(this.ports.values()).filter((port: Port): boolean => sameOwner(port.opener, from))
    if (open.length >= MAX_PORTS) {
      return busy()
    }
    const port: Port = {
      id: this.nextId(), opener: from, ref: ref,
      receivers: receivers.map((item: Endpoint): string => item.session.token)
    }
    this.ports.set(port.id, port)
    const head: Head = { type: 'connect', port: port.id, name: name, sender: sender }
    receivers.forEach((item: Endpoint): void => { this.deliver(item.session.token, head, '') })
    return answered('', String(port.id))
  }

  post(from: Session, id: number, data: string): boolean {
    const port = this.portOf(from, id)
    if (port === undefined) {
      return false
    }
    this.toOtherSide(port, from.token, 'port', data)
    return true
  }

  closePort(from: Session, id: number): boolean {
    const port = this.portOf(from, id)
    if (port === undefined) {
      return false
    }
    this.leavePort(port, from.token)
    return true
  }

  // 推送事件给订阅了它的会话。toPages 为 false 时只给扩展自己的页面（例如 storage.session 的变化）
  emit(id: string, event: string, data: string, toPages: boolean): void {
    const head: Head = { type: 'event', event: event }
    for (const item of Array.from(this.endpoints.values())) {
      if (item.session.extensionId === id && item.events.indexOf(event) >= 0 &&
        (toPages || item.session.caller === 'extension')) {
        this.deliver(item.session.token, head, data)
      }
    }
  }

  // 推送给一个会话，例如代发请求的分块。会话已结束时返回 false，调用者应停止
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
      const unknown: TabInfo = { id: from.tabId }
      sender.frameId = from.frameId
      sender.tab = this.work.tab(from.extensionId, from.tabId) ?? unknown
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

  // 等后台就绪，最多 30 秒，之后照常发送，没有接收者就报错。等待中的消息太多时返回 false
  private async awake(from: Session, size: number): Promise<boolean> {
    const endpoint = this.endpoints.get(from.token)
    if (endpoint === undefined) {
      return true
    }
    const same = Array.from(this.endpoints.values()).filter((item: Endpoint): boolean => sameOwner(item.session, from))
    const waiting = same.reduce((sum: number, item: Endpoint): number => sum + item.waiting, 0)
    const waitingSize = same.reduce((sum: number, item: Endpoint): number => sum + item.waitingSize, 0)
    if (waiting + this.pendingCount(from) >= MAX_PENDING || waitingSize + size > MAX_WAITING_SIZE) {
      return false
    }
    endpoint.waiting++
    endpoint.waitingSize += size
    await this.wakeWithin(from.extensionId)
    endpoint.waiting--
    endpoint.waitingSize -= size
    return true
  }

  private wakeWithin(id: string): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      const cancel = this.work.later(resolve, WAKE_LIMIT)
      const finish = (): void => {
        cancel()
        resolve()
      }
      try {
        this.work.wake(id).then(finish, finish)
      } catch (error) {
        finish()
      }
    })
  }

  private pendingCount(from: Session): number {
    let count = 0
    this.pending.forEach((item: Pending): void => { count += sameOwner(item.from, from) ? 1 : 0 })
    return count
  }

  private dispatch(from: Session, targets: Endpoint[], sender: Sender, data: string): Promise<Outcome> {
    // 等待期间发送者可能已经关闭
    if (!this.endpoints.has(from.token)) {
      return Promise.resolve(failed('closed', CLOSED))
    }
    if (targets.length === 0) {
      return Promise.resolve(failed('receiver', NO_RECEIVER))
    }
    if (this.pendingCount(from) >= MAX_PENDING) {
      return Promise.resolve(busy())
    }
    return new Promise<Outcome>((resolve: (outcome: Outcome) => void): void => {
      const id = this.nextId()
      const item: Pending = {
        id: id, from: from, lost: false, resolve: resolve,
        receivers: targets.map((target: Endpoint): Receiver => {
          const receiver: Receiver = { token: target.session.token, acked: false, misses: 0 }
          return receiver
        }),
        cancel: this.checkLater(id)
      }
      this.pending.set(id, item)
      const head: Head = { type: 'message', id: id, sender: sender }
      targets.forEach((target: Endpoint): void => { this.deliver(target.session.token, head, data) })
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
        this.end(receiver.token)
      } else {
        this.deliver(receiver.token, head, '')
      }
    }
  }

  private end(token: string): void {
    this.leave(token)
    this.work.gone(token)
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

  private toOtherSide(port: Port, token: string, type: string, data: string): void {
    if (port.opener.token === token) {
      const head: Head = { type: type, port: port.id }
      port.receivers.forEach((one: string): void => { this.deliver(one, head, data) })
    } else {
      const head: Head = { type: type, port: port.id, ref: port.ref }
      this.deliver(port.opener.token, head, data)
    }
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
      this.toOtherSide(port, token, 'disconnect', '')
    }
  }

  private deliver(token: string, head: Head, data: string): boolean {
    const endpoint = this.endpoints.get(token)
    if (endpoint === undefined) {
      return false
    }
    try {
      endpoint.deliver(JSON.stringify(head), data)
      return true
    } catch (error) {
      this.end(token)
      return false
    }
  }
}
