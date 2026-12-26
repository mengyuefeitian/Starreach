// 已经通过检查、等着网页组件来取的包内文件，每个网页组件一份。
//
// 扩展文件分两步给出。第一步由 WebSchemeHandler 做全部检查（需要异步），然后让浏览器改去一个一次性地址；
// 第二步由 onInterceptRequest 应答这个地址，它只能同步返回，但可以直接交出打开的文件。
// 不能在第一步就用 didReceiveResponseBody 发内容：发过的内容系统不释放，每个网页约 5 MB，分块和延时都没有用。
//
// 网页里的脚本每次都要用相同的地址：V8 的编译缓存按地址和内容认脚本，地址不同时每个网页都多留一份。网页猜得到这个地址，所以：
// 每通过一次检查才能取一次，只给通过检查的那个来源，而且只给脚本加载。内容在内存里只有一份。

export interface PreparedFile {
  // 文件的绝对路径，应答时才打开，所以不会有打开了却没人取的文件
  location: string
  // 包内路径
  path: string
  csp: string
  // 给网页的，不是给扩展自己的页面
  toPage: boolean
  // 已经读好的内容，有它时不打开文件
  content?: ArrayBuffer
}

// 系统来取时的请求。origin、destination 是请求头 Origin、Sec-Fetch-Dest 的值，由系统填写，没有时为空
export interface PreparedRequest {
  address: string
  method: string
  origin: string
  destination: string
}

interface Entry {
  address: string
  file: PreparedFile
  // 每项可以取一次：通过检查的来源，不知道时为空
  origins: string[]
  // 被不带来源的请求取走的：分不清是不是通过检查的那个网页，所以它还能再取一次
  spent: string[]
  cancel: () => void
}

