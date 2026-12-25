// CRX3 解析与验签。输入是不可信的下载内容：任何畸形数据都返回 undefined 或拒绝，不抛异常。

export interface CrxProof {
  algorithm: 'rsa' | 'ecdsa'
  publicKey: Uint8Array
  signature: Uint8Array
}

export interface CrxFile {
  proofs: CrxProof[]
  signedHeader: Uint8Array
  declaredId: string
  zipOffset: number
}

export interface CrxCrypto {
  sha256(data: Uint8Array): Promise<Uint8Array>
  verify(algorithm: string, publicKey: Uint8Array, parts: Uint8Array[], signature: Uint8Array): Promise<boolean>
}

// 文件头：'Cr24'、版本、头长度
const PREAMBLE_BYTES = 12
// 商店包的头只有几 KB，证明只有三个；上限用来限制恶意包消耗的内存和验签次数
const MAX_HEADER_BYTES = 262144
const MAX_PROOFS = 16
const MAX_VARINT_BYTES = 10
const ID_BYTES = 16
const FIELD_RSA = 2
const FIELD_ECDSA = 3
const FIELD_SIGNED_HEADER = 10000
const WIRE_VARINT = 0
const WIRE_FIXED64 = 1
const WIRE_BYTES = 2
const WIRE_FIXED32 = 5
const RSA_BITS: number[] = [1024, 2048, 3072, 4096]
// 4096 位公钥约 550 字节
const MAX_RSA_KEY_BYTES = 600
// AlgorithmIdentifier：rsaEncryption，参数为 NULL
const RSA_ALGORITHM: number[] = [0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00]
// P-256 未压缩公钥的固定开头，后面是 64 字节坐标
const P256_PREFIX: number[] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08,
  0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04]
const P256_KEY_BYTES = 91

interface ProtoField {
  number: number
  wire: number
  // 仅长度前缀字段有内容，其余为空
  value: Uint8Array
}

interface Varint {
  value: number
  next: number
}

function readUint32(data: Uint8Array, at: number): number {
  return data[at] + data[at + 1] * 256 + data[at + 2] * 65536 + data[at + 3] * 16777216
}

// 用乘法累加：32 位移位会静默溢出
function readVarint(data: Uint8Array, at: number): Varint | undefined {
  let value = 0
  let scale = 1
  for (let index = at; index < data.length && index < at + MAX_VARINT_BYTES; index++) {
    value += (data[index] % 128) * scale
    if (data[index] < 128) {
      const result: Varint = { value: value, next: index + 1 }
      return result
    }
    scale *= 128
  }
  return undefined
}

// 解析一层 protobuf。子消息用 subarray 表示，内层长度天然不能越过父消息。
function readFields(message: Uint8Array): ProtoField[] | undefined {
  const fields: ProtoField[] = []
  let pos = 0
  while (pos < message.length) {
    const tag = readVarint(message, pos)
    if (tag === undefined || tag.value > 0xffffffff || tag.value < 8) {
      return undefined
    }
    pos = tag.next
    const wire = tag.value % 8
    let size = 0
    let value = new Uint8Array(0)
    if (wire === WIRE_VARINT || wire === WIRE_BYTES) {
      const head = readVarint(message, pos)
      if (head === undefined) {
        return undefined
      }
      pos = head.next
      if (wire === WIRE_BYTES) {
        size = head.value
      }
    } else if (wire === WIRE_FIXED64) {
      size = 8
    } else if (wire === WIRE_FIXED32) {
      size = 4
    } else {
      return undefined
    }
    if (size > message.length - pos) {
      return undefined
    }
    if (wire === WIRE_BYTES) {
      value = message.subarray(pos, pos + size)
    }
    pos += size
    const field: ProtoField = { number: Math.floor(tag.value / 8), wire: wire, value: value }
    fields.push(field)
  }
  return fields
}

