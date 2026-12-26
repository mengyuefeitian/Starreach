// 桥转来的、需要原生能力的方法。接入时：
//   BridgeWork.handle = (session, method, args, data) => handlers.handle(session, method, args, data)
// 调用方已通过 allowed 检查：除 storage.* 外都只有扩展自己的页面能调用。没有提供实现的方法答复失败，不抛错。
//
// 参数：编号和名字在 args，其余内容在 data，因为 args 最多 8 KB。data 和应答都是 JSON 文本，空文本表示 undefined。
//   storage.*                  见 StorageArea.ets
//   tabs.query                 data 为查询条件                       应答 TabInfo[]
//   tabs.get                   {tabId}                              应答 TabInfo
//   tabs.create                data 为 {url, active}                 应答 TabInfo，url 是完整地址或为空
//   runtime.getContexts        data 为查询条件                       应答 ContextInfo[]
//   offscreen.createDocument   data 为 {url, reasons, justification}
//   offscreen.closeDocument
//   offscreen.hasDocument                                           应答 true 或 false
//   alarms.create              {name}  data 为 {when, delayInMinutes, periodInMinutes}
//   alarms.get                 {name}                               应答 AlarmInfo 或空
//   alarms.getAll                                                   应答 AlarmInfo[]
//   alarms.clear               {name}                               应答是否有这个定时器
//   alarms.clearAll                                                 应答是否有定时器
//   fetch                      {id}  data 为 {url, method, headers, body?, redirect}   应答 ProxyResponse
//   fetch.cancel               {id}
//   page.ready                 后台和 offscreen 的脚本都执行过了，用 others 接入
// i18n.detectLanguage 由垫片自己回答“无法识别”，不会到这里。
//
// 代发请求（原生侧见 ProxyFetch.ets，网页侧见 rawfile/extension/network.js，shim.js 只转交推送）：
//   1. 网页侧编一个本页内不重复的 id，调用 fetch。headers 是 [名字, 值] 的数组，body 是 base64，没有时不写。
//   2. 收到响应头后应答 ProxyResponse；连不上、地址不允许等情况应答失败，网页得到 TypeError。
//   3. 内容用 Router.push(token, 'fetch.data', id, base64) 分块送达，最后一次是 push(token, 'fetch.end', id, 错误)，
//      正常结束时错误为空。push 返回 false 表示会话已结束，应停止读取。分块甚至 fetch.end 都可能早于第 2 步的应答到达，网页侧要先存着。
//   4. 中止时调用 fetch.cancel，之后不再有推送。
//   redirect 为 manual 且遇到重定向时，应答的 status 为 0，没有响应头和内容，也没有推送。
//
// 原生侧触发的事件用 Router.emit(id, 事件名, JSON 数组, false)：
//   runtime.onInstalled  [{reason, previousVersion?}]    runtime.onStartup  []
//   tabs.onActivated     [{tabId, windowId}]             tabs.onRemoved     [tabId, {windowId, isWindowClosing}]
//   tabs.onUpdated       [tabId, {status?, url?, title?}, TabInfo]
//   alarms.onAlarm       [AlarmInfo]
import type { Args, Outcome, Session } from './Bridge'
import type { TabInfo } from './Messaging'

export type Handler = (session: Session, method: string, args: Args, data: string) => Promise<Outcome>

// 出错时抛出 Error，内容不要含本机路径：答复扩展的是固定文字
export interface TabsWork {
  // 扩展能看到的标签页。无痕标签页只给打开了无痕开关的扩展；没有权限的字段不要填
  list: (id: string) => TabInfo[]
  // 地址已检查：只有 http、https、本扩展的页面，或为空（新标签页）
  create: (id: string, url: string, active: boolean) => Promise<TabInfo | undefined>
  // MatchPattern.matchesPattern
  matches: (pattern: string, url: string) => boolean
}

