// 扩展的 chrome.storage：每个扩展的 local、sync、session 三个区域。整个应用一个 ExtensionStorage 实例。
//
// 全部内容放在内存里，读取不碰文件。local 和 sync 同时写进每个扩展一个的日志文件：
// 每次改动在末尾追加一条记录，旧内容太多时整个重写。写入成功后才答复扩展，同时到达的改动合并成一次写入。
// 写入失败时答复失败，但改动仍留在内存里，会随下一次写入再保存一次。
// 等待写入的记录比全部内容还多时不再保留，改为整个重写。
// 文件有读不懂的部分时，重写之前先留一份副本。
//
// 值是垫片 JSON.stringify 的结果，这里不解析，读取 580 KB 的配置只是取一段文本。
// 恶意网页可以直接调桥写入不是 JSON 的内容，由读取方忽略。
//
// 与垫片之间的格式。“打包”是第一行 JSON，换行后把各段文本首尾相连，长度按 UTF-16 单位算：
//   storage.get            {area}  data 为空（全部）或键的 JSON 数组        应答 [[键, 长度], …]\n<值…>，没有的键不返回
//   storage.set            {area}  data 为 [[键, 长度], …]\n<值…>
//   storage.remove         {area}  data 为键的 JSON 数组
//   storage.clear          {area}
//   storage.getBytesInUse  {area}  data 同 get                              应答为数字
//   事件 storage.onChanged         data 为 [区域, [键, 旧值长度, 新值长度], …]\n<旧值><新值>…，没有时长度为 -1
// 一次 set 不能超过桥的 4 MB 上限。
//
// 文件由若干条记录组成：[[区域, 键, 长度], …]\n<值…>\n，长度 -1 表示删除。最后一条没写完时忽略它。
import type { Args, Outcome, Session } from './Bridge'

export type AreaName = 'local' | 'sync' | 'session'

// 平台侧的文件操作，每个扩展一个文件。失败时抛错
export interface StorageFiles {
  // 从没存过时返回空文本；读不出来必须抛错，不能当作没有
  read: (id: string) => Promise<string>
  append: (id: string, text: string) => Promise<void>
  // 先写临时文件再改名，中断时保留原来的内容。parts 里没有空文本，全部清空时 parts 为空
  replace: (id: string, parts: string[]) => Promise<void>
  // 把现在的文件另存一份副本，替换上一份
  keep: (id: string) => Promise<void>
  // 连同副本一起删除
  remove: (id: string) => void
}

// 通常是 Router.emit。from 是改动内容的会话
export type EmitEvent = (id: string, event: string, data: string, toPages: boolean, from: Session) => void

interface Entry {
  text: string
  // chrome.storage 的算法：键和值的字节数
  bytes: number
  // 不小于在文件里占的字节数，用于计算额度
  cost: number
}

// text 为 undefined 表示删除
interface Change {
  key: string
  entry?: Entry
}

interface Slot {
  area: AreaName
  key: string
  text?: string
}

interface Log {
  slots: Slot[]
  // 整个文件都读懂了
  whole: boolean
}

type Cell = string | number
type Row = Cell[]

// 一个扩展的内容
interface Shelf {
  id: string
  local: Map<string, Entry>
  sync: Map<string, Entry>
  session: Map<string, Entry>
  // local 和 sync 合计、session 的 cost 总和
  diskCost: number
  sessionCost: number
  loaded: boolean
  loading?: Promise<void>
  // 还没写进文件的记录
  pending: string[]
  pendingCost: number
  // 上一次写入，不会 reject
  writing: Promise<void>
  // 最近安排的写入，可能已经结束
  last: Promise<void>
  // 已经排好、还没开始的写入
  next?: Promise<void>
  // 不小于文件的字节数
  logCost: number
  // 下一次写入必须整个重写：文件末尾可能不完整，或者 pending 不全
  rewrite: boolean
  // 文件里有读不懂的部分
  damaged: boolean
  removed: boolean
}

const QUOTA = 10 * 1024 * 1024
const MIN_LOG = 1024 * 1024
const PART = 256 * 1024
// 每个键的固定开销，不小于记录里除键和值以外的部分
const ENTRY_COST = 64
const EVENT = 'storage.onChanged'
// JSON 文本里不会有未转义的控制字符
const CONTROL = /[\x00-\x1f]/

