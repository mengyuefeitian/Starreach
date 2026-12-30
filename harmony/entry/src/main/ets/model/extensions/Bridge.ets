// 扩展接口桥：网页、扩展页面和原生之间的协议、调用方分级和会话。
//
// 网页有敌意：它能直接调用桥，也可能拿到本页的密钥和令牌。所以扩展 ID、标签页和来源只取自原生侧保存的会话，
// 不取自消息；页面脚本能用的方法只有 PAGE_METHODS。
// 密钥一定拿得到：网页先改写内置函数再调用 document.open()，系统会重新注入，密钥就经过它改过的函数。
// 所以握手时由原生侧核对框架地址，扩展没有声明在那里运行脚本的一律拒绝，见 Sessions.reaches。
//
// 平台侧（每个网页组件注册一个名为 EXTENSION_BRIDGE 的对象，与密码桥分开）只做转发，每个方法的第一行都必须同步调用
// controller.getLastJavascriptProxyCallingFrameUrl()，不能放在 await 或回调之后，取不到就传空：
//   open(key)                          → Bridge.open
//   moduleUrl(token, path)             → Bridge.moduleUrl
//   call(token, method, args, data)    → Bridge.call
//   take(token)                        → Bridge.take
//   renewBell(token)                   → Bridge.renewBell
// 五个方法都是同步的，参数和返回值都是文本，不抛异常。不能收网页的函数，也不能返回 Promise（await 会把函数交过来）：
// ArkWeb 会一直留着它，网页离开后整个旧文档都不能释放，注销或结清调用也没有用。见设计文档 4.3.1。
//
// 平台侧还要通知 Sessions：
//   addWeb(webId, tabId, incognito)    组件建立时；不是标签页的（后台、offscreen）tabId 为 -1
//   grant(webId, id)                   返回密钥，写进该扩展在本组件的注入脚本，跳转后仍有效
//   starting(webId, url)               主页面开始跳转（onLoadIntercept，重定向时再调用一次）
//   abandoned(webId, url)              主页面的跳转没有换成新文档时：失败、停止、变成下载
//   navigated(webId, url, declared)    主页面换了文档时（onNavigationEntryCommitted）；pushState 和 # 变化不能调用。
//                                      declared：应用自己用 ExpectedPage 声明并打开的扩展页面。
//                                      模拟器上约十分之一的跳转里，新文档的 open 比这个通知早到，靠 starting 认出它们
//   closeWeb(webId)                    组件销毁或渲染进程退出时。退出后重建要重新 addWeb、grant
//   closeExtension(id)                 扩展停用、删除或更新时
//   closeIncognito(id)                 关闭扩展的无痕开关时，只结束无痕网页里的会话
// Sessions 说会话结束时，要调用 Bridge.ended 和 Router.leave。
// 资源服务收到 _starreach/wait/<号码> 的请求时调用 connectBell，返回 false 就拒绝，拒绝前调用 refusedBell；
// 请求被浏览器取消或拒绝之后调用 stoppedBell。
//
// 传输格式。应答是一段文本：第一行为 JSON，换行之后全部是数据，数据不再转义：
//   （垫片见 rawfile/extension/shim.js，startData 的内容见 ShimData.ets，其余方法的参数见 NativeHandlers.ets）
//   open       {"ok":true,"token","bell","caller","extensionId","documentId"}\n<startData 的内容>
//              失败为空字符串
//   call       马上返回这次调用的编号（正整数的文本），会话无效时为空字符串。结果之后用 take 取
//   take       {"more","reset","items":[编号,长度,长度, …]}\n<依次是每一项的两段文本>，会话无效时为空字符串
//              编号不为 0 的是调用的结果，两段是 {"ok":true|false,"code":"","error":""} 和数据；为 0 的是推送，两段是 head 和 data
//              more：还有没取完的，门铃会再响。reset：这个会话自己的内容太多又太久没取，已全部丢掉，之前的调用不会有结果，
//              连接已断开，事件要重新订阅；会话、令牌和框架编号不变。别的网页发来的内容再多也不会这样，见下面的额度
//   renewBell  新的门铃号码，会话无效时为空字符串
//
// 门铃：open 之后，网页请求一次 starreach-extension://<扩展 ID>/_starreach/wait/<bell>，响应一直不结束，收到任何字节就 take 一次。
// 接上时一定会响一次。号码只能用一次；断开或被拒绝时用 renewBell 换一个再请求。会话结束时响应由原生侧结束。
// args 是 JSON 对象文本，最多 8 KB；data 最多 4 MB（UTF-8），没有时传空字符串，两者都必须是字符串。
// 消息内容放在 data，是发送方 JSON.stringify 的结果；原生侧不解析，接收方解析失败时按没有监听者处理。二进制用 base64。
// ok 为 true 且 code 为 none：有监听者但都不回复。code 的含义见 OutcomeCode。
//
// 推送的 head 是 JSON 文本：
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
//   session.close        {later?, replacement?}                   框架卸载（pagehide）时调用，只结束自己的会话。
//                                                                 later 为 true 时 1 秒后才结束，这期间仍可保存数据。
//                                                                 replacement 是取代它的会话的 documentId，见 Sessions.replace
//
// 额度（Quota.ets、Mailbox.ets）：恶意网页可以发很多、很大的内容，或者一直不来取，都不能影响后台和其他标签页。
// - 每个网页组件里的每个扩展，进行中的调用和排队的内容合计有上限，整个应用也有上限。
// - 每个发送方在一个队列里另有上限。放不下时：消息和调用得到 busy，连接断开（双方都收到 disconnect），事件不送达。
// - 网页发来的内容算在它自己头上；发给网页的算在收的网页头上，它不来取时扩展自己不受影响。
//
// 限制：
// - 拿到密钥的框架可以反复握手，挤掉同一标签页里本扩展的其他子框架会话；影响不到主页面和其他标签页。
// - 只有 http、https 网页和应用打开的扩展页面能握手，srcdoc、about:blank、file 等框架不能。
// - 沙盒 iframe 的来源是 null，但平台返回的仍是它原来的地址，这里分辨不出。网页里的沙盒框架本来就只算页面；
//   扩展页面里嵌自己的沙盒页面要靠资源服务拒绝（见 Resources.ets 的 isOwnPage）。
// - 子框架跳到同源的新文档时，旧会话到 session.close、主页面跳转或数量上限时才清理。
import type { Bell, Mailbox } from './Mailbox'
import type { Reach } from './MatchPattern'
import type { Router } from './Messaging'
import type { Charge, Quota } from './Quota'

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
  // data 是哪个会话给出的，没有时是原生侧
  payer?: Session
}