// 唯一且为长度前缀的字段；缺失、重复、类型不对或为空都算无效
function onlyBytes(fields: ProtoField[], number: number): Uint8Array | undefined {
  const found = fields.filter((field: ProtoField) => field.number === number)
  if (found.length !== 1 || found[0].wire !== WIRE_BYTES || found[0].value.length === 0) {
    return undefined
  }
  return found[0].value
}

function parseProof(algorithm: 'rsa' | 'ecdsa', message: Uint8Array): CrxProof | undefined {
  const fields = readFields(message)
  if (fields === undefined) {
    return undefined
  }
  const publicKey = onlyBytes(fields, 1)
  const signature = onlyBytes(fields, 2)
  if (publicKey === undefined || signature === undefined) {
    return undefined
  }
  const proof: CrxProof = { algorithm: algorithm, publicKey: publicKey.slice(), signature: signature.slice() }
  return proof
}

export function idFromKeyHash(sha256: Uint8Array): string {
  if (sha256.length < ID_BYTES) {
    return ''
  }
  const letters = 'abcdefghijklmnop'
  let id = ''
  for (let index = 0; index < ID_BYTES; index++) {
    id += letters.charAt(sha256[index] >> 4) + letters.charAt(sha256[index] & 15)
  }
  return id
}

export function parseCrx(bytes: Uint8Array): CrxFile | undefined {
  // 'Cr24'，版本 3
  if (bytes.length < PREAMBLE_BYTES || readUint32(bytes, 0) !== 0x34327243 || readUint32(bytes, 4) !== 3) {
    return undefined
  }
  const headerLength = readUint32(bytes, 8)
  if (headerLength > MAX_HEADER_BYTES || headerLength > bytes.length - PREAMBLE_BYTES) {
    return undefined
  }
  const zipOffset = PREAMBLE_BYTES + headerLength
  const header = readFields(bytes.subarray(PREAMBLE_BYTES, zipOffset))
  if (header === undefined) {
    return undefined
  }
  const proofs: CrxProof[] = []
  for (let index = 0; index < header.length; index++) {
    const field = header[index]
    if (field.number !== FIELD_RSA && field.number !== FIELD_ECDSA) {
      continue
    }
    if (field.wire !== WIRE_BYTES || proofs.length >= MAX_PROOFS) {
      return undefined
    }
    const proof = parseProof(field.number === FIELD_RSA ? 'rsa' : 'ecdsa', field.value)
    if (proof === undefined) {
      return undefined
    }
    proofs.push(proof)
  }
  const signedHeader = onlyBytes(header, FIELD_SIGNED_HEADER)
  if (signedHeader === undefined) {
    return undefined
  }
  const signedFields = readFields(signedHeader)
  if (signedFields === undefined) {
    return undefined
  }
  const id = onlyBytes(signedFields, 1)
  if (id === undefined || id.length !== ID_BYTES) {
    return undefined
  }
  const crx: CrxFile = {
    proofs: proofs, signedHeader: signedHeader.slice(), declaredId: idFromKeyHash(id), zipOffset: zipOffset
  }
  return crx
}

export function signedPrefix(signedHeader: Uint8Array): Uint8Array {
  const context = 'CRX3 SignedData\x00'
  const prefix = new Uint8Array(context.length + 4 + signedHeader.length)
  for (let index = 0; index < context.length; index++) {
    prefix[index] = context.charCodeAt(index)
  }
  let length = signedHeader.length
  for (let index = 0; index < 4; index++) {
    prefix[context.length + index] = length % 256
    length = Math.floor(length / 256)
  }
  prefix.set(signedHeader, context.length + 4)
  return prefix
}

// 是否有 RSA 公钥的哈希正好是这个扩展 ID
async function hasKeyFor(crx: CrxFile, wantedId: string, crypto: CrxCrypto): Promise<boolean> {
  for (let index = 0; index < crx.proofs.length; index++) {
    const proof = crx.proofs[index]
    if (proof.algorithm === 'rsa' && idFromKeyHash(await crypto.sha256(proof.publicKey)) === wantedId) {
      return true
    }
  }
  return false
}

