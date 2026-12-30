// 扩展地址的解析和访问判断。地址、来源和 manifest 都不可信：看不懂的一律拒绝，不抛异常。
import type { InstalledExtension } from './Registry'

export type ModulePart = '' | 'open' | 'body'

export interface ExtensionUrl {
  id: string
  // 解码后的包内路径
  path: string
  // 一次性模块地址的随机数，普通地址为空
  token: string
  // 模块的哪一段，见 ModuleUrls
  part: ModulePart
  // 同一个 window 里第几次运行，见 Injection.ets 的 moduleAccessor。由网页一侧加上，不可信，只决定名字和地址
  run: number
}

// 主页面跳转、子框架跳转、脚本（含 import()）、其他普通请求
export type RequestKind = 'main' | 'sub' | 'script' | 'other'

export interface ResourceRequest {
  // 平台给出的发起请求的框架地址，可能为空，见 isOpeningPage
  frameUrl: string
  kind: RequestKind
  // 主页面跳转是否由应用自己发起，取自 ExpectedPage.take
  expected: boolean
  // 请求到达时 ExpectedPage.opening 的值。只有登记了所属扩展的网页组件才填，普通标签页为空
  opening: string
  // 请求头 Sec-Fetch-Site 的值，由系统填写，网页改不了。没有或重复时为空
  fetchSite: string
}

// 系统在 onInterceptRequest 里给出的请求，origin、site、destination 是请求头 Origin、Sec-Fetch-Site、Sec-Fetch-Dest
export interface EarlyRequest {
  method: string
  origin: string
  site: string
  destination: string
}

// 按扩展页面放行、按网页放行、拒绝
export type ResourceAccess = 'extension' | 'page' | ''

interface PageOrigin {
  scheme: string
  host: string
  port: string
}

interface ModuleGrant {
  id: string
  path: string
  token: string
  part: ModulePart
  pageUrl: string
}

