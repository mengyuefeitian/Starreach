// 一个会话等着网页来取的内容，以及通知网页来取的门铃。约定见 Bridge.ets。
//
// 门铃是网页发起的一个不结束的请求：队列从空变成有内容时发几个字节，不含任何内容。
// 不能每次通知都用一个请求，也不能调用网页交来的函数：ArkWeb 会一直留着它们，见设计文档 4.3.1。

// 一个门铃请求的响应。三个方法都可能因请求已取消而抛错
export interface Bell {
  // 发出响应头
  open: () => void
  ring: () => void
  finish: () => void
}

interface Item {
  // 对应哪次调用，推送为 0
  ticket: number
  head: string
  data: string
}

interface TakenHead {
  // 还有没取完的，门铃会再响一次
  more: boolean
  // 之前的内容太多已全部丢掉
  reset: boolean
  // 每项三个数：ticket、head 的长度、data 的长度
  items: number[]
}

// 以下都按字符数计算。取内容是同步的，会占住所有标签页共用的渲染进程，所以一次不能太多
const MAX_TAKE = 1024 * 1024
// 沉浸式翻译同时读几十次约 580 KB 的配置是正常的，不能卡到它
const MAX_QUEUE = 64 * 1024 * 1024
// 大量数据的发送方从多到少的这两条线之间等待
const FLOW_HIGH = 2 * 1024 * 1024
const FLOW_LOW = 1024 * 1024
// 很多很短的内容也要占地方
const ITEM_COST = 64

function cost(item: Item): number {
  return item.head.length + item.data.length + ITEM_COST
}

export class Mailbox {
  private readonly random: () => string
  // 内容太多，已全部丢掉
  private readonly overflowed: () => void
  private items: Item[] = []
  private size: number = 0
  private bell: Bell | undefined = undefined
  // 响过，网页还没有来取
  private isRung: boolean = false
  private isClaimed: boolean = false
  private isReset: boolean = false
  private isClosed: boolean = false
  private current: string
  private waiting: (() => void)[] = []

  constructor(random: () => string, overflowed: () => void) {
    this.random = random
    this.overflowed = overflowed
    this.current = random()
  }

  // 门铃请求的地址里带的号码，只能用一次
  get number(): string {
    return this.current
  }

  get isConnected(): boolean {
    return this.bell !== undefined
  }

  // 没有放进去时返回 false：会话已结束，或内容太多
  push(ticket: number, head: string, data: string): boolean {
    if (this.isClosed || this.isReset) {
      return false
    }
    const item: Item = { ticket: ticket, head: head, data: data }
    if (this.size + cost(item) > MAX_QUEUE) {
      this.clear()
      this.isReset = true
      this.overflowed()
      this.ring()
      return false
    }
    this.items.push(item)
    this.size += cost(item)
    this.ring()
    return true
  }

  // 第一行为 JSON（TakenHead），之后依次是每项的 head 和 data
  take(): string {
    this.isRung = false
    const head: TakenHead = { more: false, reset: this.isReset, items: [] }
    this.isReset = false
    const parts: string[] = []
    let count = 0
    let taken = 0
    // 至少取一项，否则比上限还大的一项会永远挡在前面
    while (count < this.items.length && (count === 0 || taken + cost(this.items[count]) <= MAX_TAKE)) {
      const item = this.items[count]
      head.items.push(item.ticket, item.head.length, item.data.length)
      parts.push(item.head, item.data)
      taken += cost(item)
      count++
    }
    this.items = this.items.slice(count)
    this.size -= taken
    if (this.size <= FLOW_LOW) {
      this.release()
    }
    head.more = this.items.length > 0
    if (head.more) {
      // 由门铃再叫一次，网页在两次之间可以做别的事
      this.ring()
    }
    return JSON.stringify(head) + '\n' + parts.join('')
  }

  // 排队的内容太多时，返回等它减少的 Promise。会话结束时也会完成
  drained(): Promise<void> | undefined {
    return this.size <= FLOW_HIGH ? undefined :
      new Promise<void>((resolve: () => void): void => { this.waiting.push(resolve) })
  }

  // 接上之后一定响一次：断开期间的内容不会漏掉
  connect(number: string, bell: Bell): boolean {
    if (this.isClosed || this.isClaimed || number === '' || number !== this.current) {
      return false
    }
    this.isClaimed = true
    this.bell = bell
    this.isRung = false
    try {
      bell.open()
    } catch (error) {
      this.bell = undefined
    }
    this.ring()
    return true
  }

  // 换一个号码，原来的门铃随之结束。会话已结束时返回空
  renew(): string {
    this.finishBell()
    this.isClaimed = false
    this.current = this.isClosed ? '' : this.random()
    return this.current
  }

  // 浏览器取消了这个号码的请求。会话还在，网页会来换新号码
  stopped(number: string): void {
    if (number === this.current && this.isClaimed) {
      this.bell = undefined
    }
  }

  close(): void {
    this.isClosed = true
    this.clear()
    this.finishBell()
  }

  private clear(): void {
    this.items = []
    this.size = 0
    this.release()
  }

  private release(): void {
    const waiting = this.waiting
    this.waiting = []
    waiting.forEach((resolve: () => void): void => resolve())
  }

  private ring(): void {
    if (this.bell === undefined || this.isRung) {
      return
    }
    this.isRung = true
    try {
      this.bell.ring()
    } catch (error) {
      // 只是门铃断了，内容留着等网页重新连接
      this.bell = undefined
    }
  }

  private finishBell(): void {
    const bell = this.bell
    this.bell = undefined
    try {
      bell?.finish()
    } catch (error) {
      // 请求已取消
    }
  }
}
