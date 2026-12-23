// 与星枢令共享区（群组关键资产）的系统调用，以及本机的“已知密码”摘要。规则见 SharedPolicy.ets。
// 任何读取失败都抛错，调用方不得当作“没有数据”。
import { asset } from '@kit.AssetStoreKit'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import {
  baseIdFor, Binding, configOf, copyStamp, DigestRef, PENDING_PREFIX, pendingBinding, quotaFull, SharedConfig, SharedEntry,
  sharedEntries, SharedMeta, stalePendings
} from './SharedPolicy'
import { Submitted } from './PasswordPrompt'
import { authorizeShared, SharedAuth } from './PasswordAuth'

// 与两个应用 app.json5 的 assetAccessGroups 一致
const GROUP: string = 'starreach_arcanekey_vault'
const PAGE: number = 40
// 本机摘要条目的别名前缀；本地密码列表要过滤掉它们
export const DIGEST_PREFIX: string = 'digest_'

export class SaveResult {
  outcome: string = 'failed' // 'saved' | 'same' | 'full' | 'canceled' | 'failed'
  alias: string = '' // 新写的待收录
  base: string = '' // 写入时副本的时间
}

function saveResult(outcome: string): SaveResult {
  const result: SaveResult = new SaveResult()
  result.outcome = outcome
  return result
}

export class SharedRead {
  status: string = 'failed' // 'ok' | 'canceled' | 'failed'
  secret: Submitted | undefined = undefined
}

function bytes(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text)
}

function text(value: asset.Value | undefined): string {
  return value instanceof Uint8Array ?
    util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(value) : ''
}

function groupQuery(): asset.AssetMap {
  const query: asset.AssetMap = new Map()
  query.set(asset.Tag.GROUP_ID, bytes(GROUP))
  query.set(asset.Tag.REQUIRE_ATTR_ENCRYPTED, true)
  return query
}

function byAlias(alias: string): asset.AssetMap {
  const query: asset.AssetMap = groupQuery()
  query.set(asset.Tag.ALIAS, bytes(alias))
  return query
}

async function pages(base: () => asset.AssetMap): Promise<asset.AssetMap[]> {
  const found: asset.AssetMap[] = []
  while (true) {
    const query: asset.AssetMap = base()
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES)
    query.set(asset.Tag.RETURN_LIMIT, PAGE)
    query.set(asset.Tag.RETURN_OFFSET, found.length)
    query.set(asset.Tag.RETURN_ORDERED_BY, asset.Tag.DATA_LABEL_NORMAL_1)
    let page: asset.AssetMap[] = []
    try {
      page = await asset.query(query)
    } catch (error) {
      if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw error as Error
    }
    page.forEach((item: asset.AssetMap) => {
      found.push(item)
    })
    if (page.length < PAGE) return found
  }
}

export async function listShared(): Promise<SharedMeta[]> {
  return (await pages(groupQuery)).map((item: asset.AssetMap): SharedMeta => {
    const meta: SharedMeta = {
      alias: text(item.get(asset.Tag.ALIAS)), origin: text(item.get(asset.Tag.DATA_LABEL_NORMAL_1)),
      username: text(item.get(asset.Tag.DATA_LABEL_NORMAL_2)), stamp: text(item.get(asset.Tag.DATA_LABEL_NORMAL_3)),
      baseId: text(item.get(asset.Tag.DATA_LABEL_NORMAL_4))
    }
    return meta
  })
}

// null：星枢令没有开启共享（或还没打开过新版星枢令）
export async function readSharedConfig(): Promise<SharedConfig | null> {
  return configOf(await listShared())
}

// 验证一次并读出这一条；验证期间不做别的
export async function readShared(alias: string, config: SharedConfig): Promise<SharedRead> {
  const result: SharedRead = new SharedRead()
  const pre: asset.AssetMap = byAlias(alias)
  pre.set(asset.Tag.AUTH_VALIDITY_PERIOD, 60)
  const challenge: Uint8Array = await asset.preQuery(pre)
  try {
    const auth: SharedAuth = await authorizeShared(challenge, config)
    result.status = auth.status
    if (auth.status !== 'ok' || !auth.token) return result
    const query: asset.AssetMap = byAlias(alias)
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
    query.set(asset.Tag.AUTH_CHALLENGE, challenge)
    query.set(asset.Tag.AUTH_TOKEN, auth.token)
    const found: asset.AssetMap[] = await asset.query(query)
    result.secret = JSON.parse(text(found[0].get(asset.Tag.SECRET))) as Submitted
    return result
  } finally {
    const handle: asset.AssetMap = new Map()
    handle.set(asset.Tag.AUTH_CHALLENGE, challenge)
    handle.set(asset.Tag.GROUP_ID, bytes(GROUP))
    try {
      await asset.postQuery(handle)
    } catch (error) {
      console.error('shared postQuery failed')
    }
  }
}

export async function removeShared(alias: string): Promise<void> {
  try {
    await asset.remove(byAlias(alias))
  } catch (error) {
    if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw error as Error
  }
}

