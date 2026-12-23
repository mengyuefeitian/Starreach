// 与星枢令共享区的规则。只允许 import type（node 测试直接加载）。
import type { CredentialMeta, Matches } from './PasswordPolicy'
import type { Submitted } from './PasswordPrompt'
// ak_* 是星枢令的密码副本，sr_* 是星域写的待收录；星枢令的密码库是唯一主数据。
export const CONFIG_ALIAS: string = 'ak_config'
export const PENDING_PREFIX: string = 'sr_'
const COPY_PREFIX: string = 'ak_'

export interface SharedMeta {
  alias: string
  origin: string
  username: string
  stamp: string
  baseId: string
}

export interface SharedEntry {
  id: string
  origin: string
  username: string
  updatedAt: number
  pending: boolean
}

export interface SharedConfig {
  mode: string // 'face' | 'fingerprint' | 'lock'
  fallback: boolean
}

export interface DigestRef {
  id: string
  origin: string
  username: string
  // 记下摘要时密码只在这条待收录里；base 是当时副本的时间
  pending: string
  base: string
}

export type SharedPrompt = 'save' | 'update' | 'none'

export function parseSharedConfig(value: string): SharedConfig | null {
  const parts: RegExpMatchArray | null = value.match(/^(face|fingerprint|lock):([01])$/)
  return parts ? { mode: parts[1], fallback: parts[2] === '1' } : null
}

// 与星枢令 PwdShare.shareOrigin 规则一致：不一致的记录星枢令收不进去
export function shareOrigin(url: string): string {
  let s: string = url.trim().toLowerCase()
  if (s.length === 0) return ''
  let scheme: string = 'https'
  const at: number = s.indexOf('://')
  if (at >= 0) {
    scheme = s.substring(0, at)
    s = s.substring(at + 3)
  }
  if (scheme !== 'https' && scheme !== 'http') return ''
  s = s.split('/')[0].split('?')[0].split('#')[0]
  s = s.substring(s.lastIndexOf('@') + 1)
  const parts: RegExpMatchArray | null = s.match(/^([a-z0-9-]+(\.[a-z0-9-]+)+)\.?(:\d{1,5})?$/)
  if (!parts) return ''
  let port: string = parts[3] ?? ''
  if ((scheme === 'https' && port === ':443') || (scheme === 'http' && port === ':80')) port = ''
  return scheme + '://' + parts[1] + port
}

function account(origin: string, username: string): string {
  return origin + '\n' + username
}

// 可填充的条目：同一账号有多条待收录时取最新；不旧于副本的待收录盖住那条副本。
export function sharedEntries(metas: SharedMeta[]): SharedEntry[] {
  const all: SharedEntry[] = metas
    .filter((m: SharedMeta) => m.alias !== CONFIG_ALIAS && (m.alias.startsWith(COPY_PREFIX) || m.alias.startsWith(PENDING_PREFIX)))
    .map((m: SharedMeta): SharedEntry => {
      const entry: SharedEntry = {
        id: m.alias, origin: m.origin, username: m.username, updatedAt: Date.parse(m.stamp) || 0,
        pending: m.alias.startsWith(PENDING_PREFIX)
      }
      return entry
    })
  const newest: Map<string, SharedEntry> = new Map()
  all.filter((e: SharedEntry) => e.pending).forEach((e: SharedEntry) => {
    const old: SharedEntry | undefined = newest.get(account(e.origin, e.username))
    if (!old || old.updatedAt < e.updatedAt) newest.set(account(e.origin, e.username), e)
  })
  return all.filter((e: SharedEntry) => {
    const pending: SharedEntry | undefined = newest.get(account(e.origin, e.username))
    if (e.pending) return pending === e
    return !pending || pending.updatedAt < e.updatedAt
  })
}

// match 是本地库的匹配规则（只认 https）。http 记录换成 https 参与匹配，结果一律归入需确认。
export function sharedMatches(list: SharedEntry[], pageOrigin: string,
  match: (items: CredentialMeta[], origin: string) => Matches): Matches {
  const asCredential = (e: SharedEntry, origin: string): CredentialMeta => {
    const meta: CredentialMeta = { id: e.id, origin: origin, username: e.username, updatedAt: e.updatedAt }
    return meta
  }
  const secure: CredentialMeta[] = list.filter((e: SharedEntry) => e.origin.startsWith('https://'))
    .map((e: SharedEntry) => asCredential(e, e.origin))
  const found: Matches = match(secure, pageOrigin)
  const plain: SharedEntry[] = list.filter((e: SharedEntry) => e.origin.startsWith('http://'))
  const hits: Matches = match(plain.map((e: SharedEntry) =>
    asCredential(e, 'https://' + e.origin.substring('http://'.length))), pageOrigin)
  const ids: string[] = hits.exact.concat(hits.related).map((e: CredentialMeta) => e.id)
  const confirm: CredentialMeta[] = plain.filter((e: SharedEntry) => ids.indexOf(e.id) >= 0)
    .map((e: SharedEntry) => asCredential(e, e.origin))
  return { exact: found.exact, related: found.related.concat(confirm) }
}

