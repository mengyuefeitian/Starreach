// 解压前检查 ZIP 目录。输入不可信，而解压由系统 zlib 自行读取压缩包，
// 所以凡是这里看不到、对不上的内容一律拒绝：任何畸形数据返回 undefined，不抛异常。

export interface ZipEntry {
  name: string
  size: number
  unixMode: number
}

interface Directory {
  count: number
  start: number
  end: number
}

// 一个条目在文件里的位置和应有的值
interface CentralRecord {
  name: Uint8Array
  flags: number
  method: number
  crc: number
  compressed: number
  size: number
  offset: number
  unixMode: number
  next: number
}

const END_SIGNATURE = 0x06054b50
const CENTRAL_SIGNATURE = 0x02014b50
const LOCAL_SIGNATURE = 0x04034b50
const DESCRIPTOR_SIGNATURE = 0x08074b50
const ZIP64_LOCATOR_SIGNATURE = 0x07064b50
const END_BYTES = 22
const CENTRAL_BYTES = 46
const LOCAL_BYTES = 30
const DESCRIPTOR_BYTES = 12
const MAX_COMMENT_BYTES = 65535
// ZIP64 定位记录紧挨在结束记录前面
const ZIP64_LOCATOR_BYTES = 20
const ZIP64_COUNT = 0xffff
const ZIP64_VALUE = 0xffffffff
const FLAG_ENCRYPTED = 1
const FLAG_DESCRIPTOR = 8
const METHOD_STORE = 0
const METHOD_DEFLATE = 8
const EXTRA_UNICODE_PATH = 0x7075
const MODE_TYPE = 0xf000
const MODE_FILE = 0x8000
const MODE_DIRECTORY = 0x4000
// 系统 zlib 只读文件名的前 255 字节，更长的名字会让检查和解压看到不同的路径
const MAX_NAME_BYTES = 255
const MAX_ENTRIES = 5000
const MAX_TOTAL_BYTES = 200 * 1024 * 1024

// 调用方保证不越界
function uint16(data: Uint8Array, at: number): number {
  return data[at] + data[at + 1] * 256
}

function uint32(data: Uint8Array, at: number): number {
  return uint16(data, at) + uint16(data, at + 2) * 65536
}

// 只认最靠后的结束记录，并要求它正好收尾。解压库会优先相信 ZIP64 定位记录，所以出现即拒绝。
function findDirectory(zip: Uint8Array): Directory | undefined {
  const lowest = Math.max(0, zip.length - END_BYTES - MAX_COMMENT_BYTES - ZIP64_LOCATOR_BYTES)
  let end = -1
  for (let at = zip.length - 4; at >= lowest; at--) {
    const signature = uint32(zip, at)
    if (signature === ZIP64_LOCATOR_SIGNATURE) {
      return undefined
    }
    if (signature === END_SIGNATURE && end < 0) {
      end = at
    }
  }
  if (end < 0 || zip.length - end < END_BYTES || end + END_BYTES + uint16(zip, end + 20) !== zip.length) {
    return undefined
  }
  const count = uint16(zip, end + 10)
  const size = uint32(zip, end + 12)
  const start = uint32(zip, end + 16)
  // 不支持分卷和 ZIP64；目录必须紧挨着结束记录
  if (uint16(zip, end + 4) !== 0 || uint16(zip, end + 6) !== 0 || uint16(zip, end + 8) !== count ||
    count === ZIP64_COUNT || size === ZIP64_VALUE || start === ZIP64_VALUE || start + size !== end) {
    return undefined
  }
  const directory: Directory = { count: count, start: start, end: end }
  return directory
}

// 扩展字段必须格式完整，且不能带替换文件名的字段
function extraAllowed(extra: Uint8Array): boolean {
  let at = 0
  while (at < extra.length) {
    if (extra.length - at < 4 || uint16(extra, at) === EXTRA_UNICODE_PATH) {
      return false
    }
    at += 4 + uint16(extra, at + 2)
  }
  return at === extra.length
}

function readRecord(zip: Uint8Array, at: number, end: number): CentralRecord | undefined {
  if (end - at < CENTRAL_BYTES || uint32(zip, at) !== CENTRAL_SIGNATURE) {
    return undefined
  }
  const nameStart = at + CENTRAL_BYTES
  const extraStart = nameStart + uint16(zip, at + 28)
  const commentStart = extraStart + uint16(zip, at + 30)
  const next = commentStart + uint16(zip, at + 32)
  if (next > end || extraStart - nameStart > MAX_NAME_BYTES || uint16(zip, at + 34) !== 0 || !extraAllowed(zip.subarray(extraStart, commentStart))) {
    return undefined
  }
  const record: CentralRecord = {
    name: zip.subarray(nameStart, extraStart), flags: uint16(zip, at + 8), method: uint16(zip, at + 10),
    crc: uint32(zip, at + 16), compressed: uint32(zip, at + 20), size: uint32(zip, at + 24),
    offset: uint32(zip, at + 42), unixMode: uint16(zip, at + 40), next: next
  }
  if (record.compressed === ZIP64_VALUE || record.size === ZIP64_VALUE || record.offset === ZIP64_VALUE ||
    (record.flags & FLAG_ENCRYPTED) !== 0 ||
    (record.method !== METHOD_STORE && record.method !== METHOD_DEFLATE) ||
    (record.method === METHOD_STORE && record.compressed !== record.size)) {
    return undefined
  }
  return record
}