export interface ContextInfo {
  contextId: string
  // BACKGROUND、OFFSCREEN_DOCUMENT、TAB 等
  contextType: string
  // 后台没有这两项，与 Chrome 的 service worker 相同
  documentUrl?: string
  documentOrigin?: string
  documentId?: string
  // 不在标签页里时为 -1
  tabId: number
  frameId: number
  windowId: number
  incognito: boolean
}

export interface OffscreenWork {
  // url 是本扩展的完整地址。页面加载完成（监听已注册）后结束
  create: (id: string, url: string) => Promise<void>
  // 返回之前是否有
  close: (id: string) => Promise<boolean>
  has: (id: string) => boolean
}

export interface AlarmInfo {
  name: string
  // 毫秒时间戳
  scheduledTime: number
  periodInMinutes?: number
}

export interface AlarmsWork {
  // 同名的替换掉。应用挂起期间到期的，回来后补发一次
  set: (id: string, alarm: AlarmInfo) => void
  list: (id: string) => AlarmInfo[]
  // 返回之前是否有
  clear: (id: string, name: string) => boolean
}

export interface ProxyRequest {
  // 由网页编号，不同会话可能相同，要连同会话令牌一起用
  id: string
  // 只检查了是 http 或 https。访问范围、内网地址和每一跳重定向由实现检查
  url: string
  method: string
  headers: string[][]
  // base64
  body?: string
  redirect: 'follow' | 'error' | 'manual'
}

export interface ProxyResponse {
  status: number
  statusText: string
  // 重定向之后的地址
  url: string
  headers: string[][]
}

export interface NetworkWork {
  // 收到响应头时结束，之后的内容用推送
  fetch: (session: Session, request: ProxyRequest) => Promise<ProxyResponse>
  cancel: (token: string, id: string) => void
  // 会话结束：取消它的全部请求
  closed: (token: string) => void
}

export interface NativeWork {
  // ExtensionStorage.handle
  storage: Handler
  tabs?: TabsWork
  // 正在运行的扩展页面
  contexts?: (id: string) => ContextInfo[]
  offscreen?: OffscreenWork
  alarms?: AlarmsWork
  network?: NetworkWork
  // 其余方法
  others?: Map<string, Handler>
  now: () => number
}

const EXTENSION_SCHEME = 'starreach-extension://'
// Chrome 的下限，30 秒
const MIN_ALARM_MINUTES = 0.5
const MINUTE = 60000
const WINDOW_CURRENT = -2

function failure(error: string): Outcome {
  const outcome: Outcome = { ok: false, code: 'failed', error: error, data: '' }
  return outcome
}

function success(data: string): Outcome {
  const outcome: Outcome = { ok: true, code: '', error: '', data: data }
  return outcome
}

function invalid(): Outcome {
  const outcome: Outcome = { ok: false, code: 'input', error: 'Invalid arguments.', data: '' }
  return outcome
}

function parseObject(text: string): Args | undefined {
  try {
    const value = JSON.parse(text) as Object | null
    return typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Args : undefined
  } catch (error) {
    return undefined
  }
}

// 条件没有写时都算符合；可以是一个值或一组值
function includes(wanted: Object | null | undefined, value: Object | undefined): boolean {
  if (wanted === undefined || wanted === null) {
    return true
  }
  return Array.isArray(wanted) ? (wanted as Object[]).some((item: Object): boolean => item === value) : wanted === value
}

function isTab(tab: TabInfo, query: Args, matches: (pattern: string, url: string) => boolean): boolean {
  const url: Object | null | undefined = query['url']
  const patterns: Object[] = url === undefined || url === null ? [] : Array.isArray(url) ? url as Object[] : [url]
  // 只有一个窗口，没有固定、静音、休眠的标签页
  return includes(query['active'], tab.active) && includes(query['highlighted'], tab.active) &&
    includes(query['status'], tab.status) && includes(query['index'], tab.index) && includes(query['title'], tab.title) &&
    (query['windowId'] === WINDOW_CURRENT || includes(query['windowId'], tab.windowId)) &&
    query['currentWindow'] !== false && query['lastFocusedWindow'] !== false &&
    query['pinned'] !== true && query['muted'] !== true && query['audible'] !== true && query['discarded'] !== true &&
    (patterns.length === 0 || patterns.some((pattern: Object): boolean => typeof pattern === 'string' &&
      tab.url !== undefined && matches(pattern as string, tab.url)))
}