export type Args = Record<string, Object | null>

// 网页传来的值，实际类型不可信
export type Raw = Object | null | undefined

// 同一段内容发给一个或几个会话。from 没有时由应用发出
export interface Parcel {
  from?: Session
  // 已经记过的账：按 ownerOf
  charges: Map<string, Charge>
}

// 会话已结束，或内容太多时返回 false。没有 parcel 的内容不受额度限制
export type Deliver = (head: string, data: string, parcel?: Parcel) => boolean

export interface Session {
  token: string
  webId: string
  // 不是标签页时为 -1
  tabId: number
  incognito: boolean
  extensionId: string
  caller: Caller
  origin: string
  // 握手时的框架地址
  openedUrl: string
  // 最近一次调用时平台给出的框架地址，pushState 会改变它
  url: string
  // 0 为主页面；其余由原生侧编号，不重复使用
  frameId: number
  // 会告诉其他框架，与令牌无关
  documentId: string
}

export interface TabTarget {
  tabId: number
  frameId?: number
  documentId?: string
}

export interface BridgeWork {
  // new Mailbox(...)
  mailbox: (overflowed: () => void) => Mailbox
  // 整个应用一个
  quota: Quota
  // 会话太久没有取内容，已从头开始：取消它发起的请求
  reset: (token: string) => void
  // 握手时一并交给垫片的数据（manifest、语言文件等），供同步接口使用
  startData: (id: string) => string
  // 一次性模块地址：ModuleUrls.issue(extensionId, path, session.url)
  moduleUrl: (session: Session, path: string) => string
  // 方法已通过 allowed，参数内容还没有检查。storage 的 session 区域只给 caller 为 extension 的会话
  handle: (session: Session, method: string, args: Args, data: string) => Promise<Outcome>
}

