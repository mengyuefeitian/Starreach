// 扩展接口桥：网页、扩展页面和原生之间的协议、调用方分级和会话。
//
// 网页有敌意：它能直接调用桥，也可能拿到本页的密钥和令牌。所以扩展 ID、标签页和来源只取自原生侧保存的会话，
// 不取自消息；页面脚本能用的方法只有 PAGE_METHODS。
//
// 平台侧（每个网页组件注册一个名为 EXTENSION_BRIDGE 的对象，与密码桥分开）只做转发，三个方法的第一行都必须同步调用
// controller.getLastJavascriptProxyCallingFrameUrl()，不能放在 await 或回调之后，取不到就传空：
//   open(key, deliver)                 同步   → Bridge.open
//   moduleUrl(token, path)             同步   → Bridge.moduleUrl
//   call(token, method, args, data)    Promise → Bridge.call
// 三个方法都不抛异常，call 的 Promise 不会 reject。
//
// 平台侧还要通知 Sessions：
//   addWeb(webId, tabId, incognito)    组件建立时；不是标签页的（后台、offscreen）tabId 为 -1
//   grant(webId, id)                   返回密钥，写进该扩展在本组件的注入脚本，跳转后仍有效
//   starting(webId, url)               主页面开始跳转（onLoadIntercept，重定向时再调用一次）
//   navigated(webId, url, declared)    主页面换了文档时（onNavigationEntryCommitted）；pushState 和 # 变化不能调用。
//                                      declared：应用自己用 ExpectedPage 声明并打开的扩展页面。
//                                      模拟器上约十分之一的跳转里，新文档的 open 比这个通知早到，靠 starting 认出它们
//   closeWeb(webId)                    组件销毁或渲染进程退出时。退出后重建要重新 addWeb、grant
//   closeExtension(id)                 扩展停用、删除或更新时
//   closeIncognito(id)                 关闭扩展的无痕开关时，只结束无痕网页里的会话
//
// 传输格式。应答是一段文本：第一行为 JSON，换行之后全部是数据，数据不再转义：
//   （垫片见 rawfile/extension/shim.js，startData 的内容见 ShimData.ets，其余方法的参数见 NativeHandlers.ets）
//   call 的应答  {"ok":true|false,"code":"","error":""}\n<数据>
//   open 的应答  {"ok":true,"token","caller","extensionId","documentId","moduleName","modulePassword"}\n<startData 的内容>
//                失败为空字符串
// args 是 JSON 对象文本，最多 8 KB；data 最多 4 MB（UTF-8），没有时传空字符串，两者都必须是字符串。
// 消息内容放在 data，是发送方 JSON.stringify 的结果；原生侧不解析，接收方解析失败时按没有监听者处理。二进制用 base64。
// ok 为 true 且 code 为 none：有监听者但都不回复。code 的含义见 OutcomeCode。
//
// 推送：deliver(head, data)，head 是 JSON 文本：
//   {"type":"message","id","sender"}         data 为消息。收到后立即调用一次 message.ack 或 message.reply
//   {"type":"ping","id"}                    消息 id 还没有回复，每 30 秒问一次。仍在处理就调用 message.ack 的 later:true，
//                                           已不处理用 later:false；连续两次没有确认就不再等它回复这条消息，
//                                           会话和订阅保留，之后的消息照常送达
//   {"type":"connect","port","name","sender"}
//   {"type":"port","port","ref"?}            data 为消息
//   {"type":"disconnect","port","ref"?}
//   {"type":"event","event"}                 data 为事件参数的 JSON 数组；storage.onChanged 例外，见 StorageArea.ets
//   {"type":其他,"id"}                       由 Router.push 发出，例如代发请求的分块
// ref 是连接发起方自己编的整数，只发还给它：port 事件可能早于 runtime.connect 的应答到达，用 ref 对应。
//
// 由桥自己处理的方法（其余交给 BridgeWork.handle）：
//   runtime.sendMessage  data                                     应答数据为回复
//   runtime.connect      {name, ref}                              应答数据为 port 编号
//   tabs.sendMessage     {tabId, frameId?, documentId?}  data
//   tabs.connect         {tabId, frameId?, documentId?, name, ref}
//   message.ack          {id, later}                              later 为 true 表示稍后回复，false 表示不回复
//   message.reply        {id}  data                               失败（例如超过 4 MB）时改用 message.ack 的 later:false，免得发送方一直等
//   port.post            {port}  data        port.close  {port}
//   events.listen        {event, on}
//   session.close        {later?}                                 框架卸载（pagehide）时调用，只结束自己的会话。
//                                                                 later 为 true 时 1 秒后才结束，这期间仍可保存数据
//
// 限制：
// - 拿到密钥的框架可以反复握手，挤掉同一标签页里本扩展的其他子框架会话；影响不到主页面和其他标签页。
// - 只有 http、https 网页和应用打开的扩展页面能握手，srcdoc、about:blank、file 等框架不能。
// - 沙盒 iframe 的来源是 null，但平台返回的仍是它原来的地址，这里分辨不出。网页里的沙盒框架本来就只算页面；
//   扩展页面里嵌自己的沙盒页面要靠资源服务拒绝（见 Resources.ets 的 isOwnPage）。
// - 子框架跳到同源的新文档时，旧会话到 session.close、主页面跳转或数量上限时才清理。
import type { Router } from './Messaging'

