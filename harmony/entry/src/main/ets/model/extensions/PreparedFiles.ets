// 已经通过检查、等着网页组件来取的包内文件，每个网页组件一份。
//
// 扩展文件分两步给出。第一步由 WebSchemeHandler 做全部检查（需要异步），然后让浏览器改去一个一次性地址；
// 第二步由 onInterceptRequest 应答这个地址，它只能同步返回，但可以直接交出打开的文件。
// 不能在第一步就用 didReceiveResponseBody 发内容：发过的内容系统不释放，每个网页约 5 MB，分块和延时都没有用。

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

interface Entry {
  address: string
  file: PreparedFile
  cancel: () => void
}

const FILE_KEY = 'starreach-file'
const FIXED_NUMBER = 'sharedmodulebody'
const PREPARED = /^starreach-extension:\/\/[^#]*[?&]starreach-file=[A-Za-z0-9]{16,64}(?:#.*)?$/
// 浏览器收到新地址后马上就会来取
const KEEP_MS = 30000
const MAX_FILES = 128

function withoutHash(address: string): string {
  const hash = address.indexOf('#')
  return hash < 0 ? address : address.substring(0, hash)
}

export function isPreparedAddress(address: string): boolean {
  return PREPARED.test(address)
}

export class PreparedFiles {
  // 16 到 64 个字母或数字，必须无法预测
  private readonly random: () => string
  private readonly later: (run: () => void, ms: number) => () => void
  private entries: Entry[] = []

  constructor(random: () => string, later: (run: () => void, ms: number) => () => void) {
    this.random = random
    this.later = later
  }

  get size(): number {
    return this.entries.length
  }

  // 返回一次性地址，保留原来的查询参数。isFixed：地址每次都相同（见 Injection.ets 的 moduleWrapper），放进几份就能取几次
  add(url: string, file: PreparedFile, isFixed: boolean = false): string {
    const base = withoutHash(url)
    const address = base + (base.indexOf('?') < 0 ? '?' : '&') + FILE_KEY + '=' + (isFixed ? FIXED_NUMBER : this.random())
    const entry: Entry = {
      address: address, file: file, cancel: this.later((): void => this.drop([entry]), KEEP_MS)
    }
    this.entries = this.entries.concat([entry])
    this.drop(this.entries.slice(0, -MAX_FILES))
    return address
  }

  // 只能取一次
  take(address: string): PreparedFile | undefined {
    const wanted = withoutHash(address)
    const found = this.entries.find((entry: Entry): boolean => entry.address === wanted)
    if (found !== undefined) {
      this.drop([found])
    }
    return found?.file
  }

  private drop(gone: Entry[]): void {
    gone.forEach((entry: Entry): void => entry.cancel())
    this.entries = this.entries.filter((entry: Entry): boolean => gone.indexOf(entry) < 0)
  }
}
