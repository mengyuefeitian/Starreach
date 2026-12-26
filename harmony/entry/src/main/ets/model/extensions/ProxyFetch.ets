// 代发扩展页面的请求：检查地址、逐跳跟随重定向、限制大小、取消。约定见 NativeHandlers.ets 的“代发请求”。
// 不带也不保存 Cookie；重定向由这里跟随，每一跳都重新检查权限和解析到的地址，请求头也从原来的请求重新算。
//
// 限制：响应最多 20 MB；请求体受桥的 4 MB 限制，约 3 MB；没有 reason phrase，statusText 总是空的；
// 扩展 manifest 里 CSP 的 connect-src 不起作用。
import type { Session } from './Bridge'
import type { Header, HeaderRule } from './HeaderRules'
import type { NetworkWork, ProxyRequest, ProxyResponse } from './NativeHandlers'
import type { ProxyProblem, ProxyTarget } from './ProxyPolicy'

// 扩展的已安装 manifest 和规则文件给它的权限
export interface ProxyAccess {
  hosts: string[]
  rules: HeaderRule[]
}

// 一次网络请求，不跟随重定向
export interface Hop {
  url: string
  host: string
  port: number
  // 已检查过，只能连接这些地址。空的表示 host 本身就是检查过的地址
  addresses: string[]
  method: string
  headers: Header[]
  // base64
  body?: string
}

export interface HopEvents {
  // 只调用一次，早于 received
  replied: (status: number, headers: string[][]) => void
  // 已解压。返回 Promise 时，完成之前先不要再读
  received: (data: ArrayBuffer) => Promise<void> | void
  // 正常结束时为空。调用过取消之后可以再来，会被忽略
  ended: (error: string) => void
}

export interface ProxyWork {
  access: (id: string) => Promise<ProxyAccess>
  resolve: (host: string) => Promise<string[]>
  // 返回取消函数。不能在返回之前调用 events
  send: (hop: Hop, events: HopEvents) => () => void
  // Router.push
  push: (token: string, type: string, id: string, data: string) => boolean
  // Bridge.drained
  drained: (token: string) => Promise<void> | undefined
  encode: (data: ArrayBuffer) => string
  // 浏览器会自动带上的请求头
  defaults: () => Header[]
  later: (run: () => void, ms: number) => () => void
  // 记录原因，不含网址
  failed: (reason: string) => void
  // MatchPattern.matchesPattern
  matches: (pattern: string, url: string) => boolean
}

// ProxyPolicy.ets 和 HeaderRules.ets 里的同名函数
export interface ProxyRules {
  proxyProblem: (url: string, hosts: string[], matches: (pattern: string, url: string) => boolean) => ProxyProblem
  proxyTarget: (url: string) => ProxyTarget | undefined
  privateAddress: (ip: string) => boolean
  resolveRedirect: (from: string, location: string) => string
  sendableHeaders: (given: string[][]) => Header[]
  applyHeaderRules: (rules: HeaderRule[], url: string, headers: Header[]) => Header[]
}

interface Job {
  token: string
  id: string
  // 已取消或已结束，之后的事件都忽略
  isOver: boolean
  // 内容可能先于应答全部到达，这时已结束但仍要应答，所以和 isOver 分开
  isCancelled: boolean
  // 停下正在进行的一步，没有时什么都不做
  stop: (reason: string) => void
}

interface Head {
  status: number
  headers: string[][]
}

const MAX_REDIRECTS = 10
const MAX_BYTES = 20 * 1024 * 1024
// 每个会话同时进行的
const MAX_JOBS = 200
const RESOLVE_TIME = 15000
const REDIRECTS = [301, 302, 303, 307, 308]
const CANCELLED = 'cancelled'
// 告诉网页的，原因只写在日志里
const BROKEN = 'The connection was interrupted.'

function headerValue(headers: string[][], name: string): string | undefined {
  return headers.find((pair: string[]): boolean => pair[0].toLowerCase() === name)?.[1]
}

