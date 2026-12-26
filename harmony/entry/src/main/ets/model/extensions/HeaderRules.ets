// 代发请求的请求头：扩展能自己设置哪些，以及它的 declarativeNetRequest 改头规则。
// 规则只用在扩展自己的代发请求上，浏览器和网页的请求从不经过这里。
//
// 只实现沉浸式翻译用到的部分：modifyHeaders 的 requestHeaders（set、remove），条件为 urlFilter、resourceTypes、
// domainType、initiatorDomains 和各自的反面。带有其他条件或操作的规则整条不用，不能当作没有那个条件。
// 限制：block、allow、redirect 和 responseHeaders 不起作用；updateDynamicRules 等接口没有实现。

export interface Header {
  // 小写
  name: string
  value: string
}

interface HeaderChange {
  name: string
  // 没有时为删除
  value?: string
}

export interface HeaderRule {
  priority: number
  filter: string
  isCaseSensitive: boolean
  changes: HeaderChange[]
}

type Fields = Record<string, Object | null>

const NAME = /^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/
const VALUE = /^[\t\x20-\x7E\x80-\xFF]*$/
// 登录信息、请求的目标和分界、压缩方式：谁都不能改
const FIXED: Set<string> = new Set([
  'cookie', 'cookie2', 'set-cookie', 'host', 'content-length', 'transfer-encoding', 'connection', 'keep-alive', 'te', 'trailer',
  'upgrade', 'expect', 'accept-encoding', 'http2-settings'
])
// 与浏览器相同，脚本不能设置，规则可以
const RULES_ONLY: Set<string> = new Set([
  'origin', 'referer', 'dnt', 'date', 'via', 'accept-charset', 'access-control-request-headers', 'access-control-request-method',
  'access-control-request-private-network', 'permissions-policy'
])
const KNOWN_CONDITIONS: Set<string> = new Set([
  'urlFilter', 'isUrlFilterCaseSensitive', 'resourceTypes', 'excludedResourceTypes', 'initiatorDomains',
  'excludedInitiatorDomains', 'domainType'
])
const REQUEST_TYPE = 'xmlhttprequest'
const PERMISSIONS = ['declarativeNetRequest', 'declarativeNetRequestWithHostAccess']
const MAX_FILES = 50
const SEPARATOR = /[^A-Za-z0-9_.%-]/

function isFields(value: Object | null | undefined): boolean {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function parse(text: string): Object | null | undefined {
  try {
    return JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.substring(1) : text) as Object | null
  } catch (error) {
    return undefined
  }
}

function has(list: Object | null | undefined, value: string): boolean {
  return Array.isArray(list) && (list as Object[]).indexOf(value) >= 0
}

function isAllowed(name: string, value: string): boolean {
  return NAME.test(name) && VALUE.test(value) && !FIXED.has(name) && !name.startsWith('proxy-')
}

// 扩展脚本给的请求头 → 可以发出的。桥可以不经过垫片直接调用，所以浏览器的限制在这里再做一次
export function sendableHeaders(given: string[][]): Header[] {
  return given.map((pair: string[]): Header => {
    const header: Header = { name: pair[0].toLowerCase(), value: pair[1] }
    return header
  }).filter((header: Header): boolean => isAllowed(header.name, header.value) && !RULES_ONLY.has(header.name) &&
    !header.name.startsWith('sec-'))
}

function changes(value: Object | null | undefined): HeaderChange[] | undefined {
  if (!Array.isArray(value)) {
    return undefined
  }
  const found: HeaderChange[] = []
  for (const item of value as Object[]) {
    const fields = isFields(item) ? item as Fields : undefined
    const name = fields?.['header']
    const operation = fields?.['operation']
    const text = fields?.['value']
    if (typeof name !== 'string' || (operation !== 'set' && operation !== 'remove')) {
      return undefined
    }
    const lower = (name as string).toLowerCase()
    if (operation === 'remove' ? isAllowed(lower, '') : typeof text === 'string' && isAllowed(lower, text as string)) {
      const change: HeaderChange = { name: lower, value: operation === 'remove' ? undefined : text as string }
      found.push(change)
    }
  }
  return found
}

// 只看条件里与网址无关的部分。扩展请求网站总是第三方，发起者是扩展 ID
function concerns(condition: Fields, id: string): boolean {
  const types = condition['resourceTypes']
  const domains = condition['initiatorDomains']
  return Object.keys(condition).every((key: string): boolean => KNOWN_CONDITIONS.has(key)) &&
    (types === undefined || has(types, REQUEST_TYPE)) && !has(condition['excludedResourceTypes'], REQUEST_TYPE) &&
    (domains === undefined || has(domains, id)) && !has(condition['excludedInitiatorDomains'], id) &&
    (condition['domainType'] === undefined || condition['domainType'] === 'thirdParty')
}

function headerRule(value: Object | null, id: string): HeaderRule | undefined {
  const fields = isFields(value) ? value as Fields : undefined
  const action = fields?.['action']
  const condition = fields?.['condition']
  if (!isFields(action) || !isFields(condition) || (action as Fields)['type'] !== 'modifyHeaders') {
    return undefined
  }
  const conditions = condition as Fields
  const filter = conditions['urlFilter'] === undefined ? '*' : conditions['urlFilter']
  const made = changes((action as Fields)['requestHeaders'])
  if (typeof filter !== 'string' || filter === '' || made === undefined || made.length === 0 || !concerns(conditions, id)) {
    return undefined
  }
  const priority = fields?.['priority']
  const rule: HeaderRule = {
    priority: typeof priority === 'number' ? priority as number : 1, filter: filter as string,
    isCaseSensitive: conditions['isUrlFilterCaseSensitive'] === true, changes: made
  }
  return rule
}