// CRC、压缩后大小、原始大小三项是否与中央目录一致
function sameValues(zip: Uint8Array, at: number, record: CentralRecord): boolean {
  return uint32(zip, at) === record.crc && uint32(zip, at + 4) === record.compressed &&
    uint32(zip, at + 8) === record.size
}

function sameBytes(left: Uint8Array, right: Uint8Array): boolean {
  if (left.length !== right.length) {
    return false
  }
  for (let index = 0; index < left.length; index++) {
    if (left[index] !== right[index]) {
      return false
    }
  }
  return true
}

// 本地头和数据（含数据描述符）必须与中央目录一致，并且正好占满 [offset, limit)
function fillsRange(zip: Uint8Array, record: CentralRecord, limit: number): boolean {
  const at = record.offset
  if (limit - at < LOCAL_BYTES || uint32(zip, at) !== LOCAL_SIGNATURE ||
    uint16(zip, at + 6) !== record.flags || uint16(zip, at + 8) !== record.method) {
    return false
  }
  const nameStart = at + LOCAL_BYTES
  const extraStart = nameStart + uint16(zip, at + 26)
  const dataStart = extraStart + uint16(zip, at + 28)
  const dataEnd = dataStart + record.compressed
  if (dataEnd > limit || !sameBytes(zip.subarray(nameStart, extraStart), record.name) ||
    !extraAllowed(zip.subarray(extraStart, dataStart))) {
    return false
  }
  if ((record.flags & FLAG_DESCRIPTOR) === 0) {
    return dataEnd === limit && sameValues(zip, at + 14, record)
  }
  // 数据描述符的签名可有可无
  const rest = limit - dataEnd
  if (rest === DESCRIPTOR_BYTES) {
    return sameValues(zip, dataEnd, record)
  }
  return rest === DESCRIPTOR_BYTES + 4 && uint32(zip, dataEnd) === DESCRIPTOR_SIGNATURE &&
    sameValues(zip, dataEnd + 4, record)
}

// 条目首尾相接地铺满中央目录之前的全部字节，没有重叠，也藏不下别的条目
function coversData(zip: Uint8Array, records: CentralRecord[], directoryStart: number): boolean {
  const ordered = records.slice().sort((left: CentralRecord, right: CentralRecord) => left.offset - right.offset)
  let expected = 0
  for (let index = 0; index < ordered.length; index++) {
    const limit = index + 1 < ordered.length ? ordered[index + 1].offset : directoryStart
    if (ordered[index].offset !== expected || limit > directoryStart || !fillsRange(zip, ordered[index], limit)) {
      return false
    }
    expected = limit
  }
  return expected === directoryStart
}

export function listEntries(zip: Uint8Array, decode: (bytes: Uint8Array) => string): ZipEntry[] | undefined {
  const directory = findDirectory(zip)
  if (directory === undefined) {
    return undefined
  }
  const records: CentralRecord[] = []
  const entries: ZipEntry[] = []
  const names = new Set<string>()
  let at = directory.start
  for (let index = 0; index < directory.count; index++) {
    const record = readRecord(zip, at, directory.end)
    if (record === undefined) {
      return undefined
    }
    let name = ''
    try {
      name = decode(record.name)
    } catch (error) {
      return undefined
    }
    if (names.has(name)) {
      return undefined
    }
    names.add(name)
    const entry: ZipEntry = { name: name, size: record.size, unixMode: record.unixMode }
    entries.push(entry)
    records.push(record)
    at = record.next
  }
  if (at !== directory.end || !coversData(zip, records, directory.start)) {
    return undefined
  }
  return entries
}

// 只允许相对路径；目录条目可以有一个结尾斜杠
function safePath(name: string): boolean {
  if (name.includes('\\') || name.includes('\x00')) {
    return false
  }
  const path = name.endsWith('/') ? name.slice(0, -1) : name
  return path.split('/').every((part: string) => part !== '' && part !== '.' && part !== '..')
}

// 普通文件、目录，或没有记录类型（Windows 打包）；链接和设备文件不行
function plainType(unixMode: number): boolean {
  const type = unixMode & MODE_TYPE
  return type === 0 || type === MODE_FILE || type === MODE_DIRECTORY
}

// 返回 '' 表示可以解压。大小按目录里声明的值计算。
export function entriesProblem(entries: ZipEntry[]): string {
  if (!entries.every((entry: ZipEntry) => safePath(entry.name))) {
    return 'path'
  }
  if (!entries.every((entry: ZipEntry) => plainType(entry.unixMode))) {
    return 'link'
  }
  if (entries.length > MAX_ENTRIES) {
    return 'count'
  }
  let total = 0
  for (let index = 0; index < entries.length; index++) {
    total += entries[index].size
  }
  if (total > MAX_TOTAL_BYTES) {
    return 'size'
  }
  return entries.some((entry: ZipEntry) => entry.name === 'manifest.json') ? '' : 'manifest'
}
