// 扩展 manifest.json 解析与权限说明。输入来自下载的扩展包，不可信：类型不对时返回 'format' 或忽略该字段，不抛异常。

export interface ExtensionInfo {
  name: string
  description: string
  version: string
  // 包内相对路径，没有可用图标时为空
  icon: string
  permissions: string[]
  // host_permissions 与 content_scripts.matches 的原始匹配模式
  hosts: string[]
  // minimum_chrome_version 的主版本号，未声明时为 0
  minimumChrome: number
  // 有在网页里运行的脚本（content_scripts）
  hasPageScripts: boolean
}

export interface ManifestResult {
  info?: ExtensionInfo
  // '' | 'format' | 'mv2' | 'kernel'
  problem: string
}

const MANIFEST_VERSION = 3
const LINE_ALL_SITES = '可以读取和修改你访问的网页，包括你输入的内容'
const LINE_SITES = '可以读取和修改这些网站：'
const SITE_SEPARATOR = '、'
const LINE_TABS = '可以查看你打开的标签页'
const LINE_STORAGE = '在本机保存设置和数据'
const LINE_NETWORK = '可以拦截或修改网络请求'
// 扩展脚本和网页脚本在同一个环境里，网页能冒充它发消息，见 Injection.ets
const LINE_RISK = '在此扩展运行的网站上，网页可能读取和修改它保存的设置和数据，并让它代为访问公开网址'
// 扩展的存储不分普通和无痕
const LINE_INCOGNITO = '此扩展可能会保存无痕标签里打开的网址，网页也可能读到'
const LINE_OTHER = '还申请了这些权限：'
const ALL_URLS = '<all_urls>'
// 名称、版本超长视为格式错误，说明超长则截断，避免把权限说明挤出确认框或在里面仿写
const MAX_NAME = 75
const MAX_VERSION = 32
const MAX_DESCRIPTION = 132
// 网站模式和权限的总数上限；后面的去重和比较都随它的平方增长
const MAX_ACCESS = 1000
const LOCALE = /^[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8}){0,2}$/
const PERMISSION_ID = /^[A-Za-z][A-Za-z0-9_.]{0,63}$/

function parseObject(text: string): Record<string, Object> | undefined {
  try {
    const value: Object | null = JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.substring(1) : text) as Object | null
    return asObject(value)
  } catch (error) {
    return undefined
  }
}

function asObject(value: Object | null | undefined): Record<string, Object> | undefined {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return undefined
  }
  return value as Record<string, Object>
}

// 控制字符和文字方向字符能把确认框里的文字改得面目全非，看不见的字符能让名称显示成空白。
// 去掉 U+200D 会把组合表情拆成几个单独的表情，仍然看得见
function plainText(value: string): string {
  return value.replace(/[\u00AD\u061C\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u206F]/g, '')
    .replace(/[\u0000-\u001F\u007F-\u009F\u2028\u2029\s]+/g, ' ').trim()
}

function clip(value: string, max: number): string {
  if (value.length <= max) {
    return value
  }
  // 不在代理对中间切开
  const last = value.charCodeAt(max - 1)
  return value.substring(0, last >= 0xD800 && last <= 0xDBFF ? max - 1 : max)
}

// 扩展的消息键名不分大小写；只遍历自有键，避免命中原型上的属性
function findMessage(messages: Record<string, Object> | undefined, key: string): string {
  if (messages === undefined) {
    return ''
  }
  const wanted = key.toLowerCase()
  for (const name of Object.keys(messages)) {
    if (name.toLowerCase() === wanted) {
      const entry = asObject(messages[name])
      const message: Object | undefined = entry === undefined ? undefined : entry['message']
      return typeof message === 'string' ? message as string : ''
    }
  }
  return ''
}

function localise(value: Object | undefined, messages: Record<string, Object> | undefined): string {
  if (typeof value !== 'string') {
    return ''
  }
  return plainText((value as string).replace(/__MSG_([A-Za-z0-9_@]+)__/g,
    (whole: string, key: string): string => findMessage(messages, key)))
}

function lengthOf(value: Object | undefined): number {
  return Array.isArray(value) ? (value as Object[]).length : 0
}

// 去重之前的总数
function accessCount(manifest: Record<string, Object>): number {
  let count = lengthOf(manifest['permissions']) + lengthOf(manifest['host_permissions'])
  const scripts: Object | undefined = manifest['content_scripts']
  if (Array.isArray(scripts)) {
    for (const item of scripts as Object[]) {
      const script = asObject(item)
      count += script === undefined ? 0 : lengthOf(script['matches'])
    }
  }
  return count
}

// 把数组里的字符串按出现顺序并入 into；字段存在但不是数组时返回 false
function collectStrings(value: Object | undefined, into: string[]): boolean {
  if (value === undefined) {
    return true
  }
  if (!Array.isArray(value)) {
    return false
  }
  for (const item of value as Object[]) {
    if (typeof item === 'string' && into.indexOf(item as string) < 0) {
      into.push(item as string)
    }
  }
  return true
}