export type Caller = 'page' | 'extension'

// none 没有回复；receiver 没有接收者；closed 对方已关闭；session 令牌无效；method 不允许的方法；
// input 参数不对；size 太大；busy 未完成的太多；failed 执行失败
export type OutcomeCode = '' | 'none' | 'receiver' | 'closed' | 'session' | 'method' | 'input' | 'size' | 'busy' | 'failed'

export interface Outcome {
  ok: boolean
  code: OutcomeCode
  // 可直接作为 lastError.message
  error: string
  data: string
}

export type Args = Record<string, Object | null>

// 网页传来的值，实际类型不可信
export type Raw = Object | null | undefined

export type Deliver = (head: string, data: string) => void

export interface Session {
  token: string
  webId: string
  // 不是标签页时为 -1
  tabId: number
  incognito: boolean
  extensionId: string
  caller: Caller
  origin: string
  // 最近一次调用时平台给出的框架地址
  url: string
  // 0 为主页面；其余由原生侧编号，不重复使用
  frameId: number
  // 会告诉其他框架，与令牌无关
  documentId: string
  moduleName: string
  modulePassword: string
}

export interface TabTarget {
  tabId: number
  frameId?: number
  documentId?: string
}

export interface BridgeWork {
  // 握手时一并交给垫片的数据（manifest、语言文件等），供同步接口使用
  startData: (id: string) => string
  // 一次性模块地址：ModuleUrls.issue(extensionId, path, modulePrologue(moduleName, modulePassword))
  moduleUrl: (session: Session, path: string) => string
  // 方法已通过 allowed，参数内容还没有检查。storage 的 session 区域只给 caller 为 extension 的会话
  handle: (session: Session, method: string, args: Args, data: string) => Promise<Outcome>
}

interface Grant {
  key: string
  extensionId: string
  // 本次主页面跳转后，主页面是否已经握手
  mainOpened: boolean
}

interface WebView {
  webId: string
  tabId: number
  incognito: boolean
  mainUrl: string
  // 应用在主页面打开的是哪个扩展的页面，否则为空
  owner: string
  grants: Grant[]
  // 正在跳转去的地址，没有时为空
  nextUrl: string
  // 开始跳转时已有的会话，它们属于旧文档
  old: string[]
}

interface OpenedHead {
  ok: boolean
  token: string
  caller: Caller
  extensionId: string
  documentId: string
  moduleName: string
  modulePassword: string
}

interface OutcomeHead {
  ok: boolean
  code: OutcomeCode
  error: string
}

// 网页里看到的名字，垫片里写的是同一个
export const EXTENSION_BRIDGE = 'starreachExtension'

const MAX_DATA = 4 * 1024 * 1024
const MAX_ARGS = 8 * 1024
const MAX_PATH = 1024
const MAX_NAME = 1024
// 每个网页组件里每个扩展的会话数
const MAX_SESSIONS = 100
// 离开的网页最后几次保存要在这之前到达
const LEAVE_TIME = 1000

