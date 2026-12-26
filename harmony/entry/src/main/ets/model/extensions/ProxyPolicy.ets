// 代发请求能去哪里。只放行已安装 manifest 的 host_permissions 覆盖的 http、https 地址，本机和内网一律拒绝：
// 恶意网页可能冒充页面脚本让扩展后台代发任意地址（见 Bridge.ets）。认不出的写法都按不允许处理。
//
// 域名要由调用方先解析，每个结果都交给 privateAddress，再只连接检查过的地址（见 FetchPlatform.ets）。
//
// 已知限制：
// - 不看 198.18.0.0/15：不少 VPN 应用给所有域名返回这一段的虚拟地址，拦了就全都不能用。
// - 用公网 IPv6 地址访问本机或同一局域网的设备，从地址上分辨不出来。
// - 过长的地址、Fetch 标准禁止的端口（邮件、SSH 等其他服务的）也不允许，与写法不对的一样算 'scheme'。

export type ProxyProblem = '' | 'scheme' | 'permission' | 'private'

export interface ProxyTarget {
  scheme: string
  // 小写，不带末尾的点。IPv4 为四段十进制，IPv6 带方括号
  host: string
  port: number
  isAddress: boolean
  // 规范化之后的完整地址，不含 #，主机由解析结果重新写出。实际连接用它，和检查的是同一个
  url: string
}

const WEB_URL = /^(https?):\/\/(\[[0-9a-f:.]+\]|(?:[a-z0-9_-]+\.)*[a-z0-9_-]+\.?)(?::(\d{1,5}))?([\/?][^#]*)?(?:#.*)?$/i
const UNSAFE = /[\\\x00-\x20\x7F-\uFFFF]/
const MAX_PORT = 65535
// 改头规则要在界面线程上逐条查找整个地址
const MAX_URL = 64 * 1024
// https://fetch.spec.whatwg.org/#port-blocking
const BLOCKED_PORTS: Set<number> = new Set([
  0, 1, 7, 9, 11, 13, 15, 17, 19, 20, 21, 22, 23, 25, 37, 42, 43, 53, 69, 77, 79, 87, 95, 101, 102, 103, 104, 109, 110, 111, 113,
  115, 117, 119, 123, 135, 137, 139, 143, 161, 179, 389, 427, 465, 512, 513, 514, 515, 526, 530, 531, 532, 540, 548, 554, 556,
  563, 587, 601, 636, 989, 990, 993, 995, 1719, 1720, 1723, 2049, 3659, 4045, 4190, 5060, 5061, 6000, 6566, 6665, 6666, 6667,
  6668, 6669, 6679, 6697, 10080
])
// IPv6 地址末尾的 IPv4 只认标准写法：010 有的程序当八进制，有的当十进制，猜错就会放过内网地址
const TAIL = /^(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?!$)|$)){4}$/
const NUMBER = /^(?:0x[0-9a-f]*|\d+)$/i
const GROUPS = 8

function numberPart(text: string): number {
  if (/^0x[0-9a-f]*$/i.test(text)) {
    return text.length === 2 ? 0 : parseInt(text.substring(2), 16)
  }
  if (/^0[0-7]+$/.test(text)) {
    return parseInt(text, 8)
  }
  return /^(?:0|[1-9]\d*)$/.test(text) ? parseInt(text, 10) : NaN
}

// 浏览器和系统都认十进制、八进制、十六进制和不足四段的写法，返回整个地址的数值，写错时为 NaN
function ipv4(text: string): number {
  const parts = text.split('.')
  if (parts.length > 4) {
    return NaN
  }
  let value = 0
  for (let index = 0; index < parts.length; index++) {
    const part = numberPart(parts[index])
    const isLast = index === parts.length - 1
    // 最后一段填满剩下的字节
    const limit = isLast ? Math.pow(256, 5 - parts.length) : 256
    if (Number.isNaN(part) || part >= limit) {
      return NaN
    }
    value += isLast ? part : part * Math.pow(256, 3 - index)
  }
  return value
}