function collectContentMatches(value: Object | undefined, into: string[]): boolean {
  if (value === undefined) {
    return true
  }
  if (!Array.isArray(value)) {
    return false
  }
  for (const item of value as Object[]) {
    const script = asObject(item)
    if (script !== undefined && !collectStrings(script['matches'], into)) {
      return false
    }
  }
  return true
}

function runsOnPages(value: Object | undefined): boolean {
  return Array.isArray(value) &&
    (value as Object[]).some((item: Object): boolean => lengthOf(asObject(item)?.['matches']) > 0)
}

function largestIcon(value: Object | undefined): string {
  const icons = asObject(value)
  if (icons === undefined) {
    return ''
  }
  let size = 0
  let path = ''
  for (const key of Object.keys(icons)) {
    const candidate: Object = icons[key]
    if (Number(key) > size && typeof candidate === 'string') {
      size = Number(key)
      path = candidate as string
    }
  }
  path = path.replace(/^\/+/, '')
  return path.indexOf('..') < 0 ? path : ''
}

function majorVersion(value: Object | undefined): number {
  if (typeof value !== 'string') {
    return 0
  }
  const major = parseInt(value as string, 10)
  return major > 0 ? major : 0
}

// 默认语言的目录名；会拼进文件路径，所以只接受普通的语言代码
// 扩展的设置页：options_ui.page，没有时用 options_page。返回包内地址（可带 ? 和 #），没有或指向包外时返回空
export function optionsPage(text: string): string {
  const manifest = parseObject(text)
  const given: Object | undefined = asObject(manifest?.['options_ui'])?.['page'] ?? manifest?.['options_page']
  if (typeof given !== 'string') {
    return ''
  }
  const page = given as string
  return page.startsWith('//') || /^[a-z][a-z0-9+.-]*:/i.test(page) ? '' : page.replace(/^(\.?\/)+/, '')
}

export function defaultLocale(text: string): string {
  const manifest = parseObject(text)
  const locale: Object | undefined = manifest === undefined ? undefined : manifest['default_locale']
  return typeof locale === 'string' && LOCALE.test(locale as string) ? locale as string : ''
}

export function readManifest(text: string, messages: string, kernel: number): ManifestResult {
  const format: ManifestResult = { problem: 'format' }
  const manifest = parseObject(text)
  if (manifest === undefined || typeof manifest['manifest_version'] !== 'number') {
    return format
  }
  const manifestVersion = manifest['manifest_version'] as number
  if (manifestVersion !== MANIFEST_VERSION) {
    const older: ManifestResult = { problem: 'mv2' }
    return manifestVersion < MANIFEST_VERSION ? older : format
  }
  if (accessCount(manifest) > MAX_ACCESS) {
    return format
  }

  const table = parseObject(messages)
  const name = localise(manifest['name'], table)
  const version = localise(manifest['version'], undefined)
  const permissions: string[] = []
  const hosts: string[] = []
  if (name === '' || name.length > MAX_NAME || version === '' || version.length > MAX_VERSION ||
    !collectStrings(manifest['permissions'], permissions) ||
    !collectStrings(manifest['host_permissions'], hosts) ||
    !collectContentMatches(manifest['content_scripts'], hosts)) {
    return format
  }
  // 权限名会原样显示给用户，只接受普通的 ASCII 标识符
  if (permissions.some((entry: string): boolean => !isPattern(entry) && !PERMISSION_ID.test(entry))) {
    return format
  }
  // 确认框里显示的网站名只允许可见 ASCII（国际化域名用 punycode），否则扩展能借它伪造说明文字
  if (sitesOf(permissions, hosts).some((site: string): boolean => !/^[\x21-\x7E]+$/.test(site))) {
    return format
  }

  const minimumChrome = majorVersion(manifest['minimum_chrome_version'])
  if (minimumChrome > kernel) {
    const newer: ManifestResult = { problem: 'kernel' }
    return newer
  }
  const info: ExtensionInfo = {
    name: name,
    description: clip(localise(manifest['description'], table), MAX_DESCRIPTION),
    version: version,
    icon: largestIcon(manifest['icons']),
    permissions: permissions,
    hosts: hosts,
    minimumChrome: minimumChrome,
    hasPageScripts: runsOnPages(manifest['content_scripts'])
  }
  const result: ManifestResult = { info: info, problem: '' }
  return result
}

function isPattern(value: string): boolean {
  return value === ALL_URLS || value.indexOf('://') >= 0
}

// 匹配模式里的主机名（小写、去端口）；取不出主机名时原样返回，宁可显示得难看也不能漏掉
function siteOf(pattern: string): string {
  const start = pattern.indexOf('://')
  if (start < 0) {
    return pattern
  }
  const rest = pattern.substring(start + 3)
  const slash = rest.indexOf('/')
  const host = (slash < 0 ? rest : rest.substring(0, slash)).toLowerCase().replace(/:(\d+|\*)$/, '')
  return host === '' ? pattern : host
}

// 仅用于显示：任意主机，或整个顶级域（*.com），都按所有网站说
function isAllSites(site: string): boolean {
  return site === ALL_URLS || site === '*' || /^\*\.[^.]*\.?$/.test(site)
}