interface Grant {
  key: string
  extensionId: string
  // 本次主页面跳转后，主页面是否已经握手
  mainOpened: boolean
  // 握手成功过的来源，见 Sessions.reaches
  places: Place[]
}

interface Place {
  origin: string
  // 脚本在所有框架里运行，否则只在主页面里
  isEverywhere: boolean
}

interface Pending {
  url: string
  // 开始跳转时已有的会话，它们属于旧文档
  old: string[]
}

interface WebView {
  webId: string
  tabId: number
  incognito: boolean
  mainUrl: string
  // 应用在主页面打开的是哪个扩展的页面，否则为空
  owner: string
  grants: Grant[]
  // 还没有显示的跳转，先开始的在前
  pending: Pending[]
}

interface OpenedHead {
  ok: boolean
  token: string
  bell: string
  caller: Caller
  extensionId: string
  documentId: string
}

interface OutcomeHead {
  ok: boolean
  code: OutcomeCode
  error: string
}

// 网页里看到的名字，垫片里写的是同一个
export const EXTENSION_BRIDGE = 'starreachExtension'
// 注册给网页的方法
export const BRIDGE_METHODS = ['open', 'moduleUrl', 'call', 'take', 'renewBell']

const MAX_DATA = 4 * 1024 * 1024
const MAX_ARGS = 8 * 1024
const MAX_PATH = 1024
const MAX_NAME = 1024
// 每个网页组件里每个扩展的会话数
const MAX_SESSIONS = 100
// 还没有显示的跳转最多记几次，正常只有一两次
const MAX_PENDING = 8
const MAX_PLACES = 32
// 离开的网页最后几次保存要在这之前到达
const LEAVE_TIME = 1000

