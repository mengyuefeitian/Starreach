// 扩展内容占用的内存额度，整个应用一个实例。按“网页组件 + 扩展”记账，见 Bridge.ets 的 ownerOf。
//
// 网页可以开很多会话、发很大的内容而从不来取，只限制每个会话的队列是不够的。
// 计入：还在进行的调用（参数和内容）、排着队等网页来取的内容。同一段内容发给几个会话时只算一次。
// 都按字符数计算，不要求精确。

const MB = 1024 * 1024
// 同一个网页的所有框架共用。沉浸式翻译在模拟器上实测：24 个框架的网页最多 8 MB；连续打开 8 个各有 12 个框架的标签页，
// 整个应用最多 7 MB；重新打开应用只载入当前标签页。早先测到的最多是一个网页约 39 MB。所以放不下时直接答复 busy，不排队等
const OWNER_LIMIT = 96 * MB
const APP_LIMIT = 256 * MB
// 总数用完之后，用得少的仍能得到这么多，免得几个恶意网页让所有标签页的扩展都停下
const SHARE = 8 * MB
// 额度用完之后，每个网页还能放这么多很短的调用结果，见 Bridge.ets 的 result
const SHORT_SPARE = 8 * MB

export class Charge {
  private readonly quota: Quota
  private readonly owner: string
  private readonly size: number
  private holders: number = 0

  constructor(quota: Quota, owner: string, size: number) {
    this.quota = quota
    this.owner = owner
    this.size = size
    this.hold()
  }

  // 又有一处引用同一段内容
  hold(): void {
    this.holders++
    if (this.holders === 1) {
      this.quota.add(this.owner, this.size)
    }
  }

  release(): void {
    if (this.holders > 0) {
      this.holders--
      if (this.holders === 0) {
        this.quota.add(this.owner, -this.size)
      }
    }
  }
}

export class Quota {
  private readonly owners: Map<string, number> = new Map()
  private total: number = 0

  get used(): number {
    return this.total
  }

  // 超过额度时返回 undefined。得到的已有一处引用，用完要 release
  charge(owner: string, size: number): Charge | undefined {
    const wanted = (this.owners.get(owner) ?? 0) + size
    return wanted > OWNER_LIMIT || (this.total + size > APP_LIMIT && wanted > SHARE) ? undefined :
      new Charge(this, owner, size)
  }

  // 很短的调用结果，额度用完之后还能放一些。单独记账：不论是自己的还是整个应用的额度用完，都只多这么多
  chargeShort(owner: string, size: number): Charge | undefined {
    const spare = owner + ' short'
    return (this.owners.get(spare) ?? 0) + size > SHORT_SPARE ? undefined : new Charge(this, spare, size)
  }

  // 只由 Charge 调用
  add(owner: string, size: number): void {
    const now = (this.owners.get(owner) ?? 0) + size
    this.total += size
    if (now === 0) {
      this.owners.delete(owner)
    } else {
      this.owners.set(owner, now)
    }
  }
}
