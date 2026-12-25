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
const ALL_URLS = '<all_urls>'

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

// 控制字符和文字方向字符能把确认框里的文字改得面目全非
function plainText(value: string): string {
  return value.replace(/[\u200E\u200F\u202A-\u202E\u2066-\u2069]/g, '')
    .replace(/[\u0000-\u001F\u007F-\u009F\u2028\u2029\s]+/g, ' ').trim()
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

  const table = parseObject(messages)
  const name = localise(manifest['name'], table)
  const version = localise(manifest['version'], undefined)
  const permissions: string[] = []
  const hosts: string[] = []
  if (name === '' || version === '' ||
    !collectStrings(manifest['permissions'], permissions) ||
    !collectStrings(manifest['host_permissions'], hosts) ||
    !collectContentMatches(manifest['content_scripts'], hosts)) {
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
    description: localise(manifest['description'], table),
    version: version,
    icon: largestIcon(manifest['icons']),
    permissions: permissions,
    hosts: hosts,
    minimumChrome: minimumChrome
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

// 任意主机，或整个顶级域（*.com）
function isAllSites(site: string): boolean {
  return site === ALL_URLS || site === '*' || /^\*\.[^.]*\.?$/.test(site)
}

// Manifest V2 把网站写在 permissions 里，这里一并算上，避免少说
function sitesOf(permissions: string[], hosts: string[]): string[] {
  const sites: string[] = []
  for (const pattern of hosts.concat(permissions.filter((entry: string): boolean => isPattern(entry)))) {
    const site = siteOf(pattern)
    if (sites.indexOf(site) < 0) {
      sites.push(site)
    }
  }
  return sites
}

function featureLines(permissions: string[]): string[] {
  const lines: string[] = []
  if (permissions.indexOf('tabs') >= 0) {
    lines.push(LINE_TABS)
  }
  if (permissions.indexOf('storage') >= 0 || permissions.indexOf('unlimitedStorage') >= 0) {
    lines.push(LINE_STORAGE)
  }
  if (permissions.some((entry: string): boolean => entry.startsWith('declarativeNetRequest'))) {
    lines.push(LINE_NETWORK)
  }
  return lines
}

function siteLines(sites: string[]): string[] {
  if (sites.some((site: string): boolean => isAllSites(site))) {
    return [LINE_ALL_SITES]
  }
  return sites.length > 0 ? [LINE_SITES + sites.join(SITE_SEPARATOR)] : []
}

export function permissionLines(permissions: string[], hosts: string[]): string[] {
  return siteLines(sitesOf(permissions, hosts)).concat(featureLines(permissions))
}

function covers(granted: string, site: string): boolean {
  if (granted === site) {
    return true
  }
  if (!granted.startsWith('*.')) {
    return false
  }
  const domain = granted.substring(2)
  return site === domain || site.endsWith('.' + domain)
}

// 更新后比原来多要的权限说明；没有新要求时为空。按覆盖范围比较，而不是比较文字
export function addedAccess(before: ExtensionInfo, after: ExtensionInfo): string[] {
  const granted = sitesOf(before.permissions, before.hosts)
  const wanted = sitesOf(after.permissions, after.hosts)
  const gained = !granted.some((site: string): boolean => isAllSites(site)) &&
    wanted.some((site: string): boolean => !granted.some((old: string): boolean => covers(old, site)))
  const known = featureLines(before.permissions)
  const features = featureLines(after.permissions).filter((line: string): boolean => known.indexOf(line) < 0)
  return (gained ? siteLines(wanted) : []).concat(features)
}