function isRedirect(head: Head): boolean {
  return REDIRECTS.indexOf(head.status) >= 0 && headerValue(head.headers, 'location') !== undefined
}

function withoutHash(url: string): string {
  const hash = url.indexOf('#')
  return hash < 0 ? url : url.substring(0, hash)
}

export class ProxyFetch implements NetworkWork {
  private readonly work: ProxyWork
  private readonly rules: ProxyRules
  private jobs: Job[] = []

  constructor(work: ProxyWork, rules: ProxyRules) {
    this.work = work
    this.rules = rules
  }

  async fetch(session: Session, request: ProxyRequest): Promise<ProxyResponse> {
    const own = this.jobs.filter((job: Job): boolean => job.token === session.token)
    if (own.length >= MAX_JOBS || own.some((job: Job): boolean => job.id === request.id)) {
      throw new Error('too many requests')
    }
    const job: Job = { token: session.token, id: request.id, isOver: false, isCancelled: false, stop: (): void => {} }
    this.jobs = this.jobs.concat([job])
    try {
      return await this.follow(job, session.extensionId, request)
    } catch (error) {
      const reason = (error as Error).message
      this.finish(job, reason)
      if (reason !== CANCELLED) {
        this.work.failed(reason)
      }
      throw new Error(reason)
    }
  }

  cancel(token: string, id: string): void {
    this.jobs.filter((job: Job): boolean => job.token === token && job.id === id)
      .forEach((job: Job): void => this.finish(job, CANCELLED))
  }

  closed(token: string): void {
    this.jobs.filter((job: Job): boolean => job.token === token)
      .forEach((job: Job): void => this.finish(job, CANCELLED))
  }

  private finish(job: Job, reason: string): void {
    this.jobs = this.jobs.filter((item: Job): boolean => item !== job)
    if (!job.isOver) {
      job.isOver = true
      job.isCancelled = reason === CANCELLED
      job.stop(reason)
    }
  }

  // 每次等待之后都要调用：期间可能已取消
  private check(job: Job): void {
    if (job.isCancelled) {
      throw new Error(CANCELLED)
    }
  }

  private async follow(job: Job, extensionId: string, request: ProxyRequest): Promise<ProxyResponse> {
    const access = await this.work.access(extensionId)
    this.check(job)
    let url = withoutHash(request.url)
    let method = request.method
    let body = request.body
    let headers = this.rules.sendableHeaders(request.headers)
    for (let count = 0; count <= MAX_REDIRECTS; count++) {
      const target = this.allowed(url, access.hosts)
      const hop: Hop = {
        url: target.url, host: target.host, port: target.port, addresses: await this.addresses(target), method: method,
        headers: this.rules.applyHeaderRules(access.rules, target.url, this.complete(headers, method, extensionId)), body: body
      }
      this.check(job)
      const head = await this.send(job, hop)
      this.check(job)
      if (!isRedirect(head)) {
        return this.response(head.status, url, head.headers)
      }
      this.stopHop(job)
      if (request.redirect !== 'follow') {
        return this.unfollowed(job, request.redirect, url)
      }
      const next = this.rules.resolveRedirect(url, headerValue(head.headers, 'location') ?? '')
      if ((head.status === 303 && method !== 'HEAD') || (head.status <= 302 && method === 'POST')) {
        method = 'GET'
        body = undefined
        headers = headers.filter((header: Header): boolean => !header.name.startsWith('content-'))
      }
      if (this.site(next) !== this.site(url)) {
        headers = headers.filter((header: Header): boolean => header.name !== 'authorization')
      }
      url = next
    }
    throw new Error('too many redirects')
  }

  private response(status: number, url: string, headers: string[][]): ProxyResponse {
    const response: ProxyResponse = {
      status: status, statusText: '', url: url,
      headers: headers.filter((pair: string[]): boolean => !/^set-cookie2?$/i.test(pair[0]))
    }
    return response
  }

  // 与浏览器相同，不说明要跳到哪里
  private unfollowed(job: Job, redirect: string, url: string): ProxyResponse {
    if (redirect === 'error') {
      throw new Error('unexpected redirect')
    }
    this.finish(job, '')
    return this.response(0, url, [])
  }