function ipv4Text(value: number): string {
  return [16777216, 65536, 256, 1].map((unit: number): string => String(Math.floor(value / unit) % 256)).join('.')
}

// 写错时返回 undefined
function ipv6(text: string): number[] | undefined {
  const halves = text.split('::')
  if (halves.length > 2) {
    return undefined
  }
  const lists: number[][] = []
  for (let half = 0; half < halves.length; half++) {
    const groups: number[] = []
    const parts = halves[half] === '' ? [] : halves[half].split(':')
    for (let index = 0; index < parts.length; index++) {
      const isTail = half === halves.length - 1 && index === parts.length - 1
      if (isTail && TAIL.test(parts[index])) {
        const value = ipv4(parts[index])
        groups.push(Math.floor(value / 65536), value % 65536)
      } else if (/^[0-9a-f]{1,4}$/i.test(parts[index])) {
        groups.push(parseInt(parts[index], 16))
      } else {
        return undefined
      }
    }
    lists.push(groups)
  }
  if (lists.length === 1) {
    return lists[0].length === GROUPS ? lists[0] : undefined
  }
  const missing = GROUPS - lists[0].length - lists[1].length
  return missing < 1 ? undefined : lists[0].concat(new Array<number>(missing).fill(0), lists[1])
}

// 按 RFC 5952 写出，最长的一段 0 写成 ::
function ipv6Text(groups: number[]): string {
  let start = 0
  let length = 1
  for (let from = 0; from < GROUPS; from++) {
    let end = from
    while (end < GROUPS && groups[end] === 0) {
      end++
    }
    if (end - from > length) {
      start = from
      length = end - from
    }
  }
  const text = groups.map((group: number): string => group.toString(16))
  return length === 1 ? text.join(':') : text.slice(0, start).join(':') + '::' + text.slice(start + length).join(':')
}

function privateIpv4(value: number): boolean {
  const first = Math.floor(value / 16777216)
  const second = Math.floor(value / 65536) % 256
  const third = Math.floor(value / 256) % 256
  return first === 0 || first === 10 || first === 127 || first >= 224 ||
    (first === 100 && second >= 64 && second < 128) || (first === 169 && second === 254) ||
    (first === 172 && second >= 16 && second < 32) || (first === 192 && second === 168) ||
    (first === 192 && second === 0 && third === 0)
}

function privateIpv6(groups: number[]): boolean {
  const first = groups[0]
  const tail = groups[6] * 65536 + groups[7]
  const isZero = (from: number, to: number): boolean => groups.slice(from, to).every((group: number): boolean => group === 0)
  // ::ffff:a.b.c.d 和 64:ff9b::a.b.c.d（纯 IPv6 网络用它访问 IPv4 网站），要看里面的地址
  if ((isZero(0, 5) && groups[5] === 0xFFFF) || (first === 0x64 && groups[1] === 0xFF9B && isZero(2, 6))) {
    return privateIpv4(tail)
  }
  if (first === 0x2002) {
    return privateIpv4(groups[1] * 65536 + groups[2])
  }
  // 公网地址都在 2000::/3 里，其中 2001::/32 是 Teredo，里面也藏着 IPv4 地址
  return first < 0x2000 || first >= 0x4000 || (first === 0x2001 && groups[1] === 0)
}

// 本机、私网、链路本地、组播、运营商内网和保留地址。不是 IP 地址时也返回 true
export function privateAddress(ip: string): boolean {
  const text = ip.startsWith('[') && ip.endsWith(']') ? ip.slice(1, -1) : ip
  if (text.includes(':')) {
    const groups = ipv6(text)
    return groups === undefined || privateIpv6(groups)
  }
  const value = ipv4(text.endsWith('.') ? text.slice(0, -1) : text)
  return Number.isNaN(value) || privateIpv4(value)
}