// 与 Resources.ets 的规则相同，由测试保证一致
const EXTENSION_PAGE = /^starreach-extension:\/\/([a-p]{32})\/[^?#]/
const SITE = /^(https?):\/\/(?:[^\/?#@\\]*@)?(\[[0-9a-f:.]+\]|[^\/?#:@\\\s]+)(?::(\d+))?(?:[\/?#]|$)/i

const PAGE_METHODS: Set<string> = new Set([
  'runtime.sendMessage', 'runtime.connect', 'message.ack', 'message.reply', 'port.post', 'port.close',
  'events.listen', 'session.close', 'i18n.detectLanguage',
  'storage.get', 'storage.set', 'storage.remove', 'storage.clear', 'storage.getBytesInUse'
])
const EXTENSION_METHODS: Set<string> = new Set([
  'tabs.query', 'tabs.get', 'tabs.create', 'tabs.sendMessage', 'tabs.connect', 'fetch', 'fetch.cancel',
  'runtime.getContexts', 'offscreen.createDocument', 'offscreen.closeDocument', 'offscreen.hasDocument',
  'alarms.create', 'alarms.get', 'alarms.getAll', 'alarms.clear', 'alarms.clearAll', 'page.ready'
])
const PAGE_EVENTS: Set<string> = new Set(['runtime.onMessage', 'runtime.onConnect', 'storage.onChanged'])
const EXTENSION_EVENTS: Set<string> = new Set([
  'runtime.onInstalled', 'runtime.onStartup', 'tabs.onActivated', 'tabs.onUpdated', 'tabs.onRemoved', 'alarms.onAlarm'
])

// 不是扩展页面地址时返回空
function extensionOf(url: string): string {
  const found = EXTENSION_PAGE.exec(url)
  return found === null ? '' : found[1]
}

// 认不出的地址返回空，空和空不算同源
function originOf(url: string): string {
  const id = extensionOf(url)
  if (id !== '') {
    return 'starreach-extension://' + id
  }
  const found = SITE.exec(url)
  if (found === null) {
    return ''
  }
  const scheme = found[1].toLowerCase()
  const port = found[3] ?? ''
  const usual = port === '' || Number(port) === (scheme === 'https' ? 443 : 80)
  return scheme + '://' + found[2].toLowerCase() + (usual ? '' : ':' + Number(port))
}

function withoutHash(url: string): string {
  const hash = url.indexOf('#')
  return hash < 0 ? url : url.substring(0, hash)
}

// owner：应用在这个网页组件的主页面里打开的扩展页面属于谁。只看框架地址不够，网页可以嵌入可公开的扩展页面
export function callerKind(frameUrl: string, id: string, owner: string): Caller {
  return id !== '' && owner === id && extensionOf(frameUrl) === id ? 'extension' : 'page'
}

export function allowed(caller: Caller, method: string): boolean {
  return PAGE_METHODS.has(method) || (caller === 'extension' && EXTENSION_METHODS.has(method))
}

function eventAllowed(caller: Caller, event: string): boolean {
  return PAGE_EVENTS.has(event) || (caller === 'extension' && EXTENSION_EVENTS.has(event))
}

function exceedsBytes(text: string, limit: number): boolean {
  if (text.length > limit) {
    return true
  }
  if (text.length * 3 <= limit) {
    return false
  }
  let bytes = 0
  for (let index = 0; index < text.length; index++) {
    const unit = text.charCodeAt(index)
    // 代理对的两半各算 2 字节，共 4 字节
    bytes += unit < 0x80 ? 1 : unit < 0x800 || (unit >= 0xD800 && unit <= 0xDFFF) ? 2 : 3
  }
  return bytes > limit
}

function parseArgs(text: Raw): Args | undefined {
  if (typeof text !== 'string' || (text as string).length > MAX_ARGS) {
    return undefined
  }
  try {
    const value = JSON.parse(text as string) as Object | null
    return typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Args : undefined
  } catch (error) {
    return undefined
  }
}

function textArg(args: Args, name: string): string | undefined {
  const value = args[name]
  return typeof value === 'string' && (value as string).length <= MAX_NAME ? value as string : undefined
}

// 非负整数
function numberArg(args: Args, name: string): number | undefined {
  const value = args[name]
  return typeof value === 'number' && Number.isSafeInteger(value as number) && (value as number) >= 0 ?
    value as number : undefined
}

function tabTarget(args: Args): TabTarget | undefined {
  const tabId = numberArg(args, 'tabId')
  const frameId = numberArg(args, 'frameId')
  const documentId = textArg(args, 'documentId')
  // 写了但类型不对时拒绝，不能当作没有写而发给所有框架
  if (tabId === undefined || (args['frameId'] !== undefined && frameId === undefined) ||
    (args['documentId'] !== undefined && documentId === undefined)) {
    return undefined
  }
  const target: TabTarget = { tabId: tabId, frameId: frameId, documentId: documentId }
  return target
}

function failure(code: OutcomeCode, error: string): Outcome {
  const outcome: Outcome = { ok: false, code: code, error: error, data: '' }
  return outcome
}

function badInput(): Outcome {
  return failure('input', 'Invalid arguments.')
}

function reply(outcome: Outcome): string {
  const head: OutcomeHead = { ok: outcome.ok, code: outcome.code, error: outcome.error }
  return JSON.stringify(head) + '\n' + outcome.data
}

// 网页组件、密钥和会话。整个应用一个实例。
export class Sessions {
  // 返回 16 到 63 个字母和数字，必须无法预测
  private readonly random: () => string
  // 会话因任何原因结束时调用一次：清理订阅和挂起的回复，取消它发起的请求
  private readonly closed: (session: Session) => void
  private webs: WebView[] = []
  private sessions: Session[] = []
  private lastFrame: number = 0

  constructor(random: () => string, closed: (session: Session) => void) {
    this.random = random
    this.closed = closed
  }

  addWeb(webId: string, tabId: number, incognito: boolean): void {
    this.closeWeb(webId)
    const web: WebView = {
      webId: webId, tabId: tabId, incognito: incognito, mainUrl: '', owner: '', grants: [], nextUrl: '', old: []
    }
    this.webs = this.webs.concat([web])
  }

  // 组件没有登记时返回空。再次调用会换掉旧密钥，已建立的会话不受影响
  grant(webId: string, id: string): string {
    const web = this.web(webId)
    if (web === undefined) {
      return ''
    }
    const before = web.grants.find((item: Grant): boolean => item.extensionId === id)
    const grant: Grant = { key: this.random(), extensionId: id, mainOpened: before?.mainOpened ?? false }
    web.grants = web.grants.filter((item: Grant): boolean => item.extensionId !== id).concat([grant])
    return grant.key
  }

  starting(webId: string, url: string): void {
    const web = this.web(webId)
    if (web !== undefined) {
      web.nextUrl = url
      web.old = this.sessions.filter((session: Session): boolean => session.webId === webId)
        .map((session: Session): string => session.token)
    }
  }

  navigated(webId: string, url: string, declared: boolean): void {
    const web = this.web(webId)
    const early = declared || web === undefined ? [] : this.openedEarly(web, url)
    this.end((session: Session): boolean => session.webId === webId && early.indexOf(session) < 0)
    if (web !== undefined) {
      web.mainUrl = url
      web.nextUrl = ''
      web.old = []
      web.owner = declared ? extensionOf(url) : ''
      web.grants.forEach((grant: Grant): void => {
        grant.mainOpened = early.some((session: Session): boolean => session.extensionId === grant.extensionId)
      })
      early.forEach((session: Session): void => { session.frameId = 0 })
    }
  }

  // 新文档已经握手的主页面会话，每个扩展最多一个。没有报告过开始跳转时分不清新旧，一个都不算
  private openedEarly(web: WebView, url: string): Session[] {
    const found = web.nextUrl === '' ? [] : this.sessions.filter((session: Session): boolean =>
      session.webId === web.webId && web.old.indexOf(session.token) < 0 && session.caller === 'page' &&
        withoutHash(session.url) === withoutHash(url))
    return found.filter((session: Session, at: number): boolean =>
      found.findIndex((other: Session): boolean => other.extensionId === session.extensionId) === at)
  }

  // 密钥、组件或框架地址不对时返回 undefined
  open(key: string, webId: string, frameUrl: string): Session | undefined {
    const web = this.web(webId)
    const grant = web?.grants.find((item: Grant): boolean => item.key === key)
    const origin = originOf(frameUrl)
    if (web === undefined || grant === undefined || origin === '') {
      return undefined
    }
    const caller = callerKind(frameUrl, grant.extensionId, web.owner)
    // 网页里嵌入的扩展页面没有扩展身份，也不能以 page 身份冒用扩展的来源
    if (caller === 'page' && extensionOf(frameUrl) !== '') {
      return undefined
    }
    this.makeRoom(webId, grant.extensionId)
    const session: Session = {
      token: this.random(), webId: webId, tabId: web.tabId, incognito: web.incognito,
      extensionId: grant.extensionId, caller: caller,
      origin: origin, url: frameUrl, frameId: this.frameNumber(web, grant, frameUrl), documentId: this.random(),
      moduleName: 'm' + this.random(), modulePassword: this.random()
    }
    this.sessions = this.sessions.concat([session])
    return session
  }

  // 令牌只在发给它的组件和来源里有效
  check(token: string, webId: string, frameUrl: string): Session | undefined {
    const session = this.sessions.find((item: Session): boolean => item.token === token && item.webId === webId)
    if (session === undefined || originOf(frameUrl) !== session.origin ||
      callerKind(frameUrl, session.extensionId, this.web(webId)?.owner ?? '') !== session.caller) {
      return undefined
    }
    session.url = frameUrl
    return session
  }

  close(token: string): void {
    this.end((session: Session): boolean => session.token === token)
  }

  closeWeb(webId: string): void {
    this.webs = this.webs.filter((web: WebView): boolean => web.webId !== webId)
    this.end((session: Session): boolean => session.webId === webId)
  }

  closeExtension(id: string): void {
    this.revoke(id, false)
  }

  closeIncognito(id: string): void {
    this.revoke(id, true)
  }

  private revoke(id: string, onlyIncognito: boolean): void {
    this.webs.filter((web: WebView): boolean => web.incognito || !onlyIncognito).forEach((web: WebView): void => {
      web.grants = web.grants.filter((grant: Grant): boolean => grant.extensionId !== id)
    })
    this.end((session: Session): boolean => session.extensionId === id && (session.incognito || !onlyIncognito))
  }

  private web(webId: string): WebView | undefined {
    return this.webs.find((web: WebView): boolean => web.webId === webId)
  }

  // 平台不提供框架编号。注入脚本在主页面里早于任何子框架运行，
  // 所以跳转后第一个地址与主页面相同的握手就是主页面；不采信网页自报的位置
  private frameNumber(web: WebView, grant: Grant, frameUrl: string): number {
    if (!grant.mainOpened && withoutHash(frameUrl) === withoutHash(web.mainUrl)) {
      grant.mainOpened = true
      return 0
    }
    if (web.nextUrl !== '' && withoutHash(frameUrl) === withoutHash(web.nextUrl) &&
      !this.sessions.some((item: Session): boolean => item.webId === web.webId && item.frameId === 0 &&
        item.extensionId === grant.extensionId && web.old.indexOf(item.token) < 0)) {
      return 0
    }
    this.lastFrame++
    return this.lastFrame
  }

  // 被移除的框架不会报错，满了就丢掉最早的子框架，主页面保留
  private makeRoom(webId: string, id: string): void {
    const same = this.sessions.filter((item: Session): boolean => item.webId === webId && item.extensionId === id)
    const oldest = same.find((item: Session): boolean => item.frameId !== 0)
    if (same.length >= MAX_SESSIONS && oldest !== undefined) {
      this.close(oldest.token)
    }
  }

  private end(matches: (session: Session) => boolean): void {
    const ended = this.sessions.filter(matches)
    this.sessions = this.sessions.filter((session: Session): boolean => ended.indexOf(session) < 0)
    for (const session of ended) {
      try {
        this.closed(session)
      } catch (error) {
        // 一个会话清理失败，不能让其余会话留着，也不能打断跳转和关闭
        console.error('Extension session cleanup failed')
      }
    }
  }
}

// 整个应用一个实例。参数里来自网页的值都是 Raw。
export class Bridge {
  private readonly sessions: Sessions
  private readonly router: Router
  private readonly work: BridgeWork
  // 已经安排稍后结束的会话
  private readonly leaving: Set<string> = new Set()

  constructor(sessions: Sessions, router: Router, work: BridgeWork) {
    this.sessions = sessions
    this.router = router
    this.work = work
  }

  open(webId: string, frameUrl: string, key: Raw, deliver: Raw): string {
    if (typeof key !== 'string' || typeof deliver !== 'function') {
      return ''
    }
    const session = this.sessions.open(key as string, webId, frameUrl)
    if (session === undefined) {
      return ''
    }
    try {
      const head: OpenedHead = {
        ok: true, token: session.token, caller: session.caller, extensionId: session.extensionId,
        documentId: session.documentId, moduleName: session.moduleName, modulePassword: session.modulePassword
      }
      const text = JSON.stringify(head) + '\n' + this.work.startData(session.extensionId)
      this.router.join(session, deliver as Deliver)
      return text
    } catch (error) {
      this.sessions.close(session.token)
      return ''
    }
  }

  // 失败时返回空
  moduleUrl(webId: string, frameUrl: string, token: Raw, path: Raw): string {
    const session = this.session(webId, frameUrl, token)
    if (session === undefined || typeof path !== 'string' || (path as string).length > MAX_PATH) {
      return ''
    }
    try {
      return this.work.moduleUrl(session, path as string)
    } catch (error) {
      return ''
    }
  }

  async call(webId: string, frameUrl: string, token: Raw, method: Raw, args: Raw, data: Raw): Promise<string> {
    const session = this.session(webId, frameUrl, token)
    if (session === undefined) {
      return reply(failure('session', 'Extension context invalidated.'))
    }
    if (typeof method !== 'string' || !allowed(session.caller, method as string)) {
      return reply(failure('method', 'This method is not available here.'))
    }
    const values = parseArgs(args)
    if (values === undefined || typeof data !== 'string') {
      return reply(badInput())
    }
    if (exceedsBytes(data as string, MAX_DATA)) {
      return reply(failure('size', 'Message exceeded maximum allowed size of 4MB.'))
    }
    return this.finish(this.run(session, method as string, values, data as string))
  }

  // 单独成函数：等待期间不占着调用的 data，它可能有 4 MB
  private async finish(work: Promise<Outcome>): Promise<string> {
    try {
      return reply(await work)
    } catch (error) {
      // 原因可能含本机路径，不告诉网页
      return reply(failure('failed', 'The operation failed.'))
    }
  }

  private session(webId: string, frameUrl: string, token: Raw): Session | undefined {
    return typeof token === 'string' ? this.sessions.check(token as string, webId, frameUrl) : undefined
  }

  private async run(session: Session, method: string, args: Args, data: string): Promise<Outcome> {
    switch (method) {
      case 'runtime.sendMessage':
        return this.router.send(session, data)
      case 'runtime.connect':
        return this.connect(session, args, undefined)
      case 'tabs.sendMessage':
      case 'tabs.connect':
        return this.toTab(session, method, args, data)
      case 'message.ack':
      case 'message.reply':
        return this.answer(session, method, args, data)
      case 'port.post':
      case 'port.close':
        return this.port(session, method, args, data)
      case 'events.listen':
        return this.listen(session, args)
      case 'session.close':
        if (args['later'] === true) {
          this.closeLater(session.token)
        } else {
          this.sessions.close(session.token)
        }
        return this.done(true)
      default:
        return this.work.handle(session, method, args, data)
    }
  }

  private closeLater(token: string): void {
    if (this.leaving.has(token)) {
      return
    }
    this.leaving.add(token)
    this.router.later((): void => {
      this.leaving.delete(token)
      this.sessions.close(token)
    }, LEAVE_TIME)
  }

  private done(found: boolean): Outcome {
    const outcome: Outcome = { ok: true, code: '', error: '', data: '' }
    return found ? outcome : failure('closed', 'The message port is closed.')
  }

  private async toTab(session: Session, method: string, args: Args, data: string): Promise<Outcome> {
    const target = tabTarget(args)
    if (target === undefined) {
      return badInput()
    }
    return method === 'tabs.connect' ? this.connect(session, args, target) : this.router.tabsSend(session, target, data)
  }

  private async connect(session: Session, args: Args, target: TabTarget | undefined): Promise<Outcome> {
    const name = textArg(args, 'name')
    const ref = numberArg(args, 'ref')
    return name === undefined || ref === undefined ? badInput() : this.router.connect(session, name, ref, target)
  }

  private answer(session: Session, method: string, args: Args, data: string): Outcome {
    const id = numberArg(args, 'id')
    const later = args['later']
    if (id === undefined || (method === 'message.ack' && typeof later !== 'boolean')) {
      return badInput()
    }
    return this.done(method === 'message.ack' ? this.router.ack(session, id, later === true) :
      this.router.reply(session, id, data))
  }

  private port(session: Session, method: string, args: Args, data: string): Outcome {
    const id = numberArg(args, 'port')
    if (id === undefined) {
      return badInput()
    }
    return this.done(method === 'port.post' ? this.router.post(session, id, data) : this.router.closePort(session, id))
  }

  private listen(session: Session, args: Args): Outcome {
    const event = textArg(args, 'event')
    const on = args['on']
    if (event === undefined || typeof on !== 'boolean' || !eventAllowed(session.caller, event)) {
      return badInput()
    }
    return this.done(this.router.listen(session, event, on === true))
  }
}
