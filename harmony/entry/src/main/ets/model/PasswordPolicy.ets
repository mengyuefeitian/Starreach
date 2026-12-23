// 本地密码库的来源与匹配规则。不写任何 import（node 测试直接加载）。
export type PasswordSaveMode = 'local' | 'system' | 'arcanekey'

export function parseSaveMode(raw: string): PasswordSaveMode {
  return raw === 'system' || raw === 'arcanekey' ? raw : 'local'
}

// https://主机[:端口]；其他协议或无法可靠解析的地址返回空串。
export function originOf(url: string): string {
  const match: RegExpMatchArray | null = url.match(/^https:\/\/([^\/?#\\]*)/i)
  if (!match) return ''
  const authority: string = match[1].substring(match[1].lastIndexOf('@') + 1).toLowerCase()
  const parts: RegExpMatchArray | null = authority.match(/^(\[[0-9a-f:.]+\]|[^\s:\[\]%]+?)\.?(?::(\d{1,5}))?$/)
  if (!parts) return ''
  const port: string = parts[2] && parts[2] !== '443' ? `:${parts[2]}` : ''
  return `https://${parts[1]}${port}`
}

// 只提示升级上来、且从未选过保存位置的用户
export function needsModeNotice(savedMode: string, notice: string, hasOldData: boolean): boolean {
  return savedMode === '' && notice === '' && hasOldData
}

// 发起填充时所在的页面；认证和选账号期间页面变了就作废。
export interface PageRef {
  tabId: number
  origin: string
  version: number
}

export function samePage(a: PageRef, b: PageRef): boolean {
  return a.tabId === b.tabId && a.origin === b.origin && a.version === b.version
}

export type AuthNext = 'ok' | 'pin' | 'canceled' | 'failed'

// userAuth 结果码：人脸或指纹用不了（类型不支持、信任级别不够、未录入）时改用锁屏密码
export function authNext(code: number): AuthNext {
  if (code === 12500000) return 'ok'
  if (code === 12500005 || code === 12500006 || code === 12500010) return 'pin'
  return code === 12500003 || code === 12500011 ? 'canceled' : 'failed'
}

export interface CredentialMeta {
  id: string
  origin: string
  username: string
  updatedAt: number
}

export interface Matches {
  exact: CredentialMeta[]
  related: CredentialMeta[]
}

// 与星枢令 DomainUtil.ets 的 MULTI_PART_SUFFIXES 一致：这些后缀下的不同注册者互不相关。
const MULTI_PART_SUFFIXES: string[] = [
  'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn',
  'co.uk', 'org.uk', 'gov.uk', 'ac.uk',
  'co.jp', 'or.jp', 'ne.jp', 'ac.jp', 'go.jp',
  'com.hk', 'org.hk', 'net.hk', 'edu.hk', 'gov.hk',
  'com.tw', 'org.tw', 'net.tw', 'edu.tw', 'gov.tw',
  'com.au', 'net.au', 'org.au', 'edu.au', 'gov.au',
  'com.br', 'net.br', 'org.br', 'gov.br',
  'co.kr', 'or.kr', 'go.kr', 'ac.kr',
  'com.sg', 'edu.sg', 'gov.sg', 'org.sg',
  'co.nz', 'org.nz', 'net.nz', 'govt.nz',
  'co.in', 'net.in', 'org.in', 'gov.in', 'ac.in',
  'com.mx', 'org.mx', 'gob.mx',
  'com.ar', 'com.co', 'com.pe', 'com.ve',
  'co.za', 'org.za', 'co.id', 'or.id', 'com.my', 'com.ph', 'com.vn', 'co.th', 'in.th',
  'com.tr', 'com.ua', 'com.ru', 'co.il', 'org.il', 'com.eg', 'com.sa', 'com.pk', 'com.bd', 'com.ng', 'co.ke',
  'github.io', 'gitlab.io', 'vercel.app', 'netlify.app', 'pages.dev', 'workers.dev', 'herokuapp.com',
  'web.app', 'firebaseapp.com', 'appspot.com', 'azurewebsites.net', 'cloudfront.net', 'blogspot.com',
  'wordpress.com', 'onrender.com', 'fly.dev', 'repl.co', 'glitch.me', 'surge.sh', 'myshopify.com', 'wixsite.com'
]

// 主域名；IP、单段主机名和带端口的来源返回空串（它们没有“相关子域名”）。
function siteOf(origin: string): string {
  const host: string = origin.substring('https://'.length)
  if (host.indexOf(':') >= 0 || /^[\d.]+$/.test(host)) return ''
  const labels: string[] = host.split('.')
  if (labels.length < 2) return ''
  const lastTwo: string = labels.slice(-2).join('.')
  if (MULTI_PART_SUFFIXES.indexOf(lastTwo) < 0) return lastTwo
  return labels.length < 3 ? '' : labels.slice(-3).join('.')
}

export function matchCredentials(list: CredentialMeta[], pageOrigin: string): Matches {
  if (pageOrigin.length === 0) return { exact: [], related: [] }
  const site: string = siteOf(pageOrigin)
  return {
    exact: list.filter((item: CredentialMeta) => item.origin === pageOrigin),
    related: list.filter((item: CredentialMeta) =>
      item.origin !== pageOrigin && site.length > 0 && siteOf(item.origin) === site)
  }
}

// 网页里登录框的位置，以可视区域宽度为单位
export interface Field {
  left: number
  top: number
  width: number
  height: number
}

export interface Area {
  x: number
  y: number
  width: number
  height: number
}

export interface Size {
  width: number
  height: number
}

export interface Point {
  x: number
  y: number
}

const BUTTON_GAP: number = 4

export function parseField(left: number, top: number, width: number, height: number): Field | undefined {
  if (![left, top, width, height].every((value: number): boolean => Number.isFinite(value)) || width <= 0 || height <= 0) {
    return undefined
  }
  const field: Field = { left: left, top: top, width: width, height: height }
  return field
}

// 按钮靠输入框右侧放在上方，上方放不下就放下方；输入框滚出网页区域时不显示
export function anchorButton(field: Field, area: Area, button: Size): Point | undefined {
  const top: number = area.y + field.top * area.width
  const height: number = field.height * area.width
  if (top + height < area.y || top > area.y + area.height) {
    return undefined
  }
  const right: number = area.x + (field.left + field.width) * area.width
  const x: number = Math.max(area.x, Math.min(right - button.width, area.x + area.width - button.width))
  const above: number = top - button.height - BUTTON_GAP
  // 网页能伪造输入框尺寸，按钮不许离开网页区域
  const y: number = Math.min(above >= area.y ? above : top + height + BUTTON_GAP, area.y + area.height - button.height)
  const point: Point = { x: Math.round(x), y: Math.round(y) }
  return point
}