function failure(code: 'input' | 'failed', error: string): Outcome {
  const outcome: Outcome = { ok: false, code: code, error: error, data: '' }
  return outcome
}

function success(data: string): Outcome {
  const outcome: Outcome = { ok: true, code: '', error: '', data: data }
  return outcome
}

function invalid(): Outcome {
  return failure('input', 'Invalid arguments.')
}

function unavailable(): Outcome {
  return failure('failed', 'The extension storage is not available.')
}

// 先由正则去掉单字节字符，几百 KB 的配置才不会逐字循环
function utf8Length(text: string): number {
  const wide = text.replace(/[\x00-\x7f]+/g, '')
  let bytes = text.length - wide.length
  for (let index = 0; index < wide.length; index++) {
    const unit = wide.charCodeAt(index)
    // 代理对的两半各算 2 字节
    bytes += unit < 0x800 || (unit >= 0xD800 && unit <= 0xDFFF) ? 2 : 3
  }
  return bytes
}

function keyCost(key: string): number {
  return utf8Length(JSON.stringify(key)) + ENTRY_COST
}

function entryOf(key: string, text: string): Entry {
  const bytes = utf8Length(text)
  const entry: Entry = { text: text, bytes: utf8Length(key) + bytes, cost: keyCost(key) + bytes }
  return entry
}

function parseList(text: string): Object[] | undefined {
  try {
    const value = JSON.parse(text) as Object | null
    return Array.isArray(value) ? value as Object[] : undefined
  } catch (error) {
    return undefined
  }
}

function parseKeys(text: string): string[] | undefined {
  const list = parseList(text)
  return list !== undefined && list.every((item: Object): boolean => typeof item === 'string') ?
    list as string[] : undefined
}

function isLength(value: Object, least: number): boolean {
  return typeof value === 'number' && Number.isSafeInteger(value as number) && (value as number) >= least
}

// set 的内容。同一个键写了几次时最后一次有效
function parseItems(data: string): Change[] | undefined {
  const line = data.indexOf('\n')
  const rows = line < 0 ? undefined : parseList(data.substring(0, line))
  if (rows === undefined) {
    return undefined
  }
  const found: Map<string, string> = new Map()
  let at = line + 1
  for (const row of rows) {
    const cells = Array.isArray(row) ? row as Object[] : []
    if (cells.length !== 2 || typeof cells[0] !== 'string' || !isLength(cells[1], 1)) {
      return undefined
    }
    const text = data.substring(at, at + (cells[1] as number))
    if (text.length !== cells[1] || CONTROL.test(text)) {
      return undefined
    }
    found.set(cells[0] as string, text)
    at += text.length
  }
  if (at !== data.length) {
    return undefined
  }
  return Array.from(found.keys()).map((key: string): Change => {
    const change: Change = { key: key, entry: entryOf(key, found.get(key) as string) }
    return change
  })
}

function record(slots: Slot[]): string {
  const rows = slots.map((slot: Slot): Row => [slot.area, slot.key, slot.text === undefined ? -1 : slot.text.length])
  return JSON.stringify(rows) + '\n' + slots.map((slot: Slot): string => slot.text ?? '').join('') + '\n'
}

function readRecord(rows: Object[], text: string, start: number): Slot[] | undefined {
  const slots: Slot[] = []
  let at = start
  for (const row of rows) {
    const cells = Array.isArray(row) ? row as Object[] : []
    if (cells.length !== 3 || (cells[0] !== 'local' && cells[0] !== 'sync') || typeof cells[1] !== 'string' ||
      !isLength(cells[2], -1)) {
      return undefined
    }
    const length = cells[2] as number
    const slot: Slot = {
      area: cells[0] as AreaName, key: cells[1] as string,
      text: length < 0 ? undefined : text.substring(at, at + length)
    }
    slots.push(slot)
    at += Math.max(length, 0)
  }
  return text[at] === '\n' ? slots : undefined
}