// known：摘要与本次提交的密码相符的账号。共享密码不验证读不到，只能靠摘要判断“没变”。
export function decideShared(isPrivate: boolean, origin: string, submitted: Submitted, list: SharedEntry[],
  never: string[], known: string[]): SharedPrompt {
  if (isPrivate || shareOrigin(origin) !== origin || origin.length === 0 || never.indexOf(origin) >= 0) return 'none'
  const here: SharedEntry[] = list.filter((e: SharedEntry) => e.origin === origin)
  if (submitted.username.length === 0) {
    return here.some((e: SharedEntry) => known.indexOf(e.username) >= 0) ? 'none' : 'save'
  }
  if (!here.some((e: SharedEntry) => e.username === submitted.username)) return 'save'
  return known.indexOf(submitted.username) >= 0 ? 'none' : 'update'
}

export function copyAliases(metas: SharedMeta[]): string[] {
  return metas.map((m: SharedMeta) => m.alias)
    .filter((alias: string) => alias !== CONFIG_ALIAS && alias.startsWith(COPY_PREFIX))
}

export function configOf(metas: SharedMeta[]): SharedConfig | null {
  const config: SharedMeta | undefined = metas.find((m: SharedMeta) => m.alias === CONFIG_ALIAS)
  return config ? parseSharedConfig(config.username) : null
}

// 星枢令在配置记录里发布非会员剩余名额；没有这一项表示不限（会员或旧版星枢令）。
// 已有账号改密码不占名额；等待收录的新账号每个占一个。
export function quotaFull(metas: SharedMeta[], origin: string, username: string): boolean {
  const config: SharedMeta | undefined = metas.find((m: SharedMeta) => m.alias === CONFIG_ALIAS)
  const free: RegExpMatchArray | null = config ? config.stamp.match(/;(\d+)$/) : null
  if (!free) return false
  const records: SharedMeta[] = metas.filter((m: SharedMeta) => m.alias !== CONFIG_ALIAS)
  const key: string = account(origin, username)
  if (records.some((m: SharedMeta) => account(m.origin, m.username) === key)) return false
  const saved: Set<string> = new Set(records.filter((m: SharedMeta) => m.alias.startsWith(COPY_PREFIX))
    .map((m: SharedMeta) => account(m.origin, m.username)))
  const waiting: Set<string> = new Set(records.filter((m: SharedMeta) => m.alias.startsWith(PENDING_PREFIX))
    .map((m: SharedMeta) => account(m.origin, m.username)).filter((k: string) => !saved.has(k)))
  return waiting.size >= Number(free[1])
}

function newestCopy(metas: SharedMeta[], origin: string, username: string): SharedMeta | undefined {
  return metas.filter((m: SharedMeta) => m.alias !== CONFIG_ALIAS && m.alias.startsWith(COPY_PREFIX) &&
    m.origin === origin && m.username === username)
    .sort((a: SharedMeta, b: SharedMeta) => (Date.parse(b.stamp) || 0) - (Date.parse(a.stamp) || 0))[0]
}

export function copyStamp(metas: SharedMeta[], origin: string, username: string): string {
  const copy: SharedMeta | undefined = newestCopy(metas, origin, username)
  return copy ? `${Date.parse(copy.stamp) || 0}` : ''
}

export function baseIdFor(metas: SharedMeta[], origin: string, username: string): string {
  const copy: SharedMeta | undefined = newestCopy(metas, origin, username)
  return copy ? copy.alias.substring(COPY_PREFIX.length) : ''
}

export interface Binding {
  alias: string
  base: string
}

// 比对的是待收录时，摘要要绑定它，之后被丢弃才能作废
export function pendingBinding(id: string, metas: SharedMeta[], origin: string, username: string): Binding {
  const pending: boolean = id.startsWith(PENDING_PREFIX)
  const binding: Binding = { alias: pending ? id : '', base: pending ? copyStamp(metas, origin, username) : '' }
  return binding
}

export function stalePendings(metas: SharedMeta[], origin: string, username: string, keep: string): string[] {
  return metas.filter((m: SharedMeta) => m.alias !== keep && m.alias.startsWith(PENDING_PREFIX) &&
    m.origin === origin && m.username === username).map((m: SharedMeta) => m.alias)
}

// 账号没了，或者待收录没了而副本原样未动（被拒绝或撤销），摘要作废
export function staleDigests(digests: DigestRef[], list: SharedEntry[]): string[] {
  return digests.filter((d: DigestRef) => {
    const here: SharedEntry[] = list.filter((e: SharedEntry) => e.origin === d.origin && e.username === d.username)
    if (here.length === 0) return true
    if (d.pending.length === 0 || here.some((e: SharedEntry) => e.id === d.pending)) return false
    return !here.some((e: SharedEntry) => !e.pending && `${e.updatedAt}` !== d.base)
  }).map((d: DigestRef) => d.id)
}