export const EXTENSION_SCHEME = 'starreach-extension'
const MODULE_KEY = 'starreach-module'
const PART_KEY = 'starreach-part'
const RUN_KEY = 'starreach-run'
// 由 PreparedFiles.ets 加上
const FILE_KEY = 'starreach-file'
const MODULE_PARAMETERS = [MODULE_KEY, PART_KEY, RUN_KEY, FILE_KEY]
// 2 到 100，与 shim.js 的 MAX_RUNS 相同
const LATER_RUN = /^(?:[2-9]|[1-9][0-9]|100)$/
// 门铃，见 Bridge.ets
const WAIT_FOLDER = '_starreach/wait/'
const BELL_NUMBER = /^[A-Za-z0-9]{16,64}$/
// 与 InstallFlow.ets 的规则相同，由测试保证一致
const EXTENSION_ID = /^[a-p]{32}$/
const EXTENSION_URL = /^starreach-extension:\/\/([a-p]{32})\/([^?#]+)(?:\?([^#]*))?(?:#.*)?$/
const MODULE_TOKEN = /^[A-Za-z0-9-]{16,64}$/
// 安装时文件名不超过 255 字节
const MAX_PATH = 255
const MAX_UNUSED_MODULES = 256
// 可公开文件的 resources 和 matches 总数上限；三个验收扩展最多 48 个
const MAX_ACCESSIBLE = 1000
// 平台 WebResourceType 的值
const LAST_KNOWN_TYPE = 20
const MAIN_TYPES = [0, 19]
// 子框架、object/embed、子框架预加载
const SUB_TYPES = [1, 7, 20]
const SCRIPT_TYPE = 3
const SAME_ORIGIN = 'same-origin'
const CROSS_SITE = 'cross-site'
// 打开页面或框架，由资源服务应答
const DOCUMENT_REQUESTS = ['', 'document', 'iframe', 'frame', 'embed', 'object']

const PAGE_URL = /^(https?):\/\/(?:[^\/?#@\\]*@)?(\[[0-9a-f:.]+\]|[^\/?#:@\\\s]+)(?::(\d+))?(?:[\/?#]|$)/i
// 声明里的路径只能是 /*，与 Chrome 一致
const SITE_PATTERN = /^(\*|https?):\/\/(\*|(?:\*\.)?[^\/*:@\s]+|\[[0-9a-f:.]+\])(?::(\d+|\*))?\/\*$/i
const ALL_URLS = '<all_urls>'

const DEFAULT_CSP = "script-src 'self'; object-src 'self'"
// 扩展声明的策略再宽，也不能执行包外代码。响应头里用逗号隔开的多条策略同时生效
const MINIMUM_CSP = "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'"

const UNKNOWN_TYPE = 'application/octet-stream'
const CONTENT_TYPES: Map<string, string> = new Map([
  ['js', 'text/javascript'], ['mjs', 'text/javascript'], ['html', 'text/html'], ['htm', 'text/html'],
  ['css', 'text/css'], ['json', 'application/json'], ['map', 'application/json'], ['txt', 'text/plain'],
  ['xml', 'application/xml'], ['wasm', 'application/wasm'], ['pdf', 'application/pdf'],
  ['svg', 'image/svg+xml'], ['png', 'image/png'], ['jpg', 'image/jpeg'], ['jpeg', 'image/jpeg'],
  ['gif', 'image/gif'], ['webp', 'image/webp'], ['avif', 'image/avif'], ['ico', 'image/x-icon'],
  ['woff', 'font/woff'], ['woff2', 'font/woff2'], ['ttf', 'font/ttf'], ['otf', 'font/otf'],
  ['mp3', 'audio/mpeg'], ['ogg', 'audio/ogg'], ['wav', 'audio/wav'], ['mp4', 'video/mp4'], ['webm', 'video/webm']
])

function isPackagePath(path: string): boolean {
  return path.length <= MAX_PATH && !/[\\%?#\x00]/.test(path) &&
    path.split('/').every((part: string): boolean => part !== '' && part !== '.' && part !== '..')
}

function marksOf(query: string, key: string): string[] {
  return query.split('&').filter((part: string): boolean => part === key || part.startsWith(key + '='))
}

// 开门的一段要有随机数，正文不能有；写错或重复时返回 undefined
function modulePart(query: string, token: string): ModulePart | undefined {
  const marks = marksOf(query, PART_KEY)
  if (marks.length === 0) {
    return ''
  }
  const part = marks[0].substring(PART_KEY.length + 1)
  if (marks.length > 1) {
    return undefined
  }
  return part === 'open' && token !== '' ? 'open' : part === 'body' && token === '' ? 'body' : undefined
}

// 没写时是第一次。只能用在模块地址上，写错时返回 0
function moduleRun(query: string, isModule: boolean): number {
  const marks = marksOf(query, RUN_KEY)
  if (marks.length === 0) {
    return 1
  }
  const run = marks[0].substring(RUN_KEY.length + 1)
  return isModule && marks.length === 1 && LATER_RUN.test(run) ? Number(run) : 0
}

// 没有模块标记时为空；标记写错或重复时返回 undefined，不能当作普通地址
function moduleToken(query: string): string | undefined {
  const marks = marksOf(query, MODULE_KEY)
  if (marks.length === 0) {
    return ''
  }
  const token = marks[0].substring(MODULE_KEY.length + 1)
  return marks.length === 1 && MODULE_TOKEN.test(token) ? token : undefined
}

// 路径只解码一次，解码后仍带 % 的（重复编码）不收
export function parseExtensionUrl(url: string): ExtensionUrl | undefined {
  const found = EXTENSION_URL.exec(url)
  if (found === null) {
    return undefined
  }
  let path = ''
  try {
    path = decodeURIComponent(found[2])
  } catch (error) {
    return undefined
  }
  const token = moduleToken(found[3] ?? '')
  const part = token === undefined ? undefined : modulePart(found[3] ?? '', token)
  if (!isPackagePath(path) || token === undefined || part === undefined) {
    return undefined
  }
  const isModule = token !== '' || part !== ''
  const run = moduleRun(found[3] ?? '', isModule)
  // 地址多一个参数，浏览器就多留一份编译结果，所以只收这里写的
  if (run === 0 || (isModule && !(found[3] ?? '').split('&').every((item: string): boolean =>
    MODULE_PARAMETERS.indexOf(item.split('=')[0]) >= 0))) {
    return undefined
  }
  const parsed: ExtensionUrl = { id: found[1], path: path, token: token, part: part, run: run }
  return parsed
}

// 名字含不成对的代理字符时无法编码，返回空
export function extensionUrl(id: string, path: string): string {
  try {
    return EXTENSION_SCHEME + '://' + id + '/' +
      path.split('/').map((part: string): string => encodeURIComponent(part)).join('/')
  } catch (error) {
    return ''
  }
}

// 不是门铃的地址返回 undefined，号码写法不对的返回空
export function bellNumber(url: ExtensionUrl): string | undefined {
  if (!url.path.startsWith(WAIT_FOLDER)) {
    return undefined
  }
  const number = url.path.substring(WAIT_FOLDER.length)
  return BELL_NUMBER.test(number) ? number : ''
}

// 只看资源类型：isMainFrame() 为 true 不能证明请求是主页面跳转。认不出的类型按限制最严的子框架处理
export function requestKind(resourceType: number): RequestKind {
  if (MAIN_TYPES.indexOf(resourceType) >= 0) {
    return 'main'
  }
  if (SUB_TYPES.indexOf(resourceType) >= 0 || !(resourceType >= 0 && resourceType <= LAST_KNOWN_TYPE)) {
    return 'sub'
  }
  return resourceType === SCRIPT_TYPE ? 'script' : 'other'
}

// list 只含可以运行的扩展（Registry.canRun）。无痕网页还要打开该扩展的无痕开关
export function isServed(list: InstalledExtension[], id: string, incognito: boolean): boolean {
  return list.some((item: InstalledExtension): boolean =>
    item.id === id && item.enabled && (!incognito || item.incognito))
}

function asObject(value: Object | null | undefined): Record<string, Object> | undefined {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return undefined
  }
  return value as Record<string, Object>
}

function parseObject(text: string): Record<string, Object> | undefined {
  try {
    return asObject(JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.substring(1) : text) as Object | null)
  } catch (error) {
    return undefined
  }
}

function stringsIn(value: Object | undefined): string[] {
  return Array.isArray(value) ?
    (value as Object[]).filter((item: Object): boolean => typeof item === 'string') as string[] : []
}

function defaultPort(scheme: string): string {
  return scheme === 'https' ? '443' : '80'
}

function pageOrigin(url: string): PageOrigin | undefined {
  const found = PAGE_URL.exec(url)
  if (found === null) {
    return undefined
  }
  const scheme = found[1].toLowerCase()
  const origin: PageOrigin = { scheme: scheme, host: found[2].toLowerCase(), port: found[3] ?? defaultPort(scheme) }
  return origin
}

// IP 地址没有子域名：*.0.0.1 不能匹配 127.0.0.1
function isAddress(host: string): boolean {
  return host.startsWith('[') || /(^|\.)(\d+|0x[0-9a-f]*)\.?$/.test(host)
}

function matchesSite(pattern: string, page: PageOrigin): boolean {
  if (pattern === ALL_URLS) {
    return true
  }
  const found = SITE_PATTERN.exec(pattern)
  if (found === null) {
    return false
  }
  const scheme = found[1].toLowerCase()
  const host = found[2].toLowerCase()
  const port = found[3] ?? '*'
  if ((scheme !== '*' && scheme !== page.scheme) || (port !== '*' && port !== page.port)) {
    return false
  }
  if (host.startsWith('*.')) {
    return !isAddress(page.host) && (page.host === host.substring(2) || page.host.endsWith(host.substring(1)))
  }
  return host === '*' || host === page.host
}

// 只有 * 是通配符，可以跨目录。不转成正则：写法由扩展决定，回溯可能非常慢
function matchesGlob(glob: string, path: string): boolean {
  let at = 0
  let star = -1
  let resume = 0
  let next = 0
  while (next < path.length) {
    if (at < glob.length && glob[at] === '*') {
      star = at++
      resume = next
    } else if (at < glob.length && glob[at] === path[next]) {
      at++
      next++
    } else if (star >= 0) {
      at = star + 1
      next = ++resume
    } else {
      return false
    }
  }
  while (at < glob.length && glob[at] === '*') {
    at++
  }
  return at === glob.length
}

function listLength(value: Object | undefined): number {
  return Array.isArray(value) ? (value as Object[]).length : 0
}

function accessibleCount(entries: Object[]): number {
  let count = 0
  for (const value of entries) {
    const entry = asObject(value)
    count += entry === undefined ? 0 : listLength(entry['resources']) + listLength(entry['matches'])
  }
  return count
}

// pageUrl 所在的网页能否读取这个文件。只认 http、https 网页
export function webAccessible(manifestJson: string, path: string, pageUrl: string): boolean {
  const page = pageOrigin(pageUrl)
  const manifest = parseObject(manifestJson)
  const entries: Object | undefined = manifest === undefined ? undefined : manifest['web_accessible_resources']
  if (page === undefined || !Array.isArray(entries) || accessibleCount(entries as Object[]) > MAX_ACCESSIBLE) {
    return false
  }
  return (entries as Object[]).some((value: Object): boolean => {
    const entry = asObject(value)
    return entry !== undefined &&
      stringsIn(entry['matches']).some((pattern: string): boolean => matchesSite(pattern, page)) &&
      stringsIn(entry['resources']).some((glob: string): boolean => matchesGlob(glob.replace(/^\//, ''), path))
  })
}

// 跳转请求的框架地址含义没有写明：可能是目标地址，也可能是被跳转的框架原来的地址，
// 网页嵌入一个可公开的扩展页面就能借此冒充。所以主页面只认应用自己发起的跳转；
// 子框架在真机确认该地址就是发起者之前，一律不按扩展页面处理。
function isOwnPage(url: ExtensionUrl, request: ResourceRequest): boolean {
  if (request.kind === 'main') {
    return request.expected
  }
  if (request.kind === 'sub') {
    return false
  }
  return request.frameUrl === '' ? isOpeningPage(url, request) : parseExtensionUrl(request.frameUrl)?.id === url.id
}

// 页面最早的几个请求可能先于“页面已显示”的通知到达浏览器进程，那时系统还不知道框架的地址，给出的是空，之后也不会补上。
// 模拟器上约三分之一的扩展页面这样。网页的请求同样会没有地址，所以单凭空地址什么都不能给，要同时满足：
// 应用刚打开了这个扩展的页面、它还没有显示、请求来自同一个扩展（网页的请求带的是 cross-site）。
function isOpeningPage(url: ExtensionUrl, request: ResourceRequest): boolean {
  return request.opening === url.id && request.fetchSite === SAME_ORIGIN
}

// 是一次性模块的某一段，要先用 ModuleUrls.consume 核对
export function isModulePart(url: ExtensionUrl): boolean {
  return url.token !== '' || url.part !== ''
}

// 不检查扩展是否启用，先调用 isServed
export function resourceAccess(url: ExtensionUrl, request: ResourceRequest, manifestJson: string): ResourceAccess {
  // 模块的各段只给脚本加载；在 consume 之前判断，不会用掉它
  if (isModulePart(url) && request.kind !== 'script') {
    return ''
  }
  if (isOwnPage(url, request)) {
    return 'extension'
  }
  return webAccessible(manifestJson, url.path, request.frameUrl) ? 'page' : ''
}

// 与请求头 Origin 的写法相同：小写，不带默认端口。不是 http、https 网页时返回空
export function siteOrigin(url: string): string {
  const page = pageOrigin(url)
  return page === undefined ? '' :
    page.scheme + '://' + page.host + (Number(page.port) === Number(defaultPort(page.scheme)) ? '' : ':' + page.port)
}

// 网站发来、不必等检查就能确定要拒绝的请求。url 看不懂时为 undefined，manifest 还没读到时为 undefined。
// 资源服务每应答一次，系统就留下约 4 KB，恶意网页反复请求时会越来越多，所以尽早拒绝。放过去的仍要做全部检查
export function isHopeless(url: ExtensionUrl | undefined, request: EarlyRequest, manifest: string | undefined): boolean {
  if (request.site !== CROSS_SITE || DOCUMENT_REQUESTS.indexOf(request.destination) >= 0) {
    return false
  }
  if (url === undefined || request.method.toUpperCase() !== 'GET') {
    return true
  }
  return manifest !== undefined && bellNumber(url) === undefined && siteOrigin(request.origin) !== '' &&
    !webAccessible(manifest, url.path, request.origin)
}

// 可能被网页加载的包内脚本。不看是哪些网站，取用时再由 resourceAccess 判断
export function accessibleScripts(manifestJson: string, paths: string[]): string[] {
  const manifest = parseObject(manifestJson)
  const entries: Object | undefined = manifest === undefined ? undefined : manifest['web_accessible_resources']
  if (!Array.isArray(entries) || accessibleCount(entries as Object[]) > MAX_ACCESSIBLE) {
    return []
  }
  const globs: string[] = []
  for (const value of entries as Object[]) {
    stringsIn(asObject(value)?.['resources']).forEach((glob: string): void => { globs.push(glob.replace(/^\//, '')) })
  }
  return paths.filter((path: string): boolean => contentType(path) === 'text/javascript' &&
    globs.some((glob: string): boolean => matchesGlob(glob, path)))
}

export function contentType(path: string): string {
  const name = path.substring(path.lastIndexOf('/') + 1)
  const dot = name.lastIndexOf('.')
  return dot < 0 ? UNKNOWN_TYPE : CONTENT_TYPES.get(name.substring(dot + 1).toLowerCase()) ?? UNKNOWN_TYPE
}

export function extensionPageCsp(manifestJson: string): string {
  const manifest = parseObject(manifestJson)
  const policies = manifest === undefined ? undefined : asObject(manifest['content_security_policy'])
  const declared: Object | undefined = policies === undefined ? undefined : policies['extension_pages']
  if (typeof declared !== 'string') {
    return DEFAULT_CSP
  }
  const policy = (declared as string).trim()
  // 换行等字符会破坏响应头
  return /^[\x20-\x7E]+$/.test(policy) ? policy + ', ' + MINIMUM_CSP : DEFAULT_CSP
}

function withoutHash(url: string): string {
  const hash = url.indexOf('#')
  return hash < 0 ? url : url.substring(0, hash)
}

// 只比较整个地址去掉 # 之后的部分，空地址不与任何地址相同
export function sameAddress(left: string, right: string): boolean {
  return left !== '' && withoutHash(left) === withoutHash(right)
}

// 参数和 # 部分里不能直接写在网址里的字符编码，已经编码的不变
function encoded(text: string): string {
  return encodeURI(text).replace(/%25([0-9A-Fa-f]{2})/g, '%$1').replace(/'/g, '%27')
}

// 把扩展给出的地址写成浏览器报告的样子，才能和跳转请求比较。不是扩展地址时返回空
export function pageAddress(url: string): string {
  const parsed = parseExtensionUrl(url)
  const rest = url.search(/[?#]/)
  try {
    return parsed === undefined ? '' :
      extensionUrl(parsed.id, parsed.path) + (rest < 0 ? '' : encoded(url.substring(rest)))
  } catch (error) {
    // 不成对的代理字符
    return ''
  }
}

// 只在一个网页组件里提供的文件。可能含密钥，只给它所属扩展自己的页面
export function hostedFile(url: ExtensionUrl, access: ResourceAccess, id: string | undefined,
  files: Map<string, string> | undefined): string | undefined {
  return access === 'extension' && id !== undefined && url.id === id ? files?.get(url.path) : undefined
}

// 应用要在网页组件的主页面打开扩展页面（后台、offscreen、弹窗、设置、引导页）时，先声明再加载：
//   if (pages.expect(url)) { controller.loadUrl(url) }
// url 要用 extensionUrl 生成，查询参数按网址规则编码，因为按整个地址（不含 # 部分）比较。
// 只对下一次扩展地址的主页面跳转有效一次：重新加载、崩溃重建、tabs.update 都要再声明一次。
// 加载失败、改去别的网页或组件销毁时调用 cancel，免得留给网页发起的跳转。每个网页组件单独一个实例。
// 主页面显示出来（onNavigationEntryCommitted）时调用 committed。
export class ExpectedPage {
  private address: string = ''
  private openingId: string = ''

  // 已经请求、还没有显示的页面属于哪个扩展，没有时为空
  get opening(): string {
    return this.openingId
  }

  // 不是扩展地址时返回 false，之前的声明也作废
  expect(url: string): boolean {
    this.openingId = ''
    this.address = parseExtensionUrl(url) === undefined ? '' : withoutHash(url)
    return this.address !== ''
  }

  // 由资源服务调用；不管对不对得上，声明都用掉
  take(url: string): boolean {
    const matched = sameAddress(url, this.address)
    this.address = ''
    this.openingId = matched ? parseExtensionUrl(url)?.id ?? '' : ''
    return matched
  }

  // 主页面显示出来了，不管是哪个地址
  committed(): void {
    this.openingId = ''
  }

  cancel(): void {
    this.address = ''
    this.openingId = ''
  }
}

// load 照常加载；reopen 取消，重新打开这个扩展页面；tab 取消，用普通标签页打开；block 取消
export type SettingsNavigation = 'load' | 'reopen' | 'tab' | 'block'

function isOwnAddress(url: string, id: string): boolean {
  const parsed = parseExtensionUrl(url)
  return parsed !== undefined && parsed.id === id && parsed.token === '' && parsed.part === ''
}

// 设置页所在网页组件的主页面跳转。address 是应用打开的地址，opened 是它已经开始显示。
// ExpectedPage 的声明只能用一次，所以重新加载和本扩展的其他页面都要换一个网页组件重新打开
export function settingsNavigation(url: string, address: string, id: string, opened: boolean): SettingsNavigation {
  // 只改了 # 部分，还是同一个文档
  if (sameAddress(url, address) && (!opened || (url !== address && url.indexOf('#') >= 0))) {
    return 'load'
  }
  if (isOwnAddress(url, id)) {
    return 'reopen'
  }
  return /^https?:\/\//i.test(url) ? 'tab' : 'block'
}

// 兜底：不是每一种跳转都一定经过 onLoadIntercept。destination 是请求头 Sec-Fetch-Dest
export function isForeignDocument(destination: string, url: string, id: string): boolean {
  return destination === 'document' && !isOwnAddress(url, id)
}

export interface ModuleParts {
  opening: string
  body: string
}

// url 是 issue 发出的一次性地址。正文的地址里没有随机数，每次都相同
export function moduleParts(url: ExtensionUrl): ModuleParts {
  const address = extensionUrl(url.id, url.path) + '?'
  const run = url.run === 1 ? '' : RUN_KEY + '=' + url.run + '&'
  const parts: ModuleParts = {
    opening: address + MODULE_KEY + '=' + url.token + '&' + run + PART_KEY + '=open',
    body: address + run + PART_KEY + '=body'
  }
  return parts
}

// 一次性模块地址：import() 加载的脚本拿不到注入闭包里的 chrome，所以分三段返回，内容和原因见 Injection.ets 的 moduleWrapper。
// 每个网页组件单独一个实例，随组件丢弃。issue 返回可直接 import() 的地址，不是包内脚本时返回空。
// consume 核对任意一段，对得上时返回 true，否则应答 403。取过一次性地址之后，开门的一段和正文才能各取一次。
// 参数放在查询里，模块内的相对 import 仍指向正常的包内路径。它不替代访问检查，网页仍只能取声明过的文件。
export class ModuleUrls {
  // 返回 16 到 64 个字母、数字或连字符，必须无法预测
  private readonly random: () => string
  private grants: ModuleGrant[] = []
  // 一次性地址取过之后，等着取的两段。同一个网页已有正文时不会再取它，留下的由上限清理
  private parts: ModuleGrant[] = []

  constructor(random: () => string) {
    this.random = random
  }

  // pageUrl：索取地址的框架，见 pageOf
  issue(id: string, path: string, pageUrl: string = ''): string {
    if (!EXTENSION_ID.test(id) || !isPackagePath(path) || contentType(path) !== 'text/javascript') {
      return ''
    }
    const address = extensionUrl(id, path)
    if (address === '') {
      return ''
    }
    const grant: ModuleGrant = { id: id, path: path, token: this.random(), part: '', pageUrl: pageUrl }
    // 只取地址不加载时会越积越多，丢掉最早的
    this.grants = this.grants.concat([grant]).slice(-MAX_UNUSED_MODULES)
    return address + '?' + MODULE_KEY + '=' + grant.token
  }

  // 页面最早的请求可能没有框架地址（见 isOpeningPage），这时用索取一次性地址的框架代替。
  // 对不上时返回空。不会用掉它
  pageOf(url: ExtensionUrl): string {
    return this.find(url)?.pageUrl ?? ''
  }

  has(url: ExtensionUrl): boolean {
    return this.find(url) !== undefined
  }

  // 扩展停用、更新、删除时，或不写 id：网页组件关闭、重新开始时
  clear(id?: string): void {
    const isOther = (grant: ModuleGrant): boolean => id !== undefined && grant.id !== id
    this.grants = this.grants.filter(isOther)
    this.parts = this.parts.filter(isOther)
  }

  consume(url: ExtensionUrl): boolean {
    const found = this.find(url)
    if (found === undefined) {
      return false
    }
    const isOther = (grant: ModuleGrant): boolean => grant !== found
    this.grants = this.grants.filter(isOther)
    this.parts = this.parts.filter(isOther)
    if (found.part === '') {
      const opening: ModuleGrant = { id: found.id, path: found.path, token: found.token, part: 'open', pageUrl: found.pageUrl }
      const body: ModuleGrant = { id: found.id, path: found.path, token: '', part: 'body', pageUrl: found.pageUrl }
      this.parts = this.parts.concat([opening, body]).slice(-MAX_UNUSED_MODULES)
    }
    return true
  }

  private find(url: ExtensionUrl): ModuleGrant | undefined {
    return !isModulePart(url) ? undefined : this.grants.concat(this.parts).find((grant: ModuleGrant): boolean =>
      grant.part === url.part && grant.token === url.token && grant.id === url.id && grant.path === url.path)
  }
}