function positive(value: Object | null | undefined): number | undefined {
  return typeof value === 'number' && Number.isFinite(value as number) ? Math.max(value as number, 0) : undefined
}

// 格式不对，或者是浏览器禁止脚本使用的方法时返回 undefined
function proxyRequest(id: string, data: string): ProxyRequest | undefined {
  const given = parseObject(data)
  const url = given?.['url']
  const method = given?.['method']
  const headers = given?.['headers']
  const body = given?.['body']
  const redirect = given?.['redirect']
  if (typeof url !== 'string' || !/^https?:\/\//i.test(url as string) ||
    typeof method !== 'string' || !/^(?!(?:connect|trace|track)$)[a-z]{1,20}$/i.test(method as string) || !Array.isArray(headers) ||
    !(headers as Object[]).every((pair: Object): boolean => Array.isArray(pair) && (pair as Object[]).length === 2 &&
      (pair as Object[]).every((text: Object): boolean => typeof text === 'string')) ||
    (body !== undefined && typeof body !== 'string') ||
    (redirect !== 'follow' && redirect !== 'error' && redirect !== 'manual')) {
    return undefined
  }
  const request: ProxyRequest = {
    id: id, url: url as string, method: method as string, headers: headers as string[][],
    body: body as string | undefined, redirect: redirect as 'follow' | 'error' | 'manual'
  }
  return request
}

export class NativeHandlers {
  private readonly work: NativeWork

  constructor(work: NativeWork) {
    this.work = work
  }

  async handle(session: Session, method: string, args: Args, data: string): Promise<Outcome> {
    const other = this.work.others?.get(method)
    if (other !== undefined) {
      return other(session, method, args, data)
    }
    const id = session.extensionId
    if (method.startsWith('storage.')) {
      return this.work.storage(session, method, args, data)
    }
    if (method.startsWith('tabs.') && this.work.tabs !== undefined) {
      return this.tabs(this.work.tabs, id, method, args, data)
    }
    if (method === 'runtime.getContexts' && this.work.contexts !== undefined) {
      return this.contexts(this.work.contexts(id), data)
    }
    if (method.startsWith('offscreen.') && this.work.offscreen !== undefined) {
      return this.offscreen(this.work.offscreen, id, method, data)
    }
    if (method.startsWith('alarms.') && this.work.alarms !== undefined) {
      return this.alarms(this.work.alarms, id, method, args, data)
    }
    if ((method === 'fetch' || method === 'fetch.cancel') && this.work.network !== undefined) {
      return this.network(this.work.network, session, method, args, data)
    }
    return failure('chrome.' + method + ' is not supported.')
  }

  private async network(work: NetworkWork, session: Session, method: string, args: Args, data: string): Promise<Outcome> {
    const id = args['id']
    if (typeof id !== 'string' || id === '') {
      return invalid()
    }
    if (method === 'fetch.cancel') {
      work.cancel(session.token, id as string)
      return success('')
    }
    const request = proxyRequest(id as string, data)
    return request === undefined ? invalid() : success(JSON.stringify(await work.fetch(session, request)))
  }