// Manifest V2 把网站写在 permissions 里，这里一并算上，避免少说
function patternsOf(permissions: string[], hosts: string[]): string[] {
  return hosts.concat(permissions.filter((entry: string): boolean => isPattern(entry)))
}

function sitesOf(permissions: string[], hosts: string[]): string[] {
  const sites: string[] = []
  for (const pattern of patternsOf(permissions, hosts)) {
    const site = siteOf(pattern)
    if (sites.indexOf(site) < 0) {
      sites.push(site)
    }
  }
  return sites
}

// 这两个权限不需要网站模式就能影响所有网站
function reachesEverySite(permissions: string[]): boolean {
  return permissions.indexOf('debugger') >= 0 || permissions.indexOf('proxy') >= 0
}

function isNetworkRule(permission: string): boolean {
  return permission.startsWith('declarativeNetRequest')
}

function featureLines(permissions: string[]): string[] {
  const lines: string[] = []
  if (permissions.indexOf('tabs') >= 0) {
    lines.push(LINE_TABS)
  }
  if (permissions.indexOf('storage') >= 0 || permissions.indexOf('unlimitedStorage') >= 0) {
    lines.push(LINE_STORAGE)
  }
  if (permissions.some((entry: string): boolean => isNetworkRule(entry))) {
    lines.push(LINE_NETWORK)
  }
  return lines
}

// 没有专门说明的权限
function otherPermissions(permissions: string[]): string[] {
  const others: string[] = []
  for (const entry of permissions) {
    if (!isPattern(entry) && !isNetworkRule(entry) && entry !== 'tabs' && entry !== 'storage' &&
      entry !== 'unlimitedStorage' && others.indexOf(entry) < 0) {
      others.push(entry)
    }
  }
  return others
}

function otherLines(others: string[]): string[] {
  return others.length > 0 ? [LINE_OTHER + others.join(SITE_SEPARATOR)] : []
}

function siteLines(permissions: string[], hosts: string[]): string[] {
  const sites = sitesOf(permissions, hosts)
  if (reachesEverySite(permissions) || sites.some((site: string): boolean => isAllSites(site))) {
    return [LINE_ALL_SITES]
  }
  return sites.length > 0 ? [LINE_SITES + sites.join(SITE_SEPARATOR)] : []
}

export function permissionLines(permissions: string[], hosts: string[]): string[] {
  return siteLines(permissions, hosts).concat(featureLines(permissions), otherLines(otherPermissions(permissions)))
}

// 运行之前要让用户知道的风险，没有时为空
export function riskLines(info: ExtensionInfo): string[] {
  return info.hasPageScripts ? [LINE_RISK] : []
}

// 在无痕标签中启用后一直显示
export function incognitoLines(info: ExtensionInfo): string[] {
  return info.hasPageScripts ? [LINE_INCOGNITO] : []
}

// <all_urls> 和 http、https、* 这几种协议属于网页；file、ftp 等与网页互不覆盖
function schemeOf(pattern: string): string {
  const start = pattern.indexOf('://')
  const scheme = start < 0 ? '' : pattern.substring(0, start).toLowerCase()
  return pattern === ALL_URLS || scheme === '*' || scheme === 'http' || scheme === 'https' ? 'web' : scheme
}

// 判断更新时从严：只有真正的全部网页才算已经授权所有网站
function grantsEveryWebSite(pattern: string): boolean {
  return schemeOf(pattern) === 'web' && (pattern === ALL_URLS || siteOf(pattern) === '*')
}

function covers(granted: string, wanted: string): boolean {
  if (schemeOf(granted) !== schemeOf(wanted)) {
    return false
  }
  const grantedSite = siteOf(granted)
  const site = siteOf(wanted)
  if (grantedSite === site || grantedSite === '*') {
    return true
  }
  if (!grantedSite.startsWith('*.')) {
    return false
  }
  const domain = grantedSite.substring(2)
  return site === domain || site.endsWith('.' + domain)
}

// 更新后比原来多要的权限说明；没有新要求时为空。按覆盖范围比较，而不是比较文字
export function addedAccess(before: ExtensionInfo, after: ExtensionInfo): string[] {
  const granted = patternsOf(before.permissions, before.hosts)
  const everything = reachesEverySite(before.permissions) ||
    granted.some((pattern: string): boolean => grantsEveryWebSite(pattern))
  const gained = !everything && (reachesEverySite(after.permissions) ||
    patternsOf(after.permissions, after.hosts).some((pattern: string): boolean =>
      !granted.some((old: string): boolean => covers(old, pattern))))
  const known = featureLines(before.permissions)
  const features = featureLines(after.permissions).filter((line: string): boolean => known.indexOf(line) < 0)
  const listed = otherPermissions(before.permissions)
  const others = otherPermissions(after.permissions)
  const newOther = others.some((entry: string): boolean => listed.indexOf(entry) < 0)
  return (gained ? siteLines(after.permissions, after.hosts) : [])
    .concat(features, newOther ? otherLines(others) : [])
}