export function readLog(text: string): Log {
  const log: Log = { slots: [], whole: true }
  let at = 0
  while (at < text.length) {
    const line = text.indexOf('\n', at)
    const rows = line < 0 ? undefined : parseList(text.substring(at, line))
    const slots = rows === undefined ? undefined : readRecord(rows, text, line + 1)
    if (slots === undefined) {
      log.whole = false
      return log
    }
    at = line + 2
    for (const slot of slots) {
      log.slots.push(slot)
      at += slot.text?.length ?? 0
    }
  }
  return log
}

export class ExtensionStorage {
  private readonly files: StorageFiles
  private readonly emit: EmitEvent
  private shelves: Map<string, Shelf> = new Map()
  // 已删除的扩展：还没断开的网页不能把它的数据写回来
  private removed: Set<string> = new Set()
  // 删除时还在进行的写入，结束后要再删一次文件
  private leaving: Map<string, Promise<void>> = new Map()

  // 这些扩展的页面脚本只能读：网页能冒充页面脚本，不能让它改设置
  private readonly pagesReadOnly: (extensionId: string) => boolean

  constructor(files: StorageFiles, emit: EmitEvent,
    pagesReadOnly: (extensionId: string) => boolean = (): boolean => false) {
    this.files = files
    this.emit = emit
    this.pagesReadOnly = pagesReadOnly
  }

  // 处理 storage.*，供 NativeHandlers 使用
  async handle(session: Session, method: string, args: Args, data: string): Promise<Outcome> {
    const area = args['area'] as string
    if (area !== 'local' && area !== 'sync' && area !== 'session') {
      return invalid()
    }
    if (area === 'session' && session.caller !== 'extension') {
      return failure('input', 'Access to storage is not allowed from this context.')
    }
    if (session.caller !== 'extension' && method !== 'storage.get' && this.pagesReadOnly(session.extensionId)) {
      return failure('input', 'Access to storage is not allowed from this context.')
    }
    const shelf = this.shelf(session.extensionId)
    if (shelf === undefined || (area !== 'session' && !await this.load(shelf)) || shelf.removed) {
      return unavailable()
    }
    return this.run(shelf, area as AreaName, method, data, session)
  }

  // 扩展停用或更新时调用，不发事件。只是重建后台时不能调用：session 的内容要比后台活得久
  endSession(id: string): void {
    const shelf = this.shelves.get(id)
    if (shelf !== undefined) {
      shelf.session.clear()
      shelf.sessionCost = 0
    }
  }

  // 删除扩展时调用，同步完成，不抛错。之后这个扩展不能再读写，直到重新安装
  remove(id: string): void {
    const shelf = this.shelves.get(id)
    this.removed.add(id)
    this.shelves.delete(id)
    this.removeFile(id)
    if (shelf !== undefined) {
      shelf.removed = true
      const earlier = this.leaving.get(id)
      const left: Promise<void> = Promise.all([earlier ?? Promise.resolve(), shelf.writing]).then((): void => {
        this.removeFile(id)
        if (this.leaving.get(id) === left) {
          this.leaving.delete(id)
        }
      })
      this.leaving.set(id, left)
    }
  }

  // 安装成功后调用。原来没有登记的扩展，安装前先调用 remove 清掉中断的卸载留下的数据
  installed(id: string): void {
    this.removed.delete(id)
  }

  private removeFile(id: string): void {
    try {
      this.files.remove(id)
    } catch (error) {
      console.error('Removing extension storage failed')
    }
  }

  private shelf(id: string): Shelf | undefined {
    if (this.removed.has(id)) {
      return undefined
    }
    const known = this.shelves.get(id)
    if (known !== undefined) {
      return known
    }
    const shelf: Shelf = {
      id: id, local: new Map(), sync: new Map(), session: new Map(), diskCost: 0, sessionCost: 0, loaded: false,
      pending: [], pendingCost: 0, writing: Promise.resolve(), last: Promise.resolve(), logCost: 0, rewrite: false, damaged: false, removed: false
    }
    this.shelves.set(id, shelf)
    return shelf
  }

  // 同时到达的调用等同一次读取。失败后下次调用再试，不能当作空的，否则会覆盖原来的内容
  private async load(shelf: Shelf): Promise<boolean> {
    if (shelf.loaded) {
      return true
    }
    if (shelf.loading === undefined) {
      shelf.loading = this.fill(shelf)
    }
    try {
      await shelf.loading
      return true
    } catch (error) {
      shelf.loading = undefined
      return false
    }
  }

