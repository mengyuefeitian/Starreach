// 网址匹配模式和 content_scripts 的读取，规则与 Chrome 一致。manifest 不可信：不抛异常。
// 这里决定扩展能在哪些网页运行，看不懂的一律当作不匹配。

export interface SitePattern {
  // http、https 或 *（两者都行）；空表示写法正确但永远不匹配的协议，例如 file
  scheme: string
  // 小写、不带末尾的点；* 为任意
  host: string
  subdomains: boolean
  // 数字或 *
  port: string
  // 只有 * 是通配符，与“路径加查询参数”比较
  path: string
}

export type RunAt = 'document_start' | 'document_end' | 'document_idle'
export type ScriptWorld = 'ISOLATED' | 'MAIN'
// 在这个地址里：不运行、只在主页面里运行、在所有框架里运行
export type Reach = '' | 'main' | 'all'

// js、css 是包内路径
export interface ContentScript {
  matches: SitePattern[]
  excludeMatches: SitePattern[]
  includeGlobs: string[]
  excludeGlobs: string[]
  js: string[]
  css: string[]
  runAt: RunAt
  allFrames: boolean
  world: ScriptWorld
}

interface PageAddress {
  scheme: string
  host: string
  port: string
  path: string
}

const ALL_URLS = '<all_urls>'
const WEB_PATTERN = /^(\*|https?):\/\/(\*|(?:\*\.)?[a-z0-9_-][a-z0-9_.-]*|\[[0-9a-f:.]+\])(?::(\d{1,5}|\*))?(\/.*)$/i
// Chrome 认识、但星域不在其中运行扩展的协议。其他协议多半是写错了，按无效处理：写错的排除规则不能当作没有
const OTHER_PATTERN = /^(?:file|filesystem|ftp|ws|wss|data|chrome|chrome-extension|chrome-search|chrome-untrusted|devtools|edge):\/\//i
const WEB_URL = /^(https?):\/\/(?:[^\/?#@]*@)?(\[[0-9a-f:.]+\]|[a-z0-9_.-]+)(?::(\d+))?([\/?][^#]*)?(?:#.*)?$/i
const MAX_PORT = 65535
// 与 Resources.ets 的包内路径规则相同
const MAX_PATH = 255

function withoutDot(host: string): string {
  return host.endsWith('.') ? host.substring(0, host.length - 1) : host
}

function parsePattern(pattern: string): SitePattern | undefined {
  if (pattern === ALL_URLS) {
    const all: SitePattern = { scheme: '*', host: '*', subdomains: false, port: '*', path: '/*' }
    return all
  }
  if (OTHER_PATTERN.test(pattern)) {
    const never: SitePattern = { scheme: '', host: '', subdomains: false, port: '*', path: '' }
    return never
  }
  const found = WEB_PATTERN.exec(pattern)
  if (found === null) {
    return undefined
  }
  const subdomains = found[2].startsWith('*.')
  const port = found[3] ?? '*'
  if (port !== '*' && Number(port) > MAX_PORT) {
    return undefined
  }
  const parsed: SitePattern = {
    scheme: found[1].toLowerCase(),
    host: withoutDot(found[2].substring(subdomains ? 2 : 0).toLowerCase()),
    subdomains: subdomains,
    port: port === '*' ? port : String(Number(port)),
    path: found[4]
  }
  return parsed
}

// 反斜杠在 ? 和 # 之前等于 /，规范化的地址里不会有；在后面是普通字符，浏览器原样保留
const UNSAFE_URL = /[\s\x00-\x1F]|^[^?#]*\\/

function parseAddress(url: string): PageAddress | undefined {
  const found = UNSAFE_URL.test(url) ? null : WEB_URL.exec(url)
  if (found === null) {
    return undefined
  }
  const scheme = found[1].toLowerCase()
  const path = found[4] ?? '/'
  const address: PageAddress = {
    scheme: scheme,
    host: withoutDot(found[2].toLowerCase()),
    port: found[3] ?? (scheme === 'https' ? '443' : '80'),
    path: path.startsWith('/') ? path : '/' + path
  }
  return address
}

// IP 地址没有子域名：*.0.0.1 不能匹配 127.0.0.1
function isAddress(host: string): boolean {
  return host.startsWith('[') || /(^|\.)(\d+|0x[0-9a-f]*)$/.test(host)
}

function matchesHost(pattern: SitePattern, host: string): boolean {
  if (pattern.subdomains) {
    return !isAddress(host) && (host === pattern.host || host.endsWith('.' + pattern.host))
  }
  return pattern.host === '*' || pattern.host === host
}

// 不转成正则：写法由扩展决定，回溯可能非常慢
function matchesGlob(glob: string, text: string): boolean {
  let at = 0
  let star = -1
  let resume = 0
  let next = 0
  while (next < text.length) {
    if (at < glob.length && glob[at] === '*') {
      star = at++
      resume = next
    } else if (at < glob.length && glob[at] === text[next]) {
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

// url 要是规范化后的地址（location.href、网络层给出的地址）。Injection.ets 的 CORE 里有一份网页内执行的同样规则，
// 两份由同一张测试表核对
export function matchesPattern(pattern: string, url: string): boolean {
  const site = parsePattern(pattern)
  const page = parseAddress(url)
  return site !== undefined && page !== undefined && matchesSite(site, page)
}

function matchesSite(site: SitePattern, page: PageAddress): boolean {
  return (site.scheme === '*' || site.scheme === page.scheme) &&
    (site.port === '*' || site.port === page.port) && matchesHost(site, page.host) &&
    // Chrome 里 /a/* 也匹配 /a
    (matchesGlob(site.path, page.path) || site.path === page.path + '/*')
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

// 没写时为空数组；写错时返回 undefined
function optionalStrings(value: Object | undefined): string[] | undefined {
  if (value === undefined) {
    return []
  }
  return Array.isArray(value) && (value as Object[]).every((item: Object): boolean => typeof item === 'string') ?
    value as string[] : undefined
}

function packagePaths(value: Object | undefined): string[] | undefined {
  const paths = optionalStrings(value)?.map((path: string): string => path.replace(/^\//, ''))
  const valid = paths?.every((path: string): boolean => path.length <= MAX_PATH && !/[\\%?#\x00]/.test(path) &&
    path.split('/').every((part: string): boolean => part !== '' && part !== '.' && part !== '..'))
  return valid === true ? paths : undefined
}

// ? 和 \ 在 Chrome 的 glob 里有特殊含义，没有实现，不能当成普通字符
function globs(value: Object | undefined): string[] | undefined {
  const found = optionalStrings(value)
  return found?.some((glob: string): boolean => /[?\\]/.test(glob)) === true ? undefined : found
}

function patterns(value: Object | undefined, skipInvalid: boolean): SitePattern[] | undefined {
  const texts = optionalStrings(value)
  if (texts === undefined) {
    return undefined
  }
  const sites: SitePattern[] = []
  for (const text of texts) {
    const site = parsePattern(text)
    if (site !== undefined) {
      sites.push(site)
    } else if (!skipInvalid) {
      return undefined
    }
  }
  return sites
}

function runAt(value: Object | undefined): RunAt | undefined {
  if (value === undefined) {
    return 'document_idle'
  }
  return value === 'document_start' || value === 'document_end' || value === 'document_idle' ? value as RunAt : undefined
}

function world(value: Object | undefined): ScriptWorld | undefined {
  if (value === undefined) {
    return 'ISOLATED'
  }
  return value === 'ISOLATED' || value === 'MAIN' ? value as ScriptWorld : undefined
}

function contentScript(entry: Record<string, Object>): ContentScript | undefined {
  // 忽略写错的 matches 只会少运行；写错的 exclude_matches 不能忽略，否则会在被排除的网页运行
  const matches = patterns(entry['matches'], true)
  const excludeMatches = patterns(entry['exclude_matches'], false)
  const includeGlobs = globs(entry['include_globs'])
  const excludeGlobs = globs(entry['exclude_globs'])
  const js = packagePaths(entry['js'])
  const css = packagePaths(entry['css'])
  const phase = runAt(entry['run_at'])
  const target = world(entry['world'])
  const allFrames: Object | undefined = entry['all_frames']
  if (matches === undefined || matches.length === 0 || excludeMatches === undefined || includeGlobs === undefined ||
    excludeGlobs === undefined || js === undefined || css === undefined || js.length + css.length === 0 ||
    phase === undefined || target === undefined || (allFrames !== undefined && typeof allFrames !== 'boolean')) {
    return undefined
  }
  const script: ContentScript = {
    matches: matches,
    excludeMatches: excludeMatches,
    includeGlobs: includeGlobs,
    excludeGlobs: excludeGlobs,
    js: js,
    css: css,
    runAt: phase,
    allFrames: allFrames === true,
    world: target
  }
  return script
}

// 不能完全照办的条目整条丢弃，其他条目不受影响。match_about_blank 不支持：about:blank 里什么都不运行
export function contentScripts(manifestJson: string): ContentScript[] {
  const manifest = parseObject(manifestJson)
  const entries: Object | undefined = manifest === undefined ? undefined : manifest['content_scripts']
  if (!Array.isArray(entries)) {
    return []
  }
  const scripts: ContentScript[] = []
  for (const value of entries as Object[]) {
    const entry = asObject(value)
    const script = entry === undefined ? undefined : contentScript(entry)
    if (script !== undefined) {
      scripts.push(script)
    }
  }
  return scripts
}

// 会得到 chrome 的脚本（ISOLATED，有 js）能不能在这个地址运行。url 为整个地址，glob 与它比较
export function contentReach(scripts: ContentScript[], url: string): Reach {
  const page = parseAddress(url)
  if (page === undefined) {
    return ''
  }
  const active = scripts.filter((script: ContentScript): boolean => script.world === 'ISOLATED' && script.js.length > 0 &&
    script.matches.some((site: SitePattern): boolean => matchesSite(site, page)) &&
    !script.excludeMatches.some((site: SitePattern): boolean => matchesSite(site, page)) &&
    (script.includeGlobs.length === 0 || script.includeGlobs.some((glob: string): boolean => matchesGlob(glob, url))) &&
    !script.excludeGlobs.some((glob: string): boolean => matchesGlob(glob, url)))
  return active.length === 0 ? '' : active.some((script: ContentScript): boolean => script.allFrames) ? 'all' : 'main'
}