// 不是可以代发的写法时返回 undefined
export function proxyTarget(url: string): ProxyTarget | undefined {
  const found = url.length > MAX_URL || UNSAFE.test(url) ? null : WEB_URL.exec(url)
  if (found === null) {
    return undefined
  }
  const scheme = found[1].toLowerCase()
  const usual = scheme === 'https' ? 443 : 80
  const port = found[3] === undefined ? usual : Number(found[3])
  let host = found[2].toLowerCase()
  host = host.endsWith('.') ? host.slice(0, -1) : host
  let isAddress = host.startsWith('[')
  if (isAddress) {
    const groups = ipv6(host.slice(1, -1))
    if (groups === undefined) {
      return undefined
    }
    host = '[' + ipv6Text(groups) + ']'
  }
  // 最后一段是数字的都是 IPv4 地址，不会是域名
  if (!isAddress && NUMBER.test(host.substring(host.lastIndexOf('.') + 1))) {
    const value = ipv4(host)
    if (Number.isNaN(value)) {
      return undefined
    }
    host = ipv4Text(value)
    isAddress = true
  }
  if (port > MAX_PORT || BLOCKED_PORTS.has(port)) {
    return undefined
  }
  const path = found[4] ?? '/'
  const target: ProxyTarget = {
    scheme: scheme, host: host, port: port, isAddress: isAddress,
    url: scheme + '://' + host + (port === usual ? '' : ':' + port) + (path.startsWith('/') ? path : '/' + path)
  }
  return target
}

// 与 Chrome 相同，host_permissions 里的路径不起作用
function withoutPath(pattern: string): string {
  const slash = pattern.indexOf('/', pattern.indexOf('://') + 3)
  return pattern.includes('://') && slash >= 0 ? pattern.substring(0, slash) + '/*' : pattern
}

// matches 为 MatchPattern.matchesPattern。结果为空时，域名还要解析后再查 privateAddress
export function proxyProblem(url: string, hostPermissions: string[],
  matches: (pattern: string, url: string) => boolean): ProxyProblem {
  const target = proxyTarget(url)
  if (target === undefined) {
    return 'scheme'
  }
  if (target.isAddress ? privateAddress(target.host) : target.host === 'localhost' || target.host.endsWith('.localhost')) {
    return 'private'
  }
  const site = target.scheme + '://' + target.host + ':' + target.port + '/'
  return hostPermissions.some((pattern: string): boolean => matches(withoutPath(pattern), site)) ? '' : 'permission'
}

// 只认已安装的 manifest 里的 host_permissions。登记表的 info.hosts 混有 content_scripts.matches，不能用
export function hostPermissions(manifestJson: string): string[] {
  try {
    const text = manifestJson.charCodeAt(0) === 0xFEFF ? manifestJson.substring(1) : manifestJson
    const manifest = JSON.parse(text) as Record<string, Object> | null
    const hosts: Object | undefined = manifest?.['host_permissions']
    return Array.isArray(hosts) ?
      (hosts as Object[]).filter((host: Object): boolean => typeof host === 'string') as string[] : []
  } catch (error) {
    return []
  }
}

// from 是已经检查过的地址。结果可能仍不允许，要重新用 proxyProblem 检查
export function resolveRedirect(from: string, location: string): string {
  // 网站常直接写空格和中文；\ 留着，检查时会被拒绝
  let to = ''
  try {
    to = location.trim().replace(/[^\x21-\x7E]+/g, (part: string): string => encodeURIComponent(part))
  } catch (error) {
    return ''
  }
  const hash = to.indexOf('#')
  to = hash < 0 ? to : to.substring(0, hash)
  if (/^[a-z][a-z0-9+.-]*:/i.test(to)) {
    return to
  }
  const found = /^(https?:)(\/\/[^\/?#]*)([^?#]*)(\?[^#]*)?/i.exec(from)
  if (found === null) {
    return ''
  }
  const path = found[3] === '' ? '/' : found[3]
  if (to.startsWith('//')) {
    return found[1] + to
  }
  if (to.startsWith('/')) {
    return found[1] + found[2] + to
  }
  if (to === '' || to.startsWith('?')) {
    return found[1] + found[2] + path + (to === '' ? found[4] ?? '' : to)
  }
  return found[1] + found[2] + path.substring(0, path.lastIndexOf('/') + 1) + to
}
