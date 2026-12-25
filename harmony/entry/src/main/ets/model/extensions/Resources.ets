// 扩展地址的解析和访问判断。地址、来源和 manifest 都不可信：看不懂的一律拒绝，不抛异常。
import type { InstalledExtension } from './Registry'

export interface ExtensionUrl {
  id: string
  // 解码后的包内路径
  path: string
  // 一次性模块地址的随机数，普通地址为空
  token: string
}

export interface ResourceRequest {
  // 平台给出的发起请求的框架地址，可能为空
  frameUrl: string
  // '' 为脚本、样式、fetch 等普通请求；'main'、'sub' 为主页面和子框架的跳转
  navigation: '' | 'main' | 'sub'
  // 应用专门用来显示某个扩展页面（后台、弹窗等）的网页组件填扩展 ID，普通标签页为空
  owner: string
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
  prologue: string
}

export const EXTENSION_SCHEME = 'starreach-extension'
const MODULE_KEY = 'starreach-module'
// 与 InstallFlow.ets 的规则相同，由测试保证一致
const EXTENSION_ID = /^[a-p]{32}$/
const EXTENSION_URL = /^starreach-extension:\/\/([a-p]{32})\/([^?#]+)(?:\?([^#]*))?(?:#.*)?$/
const MODULE_TOKEN = /^[A-Za-z0-9-]{16,64}$/
// 安装时文件名不超过 255 字节
const MAX_PATH = 255
const MAX_UNUSED_MODULES = 256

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

// 没有模块标记时为空；标记写错或重复时返回 undefined，不能当作普通地址
function moduleToken(query: string): string | undefined {
  const marks = query.split('&').filter((part: string): boolean =>
    part === MODULE_KEY || part.startsWith(MODULE_KEY + '='))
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
  if (!isPackagePath(path) || token === undefined) {
    return undefined
  }
  const parsed: ExtensionUrl = { id: found[1], path: path, token: token }
  return parsed
}

export function extensionUrl(id: string, path: string): string {
  return EXTENSION_SCHEME + '://' + id + '/' +
    path.split('/').map((part: string): string => encodeURIComponent(part)).join('/')
}

// 已安装、已启用；无痕网页还要打开该扩展的无痕开关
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
    return page.host === host.substring(2) || page.host.endsWith(host.substring(1))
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

// pageUrl 所在的网页能否读取这个文件。只认 http、https 网页
export function webAccessible(manifestJson: string, path: string, pageUrl: string): boolean {
  const page = pageOrigin(pageUrl)
  const manifest = parseObject(manifestJson)
  const entries: Object | undefined = manifest === undefined ? undefined : manifest['web_accessible_resources']
  if (page === undefined || !Array.isArray(entries)) {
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
// 网页嵌入一个可公开的扩展页面就能借此冒充。所以跳转只在应用指定的网页组件里按扩展页面处理。
function isOwnPage(url: ExtensionUrl, request: ResourceRequest): boolean {
  if (request.navigation === 'main') {
    return request.owner === url.id
  }
  const frame = parseExtensionUrl(request.frameUrl)
  if (frame === undefined || frame.id !== url.id) {
    return false
  }
  return request.navigation === '' || (request.owner === url.id && frame.path !== url.path)
}

// 不检查扩展是否启用，先调用 isServed
export function resourceAccess(url: ExtensionUrl, request: ResourceRequest, manifestJson: string): ResourceAccess {
  // 来源明确是网页时，不管在哪个网页组件里都按网页处理
  if (pageOrigin(request.frameUrl) !== undefined) {
    return webAccessible(manifestJson, url.path, request.frameUrl) ? 'page' : ''
  }
  return isOwnPage(url, request) ? 'extension' : ''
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

// 一次性模块地址：import() 加载的脚本拿不到注入闭包里的 chrome，返回文件时在最前面加上 prologue 把它取出来。
// prologue 含口令，所以每个地址只返回一次。每个网页组件单独一个实例，随组件丢弃。
// issue 返回可直接 import() 的地址，不是包内脚本时返回空；consume 第一次返回 prologue，之后返回 undefined（应答 403）。
// 随机数放在查询参数里，模块内的相对 import 仍指向正常的包内路径。它不替代访问检查，网页仍只能取声明过的文件。
export class ModuleUrls {
  // 返回 16 到 64 个字母、数字或连字符，必须无法预测
  private readonly random: () => string
  private grants: ModuleGrant[] = []

  constructor(random: () => string) {
    this.random = random
  }

  issue(id: string, path: string, prologue: string): string {
    if (!EXTENSION_ID.test(id) || !isPackagePath(path) || contentType(path) !== 'text/javascript') {
      return ''
    }
    const grant: ModuleGrant = { id: id, path: path, token: this.random(), prologue: prologue }
    // 只取地址不加载时会越积越多，丢掉最早的
    this.grants = this.grants.concat([grant]).slice(-MAX_UNUSED_MODULES)
    return extensionUrl(id, path) + '?' + MODULE_KEY + '=' + grant.token
  }

  consume(url: ExtensionUrl): string | undefined {
    const found = this.grants.find((grant: ModuleGrant): boolean =>
      grant.token === url.token && grant.id === url.id && grant.path === url.path)
    this.grants = this.grants.filter((grant: ModuleGrant): boolean => grant !== found)
    return found?.prologue
  }
}