  private async tabs(work: TabsWork, id: string, method: string, args: Args, data: string): Promise<Outcome> {
    if (method === 'tabs.get') {
      const found = work.list(id).find((tab: TabInfo): boolean => tab.id === args['tabId'])
      return found === undefined ? failure('No tab with id: ' + args['tabId'] + '.') : success(JSON.stringify(found))
    }
    const given = parseObject(data)
    if (given === undefined) {
      return invalid()
    }
    if (method === 'tabs.query') {
      return success(JSON.stringify(work.list(id).filter((tab: TabInfo): boolean => isTab(tab, given, work.matches))))
    }
    const url = given['url']
    if (method !== 'tabs.create' || typeof url !== 'string' || typeof given['active'] !== 'boolean') {
      return invalid()
    }
    const address = url as string
    if (address !== '' && !/^https?:\/\//i.test(address) && !address.startsWith(EXTENSION_SCHEME + id + '/')) {
      return failure('This address cannot be opened.')
    }
    const made = await work.create(id, address, given['active'] === true)
    return made === undefined ? failure('The tab could not be opened.') : success(JSON.stringify(made))
  }

  private contexts(all: ContextInfo[], data: string): Outcome {
    const filter = parseObject(data)
    if (filter === undefined) {
      return invalid()
    }
    return success(JSON.stringify(all.filter((item: ContextInfo): boolean =>
      includes(filter['contextTypes'], item.contextType) && includes(filter['contextIds'], item.contextId) &&
        includes(filter['documentUrls'], item.documentUrl) && includes(filter['documentIds'], item.documentId) &&
        includes(filter['tabIds'], item.tabId) && includes(filter['incognito'], item.incognito))))
  }

  private async offscreen(work: OffscreenWork, id: string, method: string, data: string): Promise<Outcome> {
    if (method === 'offscreen.hasDocument') {
      return success(String(work.has(id)))
    }
    if (method === 'offscreen.closeDocument') {
      return await work.close(id) ? success('') : failure('No current offscreen document.')
    }
    const url = parseObject(data)?.['url']
    if (method !== 'offscreen.createDocument' || typeof url !== 'string') {
      return invalid()
    }
    const base = EXTENSION_SCHEME + id + '/'
    const address = (url as string).startsWith(base) ? url as string : base + (url as string).replace(/^\//, '')
    if (/^[a-z][a-z0-9+.-]*:/i.test(url as string) && address !== url) {
      return failure('Invalid offscreen document address.')
    }
    if (work.has(id)) {
      return failure('Only a single offscreen document may be created.')
    }
    await work.create(id, address)
    return success('')
  }

  private alarms(work: AlarmsWork, id: string, method: string, args: Args, data: string): Outcome {
    const alarms = work.list(id)
    if (method === 'alarms.getAll') {
      return success(JSON.stringify(alarms))
    }
    if (method === 'alarms.clearAll') {
      alarms.forEach((alarm: AlarmInfo): void => { work.clear(id, alarm.name) })
      return success(String(alarms.length > 0))
    }
    const name = args['name']
    if (typeof name !== 'string') {
      return invalid()
    }
    if (method === 'alarms.get') {
      const found = alarms.find((alarm: AlarmInfo): boolean => alarm.name === name)
      return success(found === undefined ? '' : JSON.stringify(found))
    }
    if (method === 'alarms.clear') {
      return success(String(work.clear(id, name as string)))
    }
    return method === 'alarms.create' ? this.createAlarm(work, id, name as string, parseObject(data)) : invalid()
  }

  private createAlarm(work: AlarmsWork, id: string, name: string, info: Args | undefined): Outcome {
    const when = positive(info?.['when'])
    const delay = positive(info?.['delayInMinutes'])
    const period = positive(info?.['periodInMinutes'])
    if ((when === undefined && delay === undefined && period === undefined) ||
      (when !== undefined && delay !== undefined)) {
      return invalid()
    }
    const wait = Math.max(delay ?? period ?? 0, MIN_ALARM_MINUTES) * MINUTE
    const alarm: AlarmInfo = {
      name: name, scheduledTime: when ?? this.work.now() + wait,
      periodInMinutes: period === undefined ? undefined : Math.max(period, MIN_ALARM_MINUTES)
    }
    work.set(id, alarm)
    return success('')
  }
}