// 规则文件的内容 → 用于扩展 id 的代发请求的规则
export function parseHeaderRules(text: string, id: string): HeaderRule[] {
  const list = parse(text)
  const rules: HeaderRule[] = []
  if (Array.isArray(list)) {
    for (const item of list as Object[]) {
      const rule = headerRule(item, id)
      if (rule !== undefined) {
        rules.push(rule)
      }
    }
  }
  return rules
}

// manifest 里默认启用的规则文件，包内路径，还没有检查是否安全
export function ruleFiles(manifestJson: string): string[] {
  const manifest = parse(manifestJson)
  const fields = isFields(manifest) ? manifest as Fields : undefined
  const declared = fields?.['declarative_net_request']
  const resources = isFields(declared) ? (declared as Fields)['rule_resources'] : undefined
  if (!Array.isArray(resources) || !PERMISSIONS.some((name: string): boolean => has(fields?.['permissions'], name))) {
    return []
  }
  const paths: string[] = []
  for (const item of resources as Object[]) {
    const path = isFields(item) && (item as Fields)['enabled'] === true ? (item as Fields)['path'] : undefined
    if (typeof path === 'string') {
      paths.push((path as string).replace(/^\//, ''))
    }
  }
  return paths.filter((path: string, index: number): boolean => paths.indexOf(path) === index).slice(0, MAX_FILES)
}

function matchesAt(part: string, text: string, at: number): boolean {
  if (at < 0 || at + part.length > text.length) {
    return false
  }
  for (let index = 0; index < part.length; index++) {
    const letter = text[at + index]
    if (part[index] === '^' ? !SEPARATOR.test(letter) : part[index] !== letter) {
      return false
    }
  }
  return true
}

// 找不到时返回 -1
function findPart(part: string, text: string, from: number): number {
  for (let at = from; at + part.length <= text.length; at++) {
    if (matchesAt(part, text, at)) {
      return at
    }
  }
  return -1
}

// || 可以从主机名或它的任意上级域名开始
function hostStarts(url: string): number[] {
  const start = url.indexOf('://') + 3
  const starts = [start]
  for (let at = start; at < url.length && !/[\/?#]/.test(url[at]); at++) {
    if (url[at] === '.') {
      starts.push(at + 1)
    }
  }
  return starts
}

// 逐段向后找，不转成正则：写法由扩展决定，回溯可能非常慢
function matchesParts(parts: string[], text: string, start: number, isFixedStart: boolean, isFixedEnd: boolean): boolean {
  let next = start
  for (let index = 0; index < parts.length; index++) {
    const part = parts[index]
    const isLast = index === parts.length - 1
    let at = index === 0 && isFixedStart ? (matchesAt(part, text, next) ? next : -1) : findPart(part, text, next)
    if (isLast && isFixedEnd && at >= 0) {
      // text 末尾多一个分隔符，^ 可以用掉它
      const end = part.endsWith('^') && matchesAt(part, text, text.length - part.length) ? text.length : text.length - 1
      const tail = end - part.length
      at = tail >= next && matchesAt(part, text, tail) && (index > 0 || !isFixedStart || tail === next) ? tail : -1
    }
    if (at < 0) {
      return false
    }
    next = at + part.length
  }
  return true
}

// text：末尾多一个换行的地址，不区分大小写的规则要给小写的
function matchesFilter(rule: HeaderRule, text: string): boolean {
  let filter = rule.isCaseSensitive ? rule.filter : rule.filter.toLowerCase()
  const isDomain = filter.startsWith('||')
  const isStart = !isDomain && filter.startsWith('|')
  filter = filter.substring(isDomain ? 2 : isStart ? 1 : 0)
  const isEnd = filter.endsWith('|')
  const parts = (isEnd ? filter.slice(0, -1) : filter).split('*')
  const starts = isDomain ? hostStarts(text) : [0]
  return starts.some((start: number): boolean => matchesParts(parts, text, start, isDomain || isStart, isEnd))
}

// 优先级高的先决定，一个请求头只由一条规则改
export function applyHeaderRules(rules: HeaderRule[], url: string, headers: Header[]): Header[] {
  const text = url + '\n'
  const lower = url.toLowerCase() + '\n'
  const matched = rules.filter((rule: HeaderRule): boolean => matchesFilter(rule, rule.isCaseSensitive ? text : lower))
    .sort((one: HeaderRule, other: HeaderRule): number => other.priority - one.priority)
  const decided: Map<string, HeaderChange> = new Map()
  for (const rule of matched) {
    for (const change of rule.changes) {
      if (!decided.has(change.name)) {
        decided.set(change.name, change)
      }
    }
  }
  const kept = headers.filter((header: Header): boolean => !decided.has(header.name))
  decided.forEach((change: HeaderChange): void => {
    if (change.value !== undefined) {
      const header: Header = { name: change.name, value: change.value }
      kept.push(header)
    }
  })
  return kept
}