// 写一条待收录。系统不对写入做验证，这里先确认是机主；已有相同密码时不写。
export async function savePending(config: SharedConfig, origin: string, submitted: Submitted): Promise<SaveResult> {
  const metas: SharedMeta[] = await listShared()
  // 额度已满时不必让用户先验证身份
  if (quotaFull(metas, origin, submitted.username)) return saveResult('full')
  const existing: SharedEntry | undefined = sharedEntries(metas)
    .filter((e: SharedEntry) => e.origin === origin && e.username === submitted.username)
    .sort((a: SharedEntry, b: SharedEntry) => b.updatedAt - a.updatedAt)[0]
  if (existing) {
    const read: SharedRead = await readShared(existing.id, config)
    if (read.status !== 'ok') return saveResult(read.status === 'canceled' ? 'canceled' : 'failed')
    if (read.secret?.password === submitted.password) {
      const same: SaveResult = saveResult('same')
      const binding: Binding = pendingBinding(existing.id, metas, origin, submitted.username)
      same.alias = binding.alias
      same.base = binding.base
      return same
    }
  } else {
    const auth: SharedAuth = await authorizeShared(cryptoFramework.createRandom().generateRandomSync(32).data, config)
    if (auth.status !== 'ok') return saveResult(auth.status === 'canceled' ? 'canceled' : 'failed')
  }
  // 别名一次性使用：星枢令按别名删除
  const alias: string = PENDING_PREFIX + util.generateRandomUUID()
  const map: asset.AssetMap = byAlias(alias)
  map.set(asset.Tag.SECRET, bytes(JSON.stringify(submitted)))
  map.set(asset.Tag.DATA_LABEL_NORMAL_1, bytes(origin))
  // 附属属性不能是空串
  if (submitted.username.length > 0) map.set(asset.Tag.DATA_LABEL_NORMAL_2, bytes(submitted.username))
  map.set(asset.Tag.DATA_LABEL_NORMAL_3, bytes(new Date().toISOString()))
  const baseId: string = baseIdFor(metas, origin, submitted.username)
  if (baseId.length > 0) map.set(asset.Tag.DATA_LABEL_NORMAL_4, bytes(baseId))
  map.set(asset.Tag.AUTH_TYPE, asset.AuthType.ANY)
  await asset.add(map)
  for (const old of stalePendings(metas, origin, submitted.username, alias)) {
    try {
      await removeShared(old)
    } catch (error) {
      console.error('stale pending not removed')
    }
  }
  const result: SaveResult = saveResult('saved')
  result.alias = alias
  result.base = copyStamp(metas, origin, submitted.username)
  return result
}

// ── 本机摘要：记住“这个账号的密码我见过”，用于不验证就判断提交的密码有没有变 ──
class Digest {
  salt: string = ''
  hash: string = ''
}

export class StoredDigest implements DigestRef {
  id: string = ''
  origin: string = ''
  username: string = ''
  pending: string = ''
  base: string = ''
}

// 网页一次登录可能报两次提交：摘要的读和改排成一队
let tail: Promise<void> = Promise.resolve()

export function serialized<T>(task: () => Promise<T>): Promise<T> {
  const result: Promise<T> = tail.then(task)
  tail = result.then(() => {}, () => {})
  return result
}

function localQuery(): asset.AssetMap {
  const query: asset.AssetMap = new Map()
  query.set(asset.Tag.REQUIRE_ATTR_ENCRYPTED, true)
  return query
}

function sha256(value: string): string {
  const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256')
  md.updateSync({ data: bytes(value) })
  return new util.Base64Helper().encodeToStringSync(md.digestSync().data)
}

export async function listDigests(): Promise<StoredDigest[]> {
  return (await pages(localQuery))
    .map((item: asset.AssetMap): StoredDigest => {
      const digest: StoredDigest = new StoredDigest()
      digest.id = text(item.get(asset.Tag.ALIAS))
      digest.origin = text(item.get(asset.Tag.DATA_LABEL_NORMAL_1))
      digest.username = text(item.get(asset.Tag.DATA_LABEL_NORMAL_2))
      digest.pending = text(item.get(asset.Tag.DATA_LABEL_NORMAL_3))
      digest.base = text(item.get(asset.Tag.DATA_LABEL_NORMAL_4))
      return digest
    })
    .filter((d: StoredDigest) => d.id.startsWith(DIGEST_PREFIX))
}

// 摘要与这个密码相符的账号
export async function matchingAccounts(origin: string, password: string): Promise<string[]> {
  const found: string[] = []
  for (const item of await listDigests()) {
    if (item.origin !== origin) continue
    const query: asset.AssetMap = localQuery()
    query.set(asset.Tag.ALIAS, bytes(item.id))
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
    const full: asset.AssetMap[] = await asset.query(query)
    const digest: Digest = JSON.parse(text(full[0].get(asset.Tag.SECRET))) as Digest
    if (sha256(digest.salt + '\n' + password) === digest.hash) found.push(item.username)
  }
  return found
}

export async function removeDigests(ids: string[]): Promise<void> {
  for (const id of ids) {
    const query: asset.AssetMap = localQuery()
    query.set(asset.Tag.ALIAS, bytes(id))
    try {
      await asset.remove(query)
    } catch (error) {
      if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw error as Error
    }
  }
}

export async function rememberDigest(origin: string, username: string, password: string, pending: string,
  base: string): Promise<void> {
  const old: string[] = (await listDigests())
    .filter((d: StoredDigest) => d.origin === origin && d.username === username).map((d: StoredDigest) => d.id)
  const digest: Digest = new Digest()
  digest.salt = util.generateRandomUUID()
  digest.hash = sha256(digest.salt + '\n' + password)
  const map: asset.AssetMap = localQuery()
  map.set(asset.Tag.ALIAS, bytes(DIGEST_PREFIX + util.generateRandomUUID()))
  map.set(asset.Tag.SECRET, bytes(JSON.stringify(digest)))
  map.set(asset.Tag.DATA_LABEL_NORMAL_1, bytes(origin))
  if (username.length > 0) map.set(asset.Tag.DATA_LABEL_NORMAL_2, bytes(username))
  if (pending.length > 0) map.set(asset.Tag.DATA_LABEL_NORMAL_3, bytes(pending))
  if (base.length > 0) map.set(asset.Tag.DATA_LABEL_NORMAL_4, bytes(base))
  await asset.add(map)
  await removeDigests(old)
}