  private async fill(shelf: Shelf): Promise<void> {
    await this.leaving.get(shelf.id)
    const text = await this.files.read(shelf.id)
    const log = readLog(text)
    for (const slot of log.slots) {
      const entry = slot.text === undefined ? undefined : entryOf(slot.key, slot.text)
      this.put(shelf, slot.area, slot.key, entry)
      shelf.logCost += entry?.cost ?? keyCost(slot.key)
    }
    shelf.rewrite = !log.whole
    shelf.damaged = !log.whole
    shelf.loaded = true
  }

  private entries(shelf: Shelf, area: AreaName): Map<string, Entry> {
    return area === 'local' ? shelf.local : area === 'sync' ? shelf.sync : shelf.session
  }

  private put(shelf: Shelf, area: AreaName, key: string, entry: Entry | undefined): void {
    const entries = this.entries(shelf, area)
    const growth = (entry?.cost ?? 0) - (entries.get(key)?.cost ?? 0)
    if (area === 'session') {
      shelf.sessionCost += growth
    } else {
      shelf.diskCost += growth
    }
    if (entry === undefined) {
      entries.delete(key)
    } else {
      entries.set(key, entry)
    }
  }

  private async run(shelf: Shelf, area: AreaName, method: string, data: string, from: Session): Promise<Outcome> {
    const entries = this.entries(shelf, area)
    if (method === 'storage.set') {
      const items = parseItems(data)
      return items === undefined ? invalid() : this.change(shelf, area, items, from)
    }
    const keys = data === '' ? Array.from(entries.keys()) : parseKeys(data)
    if (keys === undefined || (method === 'storage.remove' && data === '')) {
      return invalid()
    }
    switch (method) {
      case 'storage.get':
        return success(this.pack(entries, keys))
      case 'storage.getBytesInUse':
        return success(String(this.size(entries, keys)))
      case 'storage.remove':
      case 'storage.clear':
        return this.change(shelf, area, keys.map((key: string): Change => {
          const change: Change = { key: key }
          return change
        }), from)
      default:
        return invalid()
    }
  }

  private pack(entries: Map<string, Entry>, keys: string[]): string {
    const rows: Row[] = []
    const texts: string[] = []
    for (const key of Array.from(new Set(keys))) {
      const entry = entries.get(key)
      if (entry !== undefined) {
        rows.push([key, entry.text.length])
        texts.push(entry.text)
      }
    }
    return JSON.stringify(rows) + '\n' + texts.join('')
  }

  private size(entries: Map<string, Entry>, keys: string[]): number {
    let total = 0
    for (const key of Array.from(new Set(keys))) {
      total += entries.get(key)?.bytes ?? 0
    }
    return total
  }

  // 没有变化的键不写文件，也不发事件。不用 async：等待写入期间不能占着这次的内容，它可能有 4 MB
  private change(shelf: Shelf, area: AreaName, wanted: Change[], from: Session): Promise<Outcome> {
    const entries = this.entries(shelf, area)
    const seen: Set<string> = new Set()
    const changes = wanted.filter((item: Change): boolean => {
      const isNew = !seen.has(item.key)
      seen.add(item.key)
      return isNew && entries.get(item.key)?.text !== item.entry?.text
    })
    if (changes.length === 0) {
      return area === 'session' ? Promise.resolve(success('')) : this.settled(shelf)
    }
    if (this.exceeds(shelf, area, changes)) {
      return Promise.resolve(failure('failed', 'QUOTA_BYTES quota exceeded'))
    }
    const event = this.changeEvent(entries, area, changes)
    changes.forEach((item: Change): void => this.put(shelf, area, item.key, item.entry))
    // 先排好写入再发事件，事件里的后续改动排在它后面
    const answer = area === 'session' ? Promise.resolve(success('')) : this.save(shelf, area, changes)
    this.emit(shelf.id, EVENT, event, area !== 'session', from)
    return answer
  }

  // local 和 sync 合计 10 MB，session 单独 10 MB，都包括每个键的固定开销。变小的改动总是允许
  private exceeds(shelf: Shelf, area: AreaName, changes: Change[]): boolean {
    const entries = this.entries(shelf, area)
    let growth = 0
    for (const item of changes) {
      growth += (item.entry?.cost ?? 0) - (entries.get(item.key)?.cost ?? 0)
    }
    return growth > 0 && growth + (area === 'session' ? shelf.sessionCost : shelf.diskCost) > QUOTA
  }