const FILE_KEY = 'starreach-file'
const FIXED_NUMBER = 'sharedmodulebody'
const PREPARED = /^starreach-extension:\/\/[^#]*[?&]starreach-file=[A-Za-z0-9]{16,64}(?:#.*)?$/
const EXTENSION_ID = /^starreach-extension:\/\/([^\/]*)\//
// 浏览器收到新地址后马上就会来取
const KEEP_MS = 30000
// 只剩被取走过的，不带来源的脚本请求很多，不能都占到 KEEP_MS
const SPENT_MS = 2000
const MAX_FILES = 128
// 读进内存的内容合计。沉浸式翻译的页面脚本约 5 MB
const MAX_BYTES = 32 * 1024 * 1024

function withoutHash(address: string): string {
  const hash = address.indexOf('#')
  return hash < 0 ? address : address.substring(0, hash)
}

export function isPreparedAddress(address: string): boolean {
  return PREPARED.test(address)
}

function idOf(address: string): string {
  const found = EXTENSION_ID.exec(address)
  return found === null ? '' : found[1]
}

function addressOf(url: string, number: string): string {
  const base = withoutHash(url)
  return base + (base.indexOf('?') < 0 ? '?' : '&') + FILE_KEY + '=' + number
}

function isFixed(address: string): boolean {
  return address.endsWith('=' + FIXED_NUMBER)
}

// 去掉一项，其余相同的保留
function without(list: string[], value: string): string[] {
  const at = list.indexOf(value)
  return list.filter((item: string, index: number): boolean => index !== at)
}

export class PreparedFiles {
  // 16 到 64 个字母或数字，必须无法预测
  private readonly random: () => string
  private readonly later: (run: () => void, ms: number) => () => void
  private entries: Entry[] = []
  // 正在读的共用文件，按地址
  private readonly loading: Map<string, Promise<PreparedFile | undefined>> = new Map()
  private last: Promise<void> = Promise.resolve()
  private cleared: number = 0
  private readonly clearedOf: Map<string, number> = new Map()

  constructor(random: () => string, later: (run: () => void, ms: number) => () => void) {
    this.random = random
    this.later = later
  }

  get size(): number {
    return this.entries.length
  }

  get bytes(): number {
    return this.entries.reduce((sum: number, entry: Entry): number => sum + (entry.file.content?.byteLength ?? 0), 0)
  }

  // 检查是异步的，开始时先取这个数，放入时交回来：期间调用过 clear 就不再放入
  version(id: string): number {
    return this.cleared + (this.clearedOf.get(id) ?? 0)
  }

  // 返回一次性地址，保留原来的查询参数。origin 是通过检查的来源。期间清空过时返回空
  add(url: string, file: PreparedFile, origin: string, version: number): string {
    return version !== this.version(idOf(url)) ? '' : this.keep(addressOf(url, this.random()), file, origin)
  }

  // 返回每次都相同的地址。同时要的共用一次读取，不同的文件一个接一个读。
  // read 没有读到时返回 undefined，期间清空过时返回空
  async share(url: string, origin: string, version: number,
    read: () => Promise<PreparedFile | undefined>): Promise<string | undefined> {
    const address = addressOf(url, FIXED_NUMBER)
    const file = this.find(address)?.file ?? await this.load(address, read)
    if (version !== this.version(idOf(url))) {
      return ''
    }
    return file === undefined ? undefined : this.keep(address, this.find(address)?.file ?? file, origin)
  }

  // 没能把地址告诉网页，收回这一次
  release(address: string, origin: string): void {
    const entry = this.find(address)
    if (entry !== undefined) {
      this.use(entry, origin, false)
    }
  }

  // 被拒绝的请求不会用掉它
  take(request: PreparedRequest): PreparedFile | undefined {
    const entry = this.find(withoutHash(request.address))
    if (entry === undefined || request.method.toUpperCase() !== 'GET' ||
      (isFixed(entry.address) && request.destination !== '' && request.destination !== 'script')) {
      return undefined
    }
    // 沙盒框架的来源是 null，普通的脚本和图片请求没有来源，都无法比较
    if (request.origin === '' || request.origin === 'null') {
      const at = entry.origins.indexOf('') >= 0 ? '' : entry.origins[0]
      if (at === undefined) {
        return undefined
      }
      this.use(entry, at, at !== '' && isFixed(entry.address))
      return entry.file
    }
    const known = [request.origin, ''].find((origin: string): boolean => entry.origins.indexOf(origin) >= 0)
    if (known === undefined && entry.spent.indexOf(request.origin) < 0) {
      return undefined
    }
    this.use(entry, known ?? request.origin, false)
    return entry.file
  }

  // 扩展停用、更新、删除时，或不写 id：网页组件关闭、重新开始时。正在检查和正在读的也不再给出
  clear(id?: string): void {
    if (id === undefined) {
      this.cleared++
    } else {
      this.clearedOf.set(id, (this.clearedOf.get(id) ?? 0) + 1)
    }
    this.loading.clear()
    this.drop(this.entries.filter((entry: Entry): boolean => id === undefined || idOf(entry.address) === id))
  }

  private find(address: string): Entry | undefined {
    return this.entries.find((entry: Entry): boolean => entry.address === address)
  }

  private async load(address: string, read: () => Promise<PreparedFile | undefined>): Promise<PreparedFile | undefined> {
    const known = this.loading.get(address)
    if (known !== undefined) {
      return known
    }
    const reading = this.last.then(read)
    // 不能留着读到的内容
    this.last = reading.then((): void => {}, (): void => {})
    this.loading.set(address, reading)
    try {
      return await reading
    } finally {
      if (this.loading.get(address) === reading) {
        this.loading.delete(address)
      }
    }
  }

  private keep(address: string, file: PreparedFile, origin: string): string {
    const known = this.find(address)
    const entry: Entry = {
      address: address, file: file, origins: (known?.origins ?? []).concat([origin]).slice(-MAX_FILES),
      spent: known?.spent ?? [],
      cancel: this.later((): void => this.drop([entry]), KEEP_MS)
    }
    this.drop(known === undefined ? [] : [known])
    this.entries = this.entries.concat([entry])
    this.drop(this.entries.slice(0, -MAX_FILES))
    while (this.bytes > MAX_BYTES && this.entries.length > 1) {
      this.drop([this.entries.find((one: Entry): boolean => one.file.content !== undefined && one !== entry) ?? this.entries[0]])
    }
    return address
  }

  // 用掉一次。isUnsure：不知道是不是 origin 来取的，留着让它还能再取
  private use(entry: Entry, origin: string, isUnsure: boolean): void {
    if (entry.origins.indexOf(origin) >= 0) {
      entry.origins = without(entry.origins, origin)
      entry.spent = isUnsure ? entry.spent.concat([origin]).slice(-MAX_FILES) : entry.spent
    } else {
      entry.spent = without(entry.spent, origin)
    }
    if (entry.origins.length === 0) {
      entry.cancel()
      if (entry.spent.length === 0) {
        this.drop([entry])
      } else {
        entry.cancel = this.later((): void => this.drop([entry]), SPENT_MS)
      }
    }
  }

  private drop(gone: Entry[]): void {
    gone.forEach((entry: Entry): void => entry.cancel())
    this.entries = this.entries.filter((entry: Entry): boolean => gone.indexOf(entry) < 0)
  }
}