// 与 Resources.ets 的规则相同，由测试保证一致
const EXTENSION_PAGE = /^starreach-extension:\/\/([a-p]{32})\/[^?#]/
const SITE = /^(https?):\/\/(?:[^\/?#@\\]*@)?(\[[0-9a-f:.]+\]|[^\/?#:@\\\s]+)(?::(\d+))?(?:[\/?#]|$)/i

const SMALL_RESULT = 1024
// 每次调用、每项内容另外占的
const EXTRA_COST = 256
// 马上完成的控制调用，不受额度限制：额度用完时正要靠它们结束会话
const FREE_METHODS: Set<string> = new Set(['session.close', 'message.ack', 'port.close', 'events.listen'])

const PAGE_METHODS: Set<string> = new Set([
  'runtime.sendMessage', 'runtime.connect', 'message.ack', 'message.reply', 'port.post', 'port.close',
  'events.listen', 'session.close', 'i18n.detectLanguage',
  'storage.get', 'storage.set', 'storage.remove', 'storage.clear', 'storage.getBytesInUse'
])
const EXTENSION_METHODS: Set<string> = new Set([
  'tabs.query', 'tabs.get', 'tabs.create', 'tabs.sendMessage', 'tabs.connect', 'fetch', 'fetch.cancel',
  'runtime.getContexts', 'offscreen.createDocument', 'offscreen.closeDocument', 'offscreen.hasDocument',
  'alarms.create', 'alarms.get', 'alarms.getAll', 'alarms.clear', 'alarms.clearAll', 'page.ready',
  // 只有自带的翻译扩展用它报告翻译状态，见 ExtensionRuntimePlatform.ets
  'action.setTitle'
])
const PAGE_EVENTS: Set<string> = new Set(['runtime.onMessage', 'runtime.onConnect', 'storage.onChanged'])
const EXTENSION_EVENTS: Set<string> = new Set([
  'runtime.onInstalled', 'runtime.onStartup', 'tabs.onActivated', 'tabs.onUpdated', 'tabs.onRemoved', 'alarms.onAlarm',
  'action.onClicked'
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

function busy(): Outcome {
  return failure('busy', 'Too much extension data is waiting.')
}

function ownerOf(session: Session): string {
  return session.webId + ' ' + session.extensionId
}

function lengthOf(value: Raw): number {
  return typeof value === 'string' ? (value as string).length : 0
}

// 网页组件、密钥和会话。整个应用一个实例。
export class Sessions {
  // 返回 16 到 63 个字母和数字，必须无法预测
  private readonly random: () => string
  // 会话因任何原因结束时调用一次：清理订阅和挂起的回复，取消它发起的请求
  private readonly closed: (session: Session) => void
  // 这个扩展会得到 chrome 的脚本在这个地址里能不能运行，见 contentReach。读不到扩展内容时返回空
  private readonly reach: (id: string, url: string) => Reach
  private webs: WebView[] = []
  private sessions: Session[] = []
  private lastFrame: number = 0

  constructor(random: () => string, closed: (session: Session) => void, reach: (id: string, url: string) => Reach) {
    this.random = random
    this.closed = closed
    this.reach = reach
  }

  addWeb(webId: string, tabId: number, incognito: boolean): void {
    this.closeWeb(webId)
    const web: WebView = {
      webId: webId, tabId: tabId, incognito: incognito, mainUrl: '', owner: '', grants: [], pending: []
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
    const grant: Grant = { key: this.random(), extensionId: id, mainOpened: before?.mainOpened ?? false, places: [] }
    web.grants = web.grants.filter((item: Grant): boolean => item.extensionId !== id).concat([grant])
    return grant.key
  }

  starting(webId: string, url: string): void {
    const web = this.web(webId)
    if (web !== undefined) {
      const next: Pending = {
        url: url, old: this.sessions.filter((session: Session): boolean => session.webId === webId)
          .map((session: Session): string => session.token)
      }
      web.pending = web.pending.concat([next]).slice(-MAX_PENDING)
    }
  }

  // 跳转没有换成新文档：失败、停止或变成下载。地址为空时全部去掉。
  // 同一个地址有几次时去掉最早的：后面的开始时，前面的被取代，也会报告失败
  abandoned(webId: string, url: string): void {
    const web = this.web(webId)
    if (web !== undefined) {
      const first = web.pending.findIndex((item: Pending): boolean => withoutHash(item.url) === withoutHash(url))
      web.pending = url === '' ? [] : web.pending.filter((item: Pending, index: number): boolean => index !== first)
    }
  }

  navigated(webId: string, url: string, declared: boolean): void {
    const web = this.web(webId)
    if (web === undefined) {
      return
    }
    const at = this.lastPending(web, url)
    // 重定向可能没有报告，地址对不上时按最早的一次算，全部跳转都留着
    const current: Pending | undefined = web.pending[Math.max(at, 0)]
    const later = web.pending.slice(at + 1)
    const fresh = declared || current === undefined ? [] : this.openedSince(web, current, url)
    const next = this.sessions.filter((session: Session): boolean =>
      later.some((item: Pending): boolean => this.openedSince(web, item, item.url).indexOf(session) >= 0))
    const kept = fresh.concat(declared ? [] : next)
    this.end((session: Session): boolean => session.webId === webId && kept.indexOf(session) < 0)
    web.mainUrl = url
    web.pending = declared ? [] : later
    web.owner = declared ? extensionOf(url) : ''
    web.grants.forEach((grant: Grant): void => {
      const same = fresh.filter((session: Session): boolean => session.extensionId === grant.extensionId)
      grant.mainOpened = same.length > 0
      // 旧网页里的子框架也可能在这期间打开同一个地址，最后握手的才是新的主页面
      same.forEach((session: Session, index: number): void => {
        session.frameId = index === same.length - 1 ? 0 : session.frameId === 0 ? this.nextFrame() : session.frameId
      })
    })
  }

  private lastPending(web: WebView, url: string): number {
    return web.pending.map((item: Pending): string => withoutHash(item.url)).lastIndexOf(withoutHash(url))
  }

  // 这次跳转开始之后，在这个地址握手的网页会话，先握手的在前
  private openedSince(web: WebView, pending: Pending, url: string): Session[] {
    return this.sessions.filter((session: Session): boolean =>
      session.webId === web.webId && pending.old.indexOf(session.token) < 0 && session.caller === 'page' &&
        withoutHash(session.openedUrl) === withoutHash(url))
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
    if (caller === 'page' && (extensionOf(frameUrl) !== '' || !this.reaches(web, grant, frameUrl, origin))) {
      return undefined
    }
    this.makeRoom(webId, grant.extensionId)
    const session: Session = {
      token: this.random(), webId: webId, tabId: web.tabId, incognito: web.incognito,
      extensionId: grant.extensionId, caller: caller,
      origin: origin, openedUrl: frameUrl, url: frameUrl, frameId: this.frameNumber(web, grant, frameUrl), documentId: this.random()
    }
    this.sessions = this.sessions.concat([session])
    return session
  }

  // 地址要在扩展声明的范围里。只在主页面里运行的脚本，框架的来源还要与主页面相同：平台不说明是不是主页面，
  // 而同源的框架通常本来就能互相控制，分开没有意义。
  // 例外是沙盒框架：它与主页面同一个网站，却不能互相控制，平台也不说明框架是不是沙盒。所以主页面连接之后，
  // 同一网站的沙盒框架在扩展没有声明的路径上也能握手，得到的只是页面脚本的权限。
  // 网页可以用 pushState 改自己的地址，再返回它时要重新握手，所以握手成功过的来源记下来，之后不再看路径
  private reaches(web: WebView, grant: Grant, frameUrl: string, origin: string): boolean {
    const isMain = web.mainUrl === '' && web.pending.length === 0 || originOf(web.mainUrl) === origin ||
      web.pending.some((item: Pending): boolean => originOf(item.url) === origin)
    const reach = this.reach(grant.extensionId, frameUrl)
    if (reach === 'all' || (reach === 'main' && isMain)) {
      const isEverywhere = reach === 'all'
      if (!grant.places.some((place: Place): boolean => place.origin === origin && place.isEverywhere === isEverywhere)) {
        const place: Place = { origin: origin, isEverywhere: isEverywhere }
        grant.places = grant.places.concat([place]).slice(-MAX_PLACES)
      }
      return true
    }
    return grant.places.some((place: Place): boolean => place.origin === origin && (place.isEverywhere || isMain))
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

  ofWeb(webId: string): Session[] {
    return this.sessions.filter((session: Session): boolean => session.webId === webId)
  }

  close(token: string): void {
    this.end((session: Session): boolean => session.token === token)
  }

  // 网页调用 document.open() 后，扩展脚本在同一个框架里又运行一次。之前的会话结束，框架编号交给新的。
  // 新会话要与它同一个扩展、组件和来源，这样的框架本来就能互相控制。不符合时返回 false
  replace(session: Session, documentId: string): boolean {
    const next = this.sessions.slice(this.sessions.indexOf(session) + 1).find((item: Session): boolean =>
      item.documentId === documentId && item.webId === session.webId && item.extensionId === session.extensionId &&
        item.origin === session.origin && item.caller === session.caller)
    if (next === undefined) {
      return false
    }
    const frameId = session.frameId
    this.close(session.token)
    next.frameId = frameId
    return true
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
    const next: Pending | undefined = web.pending[this.lastPending(web, frameUrl)]
    if (next !== undefined && !this.sessions.some((item: Session): boolean => item.webId === web.webId &&
      item.frameId === 0 && item.extensionId === grant.extensionId && next.old.indexOf(item.token) < 0)) {
      return 0
    }
    return this.nextFrame()
  }

  private nextFrame(): number {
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
  // 按令牌保存，与会话同时结束
  private readonly mailboxes: Map<string, Mailbox> = new Map()
  // 已经安排稍后结束的会话
  private readonly leaving: Set<string> = new Set()
  private lastTicket: number = 0

  constructor(sessions: Sessions, router: Router, work: BridgeWork) {
    this.sessions = sessions
    this.router = router
    this.work = work
  }

  open(webId: string, frameUrl: string, key: Raw): string {
    const session = typeof key === 'string' ? this.sessions.open(key as string, webId, frameUrl) : undefined
    if (session === undefined) {
      return ''
    }
    try {
      const mailbox = this.work.mailbox((): void => this.startOver(session))
      this.mailboxes.set(session.token, mailbox)
      const head: OpenedHead = {
        ok: true, token: session.token, bell: mailbox.number, caller: session.caller, extensionId: session.extensionId,
        documentId: session.documentId
      }
      const text = JSON.stringify(head) + '\n' + this.work.startData(session.extensionId)
      this.join(session)
      return text
    } catch (error) {
      this.sessions.close(session.token)
      return ''
    }
  }

  // 会话因任何原因结束时调用
  ended(token: string): void {
    this.mailboxes.get(token)?.close()
    this.mailboxes.delete(token)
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

  call(webId: string, frameUrl: string, token: Raw, method: Raw, args: Raw, data: Raw): string {
    const session = this.session(webId, frameUrl, token)
    if (session === undefined) {
      return ''
    }
    this.lastTicket++
    const ticket = this.lastTicket
    const isFree = typeof method === 'string' && FREE_METHODS.has(method as string)
    const charge = isFree ? undefined :
      this.work.quota.charge(ownerOf(session), lengthOf(args) + lengthOf(data) + EXTRA_COST)
    // 不需要等待的部分在返回之前就做完，离开网页时最后几次保存靠这一点
    const work = !isFree && charge === undefined ? this.refuse(session, method, args) :
      this.start(session, method, args, data, charge)
    this.finish(session, ticket, charge, work).catch((): void => {})
    return String(ticket)
  }

  // 额度用完了。消息和回复不能悄悄丢掉：连接断开，等回复的一方得到错误
  private refuse(session: Session, method: Raw, args: Raw): Promise<Outcome> {
    const values = parseArgs(args) ?? {}
    if (method === 'port.post') {
      this.router.refusePost(session, numberArg(values, 'port') ?? 0)
    } else if (method === 'message.reply') {
      this.router.refuseReply(session, numberArg(values, 'id') ?? 0)
    }
    return Promise.resolve(busy())
  }

  take(webId: string, frameUrl: string, token: Raw): string {
    const session = this.session(webId, frameUrl, token)
    return session === undefined ? '' : this.mailboxes.get(session.token)?.take() ?? ''
  }

  renewBell(webId: string, frameUrl: string, token: Raw): string {
    const session = this.session(webId, frameUrl, token)
    return session === undefined ? '' : this.mailboxes.get(session.token)?.renew() ?? ''
  }

  // 号码无法预测，只发给了这个会话。框架地址可能取不到，单凭这一点不拒绝
  connectBell(webId: string, extensionId: string, frameUrl: string, number: string, bell: Bell): boolean {
    const session = this.rung(webId, number)
    return session !== undefined && session.extensionId === extensionId &&
      (frameUrl === '' || originOf(frameUrl) === session.origin) &&
      this.mailboxes.get(session.token)?.connect(number, bell) === true
  }

  stoppedBell(webId: string, number: string): void {
    this.mailboxes.get(this.rung(webId, number)?.token ?? '')?.stopped(number)
  }

  // 号码有效，还没有人用
  isFreeBell(webId: string, number: string): boolean {
    return this.mailboxes.get(this.rung(webId, number)?.token ?? '')?.isFree ?? false
  }

  // 拒绝了一个门铃请求，见 Mailbox.refused
  refusedBell(webId: string, number: string): void {
    this.mailboxes.get(this.rung(webId, number)?.token ?? '')?.refused(number)
  }

  // 排队的内容太多时返回要等的 Promise，见 Mailbox.drained
  drained(token: string): Promise<void> | undefined {
    return this.mailboxes.get(token)?.drained()
  }

  private rung(webId: string, number: string): Session | undefined {
    return this.sessions.ofWeb(webId).find((session: Session): boolean =>
      this.mailboxes.get(session.token)?.number === number)
  }

  private join(session: Session): void {
    this.router.join(session, (head: string, data: string, parcel?: Parcel): boolean => parcel === undefined ?
      this.mailboxes.get(session.token)?.push(0, head, data) ?? false : this.load(session, 0, head, data, parcel))
  }

  // 记账并放进队列。放不下时返回 false
  private load(to: Session, ticket: number, head: string, data: string, parcel: Parcel): boolean {
    const mailbox = this.mailboxes.get(to.token)
    // 会话已结束，先于记账判断：记了账却没有地方放，就不会有人释放
    if (mailbox === undefined) {
      return false
    }
    const owner = ownerOf(parcel.from?.caller === 'page' ? parcel.from : to)
    const known = parcel.charges.get(owner)
    const charge = known ?? this.work.quota.charge(owner, head.length + data.length + EXTRA_COST)
    if (charge === undefined) {
      return false
    }
    if (known !== undefined) {
      charge.hold()
    }
    parcel.charges.set(owner, charge)
    const from = parcel.from === undefined ? 'app' : ownerOf(parcel.from)
    // 自己的调用结果，和后台给它的回复，都是它自己要的，算自己的内容
    const isOwn = ticket !== 0 && (parcel.from === to || parcel.from?.caller === 'extension')
    const isPushed = mailbox.push(ticket, head, data, {
      from: isOwn ? '' : from, release: (): void => charge.release()
    })
    if (!isPushed) {
      charge.release()
    }
    return isPushed
  }

  // 每次调用都要有结果：放不下时换成 busy。很短的仍照常给出，免得已经保存的内容被说成没有保存。
  // 短的也要记账：网页可以开很多会话，一直调用而从不来取。多得连它们也放不下时，这个会话重新开始
  private result(session: Session, ticket: number, outcome: Outcome): void {
    const head = this.headOf(outcome)
    const parcel: Parcel = { from: outcome.payer ?? session, charges: new Map() }
    if (this.load(session, ticket, head, outcome.data, parcel)) {
      return
    }
    const isShort = outcome.data.length <= SMALL_RESULT
    this.loadShort(session, ticket, isShort ? head : this.headOf(busy()), isShort ? outcome.data : '')
  }

  private loadShort(session: Session, ticket: number, head: string, data: string): void {
    const mailbox = this.mailboxes.get(session.token)
    if (mailbox === undefined) {
      return
    }
    const charge = this.work.quota.chargeShort(ownerOf(session), head.length + data.length + EXTRA_COST)
    if (charge === undefined) {
      mailbox.startOver()
      return
    }
    const release = (): void => charge.release()
    if (!mailbox.push(ticket, head, data, { from: '', release: release })) {
      release()
      // 队列里留给短内容的地方
      mailbox.push(ticket, head, data)
    }
  }

  private headOf(outcome: Outcome): string {
    const head: OutcomeHead = { ok: outcome.ok, code: outcome.code, error: outcome.error }
    return JSON.stringify(head)
  }

  // 网页长时间被系统冻结时，内容会一直增加。丢掉之后会话还能继续用，否则这个标签页要刷新才恢复
  private startOver(session: Session): void {
    this.router.leave(session.token)
    this.work.reset(session.token)
    this.join(session)
  }

  private async start(session: Session, method: Raw, args: Raw, data: Raw, charge: Charge | undefined): Promise<Outcome> {
    if (typeof method !== 'string' || !allowed(session.caller, method as string)) {
      return failure('method', 'This method is not available here.')
    }
    const values = parseArgs(args)
    if (values === undefined || typeof data !== 'string') {
      return badInput()
    }
    if (exceedsBytes(data as string, MAX_DATA)) {
      return failure('size', 'Message exceeded maximum allowed size of 4MB.')
    }
    return this.run(session, method as string, values, data as string, charge)
  }

  // 单独成函数：等待期间不占着调用的 data，它可能有 4 MB
  private async finish(session: Session, ticket: number, charge: Charge | undefined, work: Promise<Outcome>): Promise<void> {
    let outcome: Outcome
    try {
      outcome = await work
    } catch (error) {
      // 原因可能含本机路径，不告诉网页
      outcome = failure('failed', 'The operation failed.')
    }
    charge?.release()
    this.result(session, ticket, outcome)
  }

  private session(webId: string, frameUrl: string, token: Raw): Session | undefined {
    return typeof token === 'string' ? this.sessions.check(token as string, webId, frameUrl) : undefined
  }

  // 消息发出去之后就不再占着它的内容，但回复可能很久才来，所以先结清：否则不回复的网页能用光后台的额度
  private async run(session: Session, method: string, args: Args, data: string, charge: Charge | undefined): Promise<Outcome> {
    switch (method) {
      case 'runtime.sendMessage':
        return this.router.send(session, data, (): void => charge?.release())
      case 'runtime.connect':
        return this.connect(session, args, undefined)
      case 'tabs.sendMessage':
      case 'tabs.connect':
        const sent = this.toTab(session, method, args, data)
        charge?.release()
        return sent
      case 'message.ack':
      case 'message.reply':
        return this.answer(session, method, args, data)
      case 'port.post':
      case 'port.close':
        return this.port(session, method, args, data)
      case 'events.listen':
        return this.listen(session, args)
      case 'session.close':
        if (args['replacement'] !== undefined) {
          return this.done(this.sessions.replace(session, textArg(args, 'replacement') ?? ''))
        }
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