  private site(url: string): string {
    const target = this.rules.proxyTarget(url)
    return target === undefined ? '' : target.scheme + '://' + target.host + ':' + target.port
  }

  private allowed(url: string, hosts: string[]): ProxyTarget {
    const problem = this.rules.proxyProblem(url, hosts, this.work.matches)
    const target = this.rules.proxyTarget(url)
    if (problem !== '' || target === undefined) {
      throw new Error('address refused: ' + problem)
    }
    return target
  }

  private async addresses(target: ProxyTarget): Promise<string[]> {
    if (target.isAddress) {
      return []
    }
    const found = await this.resolve(target.host)
    // 只要有一个不允许就全部不用：连接时用哪个由系统决定
    if (found.length === 0 || found.some((ip: string): boolean => this.rules.privateAddress(ip))) {
      throw new Error(found.length === 0 ? 'name not found' : 'address refused: private')
    }
    return found
  }

  private resolve(host: string): Promise<string[]> {
    return new Promise<string[]>((resolve: (list: string[]) => void, reject: (error: Error) => void): void => {
      const stop = this.work.later((): void => reject(new Error('name lookup timeout')), RESOLVE_TIME)
      this.work.resolve(host).then((list: string[]): void => {
        stop()
        resolve(list)
      }, (): void => {
        stop()
        reject(new Error('name lookup failed'))
      })
    })
  }

  private complete(headers: Header[], method: string, extensionId: string): Header[] {
    const origin: Header = { name: 'origin', value: 'chrome-extension://' + extensionId }
    const added = this.work.defaults().concat(/^(GET|HEAD)$/i.test(method) ? [] : [origin])
    return added.filter((item: Header): boolean => !headers.some((header: Header): boolean => header.name === item.name))
      .concat(headers)
  }

  // 收到响应头时结束。不是重定向时，之后的内容直接推送给网页
  private send(job: Job, hop: Hop): Promise<Head> {
    return new Promise<Head>((resolve: (head: Head) => void, reject: (error: Error) => void): void => {
      let isAnswered = false
      let isWanted = false
      let size = 0
      const cancel = this.work.send(hop, {
        replied: (status: number, headers: string[][]): void => {
          const head: Head = { status: status, headers: headers }
          isAnswered = true
          isWanted = !isRedirect(head)
          if (isWanted && hop.method !== 'HEAD' && Number(headerValue(headers, 'content-length')) > MAX_BYTES) {
            reject(new Error('response too large'))
          } else {
            resolve(head)
          }
        },
        received: (data: ArrayBuffer): Promise<void> | void => {
          size += data.byteLength
          if (job.isOver || !isWanted) {
            return undefined
          }
          if (size > MAX_BYTES) {
            this.broken(job, 'response too large')
          } else if (!this.work.push(job.token, 'fetch.data', job.id, this.work.encode(data))) {
            this.finish(job, CANCELLED)
          }
          // 结束后没有要等的
          return job.isOver ? undefined : this.work.drained(job.token)
        },
        ended: (error: string): void => {
          if (!isAnswered) {
            reject(new Error(error === '' ? 'no response' : error))
          } else if (!job.isOver && isWanted) {
            this.done(job, error)
          }
        }
      })
      job.stop = (reason: string): void => {
        reject(new Error(reason))
        cancel()
      }
    })
  }

  private stopHop(job: Job): void {
    const stop = job.stop
    job.stop = (): void => {}
    stop('')
  }

  private broken(job: Job, reason: string): void {
    this.finish(job, reason)
    this.work.failed(reason)
    this.work.push(job.token, 'fetch.end', job.id, BROKEN)
  }

  private done(job: Job, error: string): void {
    // 已经结束，不用再取消
    job.stop = (): void => {}
    if (error !== '') {
      this.broken(job, error)
      return
    }
    this.finish(job, '')
    this.work.push(job.token, 'fetch.end', job.id, '')
  }
}