  private changeEvent(entries: Map<string, Entry>, area: AreaName, changes: Change[]): string {
    const rows: Object[] = [area]
    const texts: string[] = []
    for (const item of changes) {
      const before = entries.get(item.key)?.text
      const row: Row = [item.key, before?.length ?? -1, item.entry?.text.length ?? -1]
      rows.push(row)
      texts.push(before ?? '', item.entry?.text ?? '')
    }
    return JSON.stringify(rows) + '\n' + texts.join('')
  }

  // 一次只有一个写入在进行，期间的改动合并到下一次。写进文件后才有结果
  private save(shelf: Shelf, area: AreaName, changes: Change[]): Promise<Outcome> {
    this.queue(shelf, area, changes)
    if (shelf.next === undefined) {
      const next = shelf.writing.then((): Promise<void> => this.write(shelf))
      shelf.next = next
      shelf.last = next
      shelf.writing = next.catch((): void => {})
    }
    return this.saved(shelf.next)
  }

  // 内存里已经是这个值，但不一定在文件里：等正在进行的写入，上次失败时补写
  private settled(shelf: Shelf): Promise<Outcome> {
    return shelf.rewrite ? this.save(shelf, 'local', []) : this.saved(shelf.last)
  }

  private async saved(write: Promise<void>): Promise<Outcome> {
    try {
      await write
      return success('')
    } catch (error) {
      return failure('failed', 'The changes could not be saved.')
    }
  }

  private queue(shelf: Shelf, area: AreaName, changes: Change[]): void {
    if (shelf.rewrite) {
      return
    }
    shelf.pendingCost += changes.reduce((sum: number, item: Change): number =>
      sum + (item.entry?.cost ?? keyCost(item.key)), 0)
    if (shelf.pendingCost > MIN_LOG + shelf.diskCost) {
      shelf.rewrite = true
      this.dropPending(shelf)
      return
    }
    shelf.pending.push(record(changes.map((item: Change): Slot => {
      const slot: Slot = { area: area, key: item.key, text: item.entry?.text }
      return slot
    })))
  }

  private dropPending(shelf: Shelf): void {
    shelf.pending = []
    shelf.pendingCost = 0
  }

  private async write(shelf: Shelf): Promise<void> {
    const text = shelf.pending.join('')
    const cost = shelf.pendingCost
    this.dropPending(shelf)
    shelf.next = undefined
    if (shelf.removed) {
      throw new Error('The extension was removed')
    }
    const isLong = shelf.logCost + cost > MIN_LOG + 2 * shelf.diskCost
    const parts = shelf.rewrite || isLong ? this.snapshot(shelf) : undefined
    const size = parts === undefined ? shelf.logCost + cost : shelf.diskCost
    // 写入期间的改动照常排队
    shelf.rewrite = false
    try {
      if (parts === undefined) {
        await this.files.append(shelf.id, text)
      } else {
        await this.keepDamaged(shelf)
        await this.files.replace(shelf.id, parts)
      }
      shelf.logCost = size
    } catch (error) {
      // 文件末尾可能不完整，这次的记录也没有保留
      shelf.rewrite = true
      this.dropPending(shelf)
      throw error as Error
    }
  }

  // 副本只供事后排查，存不下来不妨碍保存
  private async keepDamaged(shelf: Shelf): Promise<void> {
    if (!shelf.damaged) {
      return
    }
    shelf.damaged = false
    try {
      await this.files.keep(shelf.id)
    } catch (error) {
      console.error('Keeping damaged extension storage failed')
    }
  }

  private snapshot(shelf: Shelf): string[] {
    const parts: string[] = []
    let part = ''
    const areas: AreaName[] = ['local', 'sync']
    for (const area of areas) {
      this.entries(shelf, area).forEach((entry: Entry, key: string): void => {
        const slot: Slot = { area: area, key: key, text: entry.text }
        part += record([slot])
        if (part.length >= PART) {
          parts.push(part)
          part = ''
        }
      })
    }
    return part === '' ? parts : parts.concat([part])
  }
}