interface DerValue {
  start: number
  end: number
}

// 读一个 DER 值，要求标签一致且正好到 end 为止（exact）或不越过 end
function derValue(data: Uint8Array, at: number, end: number, tag: number, exact: boolean): DerValue | undefined {
  if (end - at < 2 || data[at] !== tag) {
    return undefined
  }
  let length = data[at + 1]
  let start = at + 2
  if (length >= 128) {
    const count = length - 128
    if (count < 1 || count > 2 || end - start < count) {
      return undefined
    }
    length = 0
    for (let index = 0; index < count; index++) {
      length = length * 256 + data[start + index]
    }
    start += count
  }
  if (start + length > end || (exact && start + length !== end)) {
    return undefined
  }
  const value: DerValue = { start: start, end: start + length }
  return value
}

function hasBytes(data: Uint8Array, at: number, wanted: number[]): boolean {
  return data.length - at >= wanted.length &&
    wanted.every((value: number, index: number): boolean => data[at + index] === value)
}

// 模数的位数；不是普通 RSA 公钥（SubjectPublicKeyInfo）时返回 0
function rsaBits(key: Uint8Array): number {
  const outer = derValue(key, 0, key.length, 0x30, true)
  if (outer === undefined || !hasBytes(key, outer.start, RSA_ALGORITHM)) {
    return 0
  }
  const bits = derValue(key, outer.start + RSA_ALGORITHM.length, outer.end, 0x03, true)
  if (bits === undefined || key[bits.start] !== 0) {
    return 0
  }
  const pair = derValue(key, bits.start + 1, bits.end, 0x30, true)
  if (pair === undefined) {
    return 0
  }
  const modulus = derValue(key, pair.start, pair.end, 0x02, false)
  if (modulus === undefined || derValue(key, modulus.end, pair.end, 0x02, true) === undefined ||
    key[modulus.start] !== 0 || key[modulus.start + 1] < 128) {
    return 0
  }
  return (modulus.end - modulus.start - 1) * 8
}

// 系统加密库使用的密钥类型名，按公钥本身的内容判断；与声明的算法不符、过大或损坏时为空。
// 1024 位仍要接受：开发者密钥决定扩展 ID，早年发布的扩展换不了。
export function keyAlgorithm(algorithm: string, publicKey: Uint8Array): string {
  if (algorithm === 'ecdsa') {
    return publicKey.length === P256_KEY_BYTES && hasBytes(publicKey, 0, P256_PREFIX) ? 'ECC256' : ''
  }
  if (algorithm !== 'rsa' || publicKey.length > MAX_RSA_KEY_BYTES) {
    return ''
  }
  const bits = rsaBits(publicKey)
  return RSA_BITS.indexOf(bits) >= 0 ? 'RSA' + bits : ''
}

// 返回 '' 表示可信，'id' 表示不是所要的扩展，'signature' 表示签名不符
export async function verifyCrx(crx: CrxFile, bytes: Uint8Array, wantedId: string,
  crypto: CrxCrypto): Promise<string> {
  if (!/^[a-p]{32}$/.test(wantedId) || crx.declaredId !== wantedId) {
    return 'id'
  }
  try {
    if (!await hasKeyFor(crx, wantedId, crypto)) {
      return 'id'
    }
  } catch (error) {
    return 'id'
  }
  const parts: Uint8Array[] = [signedPrefix(crx.signedHeader), bytes.subarray(crx.zipOffset)]
  try {
    for (let index = 0; index < crx.proofs.length; index++) {
      const proof = crx.proofs[index]
      if (!await crypto.verify(proof.algorithm, proof.publicKey, parts, proof.signature)) {
        return 'signature'
      }
    }
  } catch (error) {
    return 'signature'
  }
  return ''
}
