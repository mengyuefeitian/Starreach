// 本地密码库：系统关键资产存储（Asset Store）。敏感数据与属性均由系统加密，卸载应用即清除。
// 任何读取失败都抛错，调用方不得当作“没有密码”。
import { asset } from '@kit.AssetStoreKit'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { CredentialMeta } from './PasswordPolicy'
import { Submitted } from './PasswordPrompt'

// 共享密码的本机摘要与本地密码存在同一处，列密码时要跳过（前缀同 SharedVault.DIGEST_PREFIX）
const DIGEST_PREFIX: string = 'digest_'

// 带敏感数据的批量查询与属性加密查询单次最多 40 条
const PAGE: number = 40

function bytes(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text)
}

function text(value: asset.Value | undefined): string {
  return value instanceof Uint8Array ?
    util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(value) : ''
}

function baseQuery(): asset.AssetMap {
  const query: asset.AssetMap = new Map()
  query.set(asset.Tag.REQUIRE_ATTR_ENCRYPTED, true)
  return query
}

function byId(id: string): asset.AssetMap {
  const query: asset.AssetMap = baseQuery()
  query.set(asset.Tag.ALIAS, bytes(id))
  return query
}

async function queryOrEmpty(query: asset.AssetMap): Promise<asset.AssetMap[]> {
  try {
    return await asset.query(query)
  } catch (error) {
    if ((error as BusinessError).code === asset.ErrorCode.NOT_FOUND) return []
    throw error as Error
  }
}

export async function listCredentials(): Promise<CredentialMeta[]> {
  const found: CredentialMeta[] = []
  // 分页按原始条数计算，过滤掉的也占位置
  let offset: number = 0
  while (true) {
    const query: asset.AssetMap = baseQuery()
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES)
    query.set(asset.Tag.RETURN_LIMIT, PAGE)
    query.set(asset.Tag.RETURN_OFFSET, offset)
    query.set(asset.Tag.RETURN_ORDERED_BY, asset.Tag.DATA_LABEL_NORMAL_1)
    const page: asset.AssetMap[] = await queryOrEmpty(query)
    offset += page.length
    page.filter((item: asset.AssetMap) => !text(item.get(asset.Tag.ALIAS)).startsWith(DIGEST_PREFIX))
      .forEach((item: asset.AssetMap) => {
      found.push({
        id: text(item.get(asset.Tag.ALIAS)),
        origin: text(item.get(asset.Tag.DATA_LABEL_NORMAL_1)),
        username: text(item.get(asset.Tag.DATA_LABEL_NORMAL_2)),
        updatedAt: Number(text(item.get(asset.Tag.DATA_LABEL_NORMAL_3)))
      })
    })
    if (page.length < PAGE) return found
  }
}

export async function readSecret(id: string): Promise<Submitted> {
  const query: asset.AssetMap = byId(id)
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
  const found: asset.AssetMap[] = await asset.query(query)
  return JSON.parse(text(found[0].get(asset.Tag.SECRET))) as Submitted
}

// 写操作排成一队：先查后写的两步之间不能插进另一次写入
let tail: Promise<void> = Promise.resolve()

function enqueue<T>(task: () => Promise<T>): Promise<T> {
  const result: Promise<T> = tail.then(task)
  tail = result.then(() => {}, () => {})
  return result
}

// id 为空表示新条目
async function putCredential(id: string, origin: string, submitted: Submitted): Promise<void> {
  const attributes: asset.AssetMap = new Map()
  attributes.set(asset.Tag.SECRET, bytes(JSON.stringify(submitted)))
  attributes.set(asset.Tag.DATA_LABEL_NORMAL_2, bytes(submitted.username))
  attributes.set(asset.Tag.DATA_LABEL_NORMAL_3, bytes(`${Date.now()}`))
  if (id.length > 0) {
    await asset.update(byId(id), attributes)
    return
  }
  attributes.set(asset.Tag.ALIAS, bytes(util.generateRandomUUID()))
  attributes.set(asset.Tag.DATA_LABEL_NORMAL_1, bytes(origin))
  attributes.set(asset.Tag.REQUIRE_ATTR_ENCRYPTED, true)
  await asset.add(attributes)
}

// 同一来源同一账号只保留一条
async function findAccount(origin: string, username: string): Promise<CredentialMeta | undefined> {
  return (await listCredentials())
    .find((item: CredentialMeta) => item.origin === origin && item.username === username)
}

export function saveCredential(origin: string, submitted: Submitted): Promise<void> {
  return enqueue<void>(async (): Promise<void> => {
    const existing: CredentialMeta | undefined = await findAccount(origin, submitted.username)
    await putCredential(existing ? existing.id : '', origin, submitted)
  })
}

// 编辑已有条目；账号改成同网址下另一条时返回 false，不写入
export function updateCredential(id: string, origin: string, submitted: Submitted): Promise<boolean> {
  return enqueue<boolean>(async (): Promise<boolean> => {
    const same: CredentialMeta[] = (await listCredentials())
      .filter((item: CredentialMeta) => item.origin === origin && item.username === submitted.username)
    // 只拦“改成别人的账号名”；原本就重名的条目仍可改密码
    if (same.length > 0 && !same.some((item: CredentialMeta) => item.id === id)) return false
    await putCredential(id, origin, submitted)
    return true
  })
}

export async function removeCredential(id: string): Promise<void> {
  await asset.remove(byId(id))
}
