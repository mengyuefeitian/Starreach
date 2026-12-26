// 扩展自己的页面和后台里的 fetch 和 XMLHttpRequest：发往 http、https 网站的由原生侧代发，不受 CORS 限制，也不带 Cookie；
// 包内文件、blob:、data: 仍由系统处理。由 buildPageShim 放在垫片之后、扩展脚本之前运行，不会进入网页。
// 协议见 NativeHandlers.ets 的“代发请求”。能去哪些地址由原生侧判断，这里不重复。
//
// 与浏览器的不同：
// - 请求体最多约 3 MB，响应最多 20 MB，超过时失败。statusText 总是空的。
// - mode、credentials、cache、referrer 不起作用；带 integrity 的请求直接失败，不能当作已核对。
// - Worker 里仍是系统的 fetch，受 CORS 限制。XMLHttpRequest 不支持同步代发和 upload 的事件。
(function (network) {
  'use strict'
  const { ask, tell, receive } = network
  const W = window
  const fetch0 = W.fetch, Xhr0 = W.XMLHttpRequest
  const NO_CONTENT = [204, 205, 304]
  const CHUNK = 0x8000
  const jobs = new Map()
  let last = 0

  const isWeb = address => /^https?:/i.test(address)
  const failed = () => new TypeError('Failed to fetch')
  const encode = bytes => {
    let text = ''
    for (let at = 0; at < bytes.length; at += CHUNK) text += String.fromCharCode.apply(null, bytes.subarray(at, at + CHUNK))
    return btoa(text)
  }
  const decode = text => {
    const raw = atob(text)
    const bytes = new Uint8Array(raw.length)
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
    return bytes
  }

  receive({
    data: (id, text) => jobs.get(id)?.data(decode(text)),
    end: (id, error) => jobs.get(id)?.end(error),
    // 会话结束，原生侧已取消全部请求
    lost: () => [...jobs.values()].forEach(job => job.end('closed'))
  })

  // 有些属性不能通过构造函数指定。clone 出来的也要有
  const shaped = (response, values) => {
    const define = (name, value) => Object.defineProperty(response, name, { value, configurable: true })
    Object.keys(values).forEach(name => define(name, values[name]))
    define('clone', () => shaped(Response.prototype.clone.call(response), values))
    return response
  }
  const toResponse = (head, stream, request) => {
    const url = head.url
    if (head.status === 0) return shaped(new Response(null), { type: 'opaqueredirect', status: 0, ok: false, url })
    const headers = new Headers()
    for (const [name, value] of head.headers) {
      try { headers.append(name, value) } catch { /* 网站给的名字或内容不合规则，跳过 */ }
    }
    const isEmpty = request.method === 'HEAD' || NO_CONTENT.includes(head.status)
    return shaped(new Response(isEmpty ? null : stream, { status: head.status, statusText: head.statusText, headers }),
      { type: 'basic', url, redirected: url !== request.url.split('#')[0] })
  }

  const proxied = async request => {
    const { signal, method } = request
    signal.throwIfAborted()
    if (request.integrity) throw failed()
    const content = request.body === null ? undefined : encode(new Uint8Array(await request.arrayBuffer()))
    signal.throwIfAborted()
    const id = String(++last)
    return new Promise((resolve, reject) => {
      let output
      const finish = () => {
        jobs.delete(id)
        signal.removeEventListener('abort', abort)
      }
      const stop = () => {
        finish()
        tell('fetch.cancel', { id })
      }
      const fail = error => {
        if (!jobs.has(id)) return
        finish()
        output.error(error)
        reject(error)
      }
      const abort = () => {
        tell('fetch.cancel', { id })
        fail(signal.reason)
      }
      const stream = new ReadableStream({ start: controller => { output = controller }, cancel: () => { if (jobs.has(id)) stop() } })
      jobs.set(id, {
        data: bytes => output.enqueue(bytes),
        end: error => {
          if (error !== '') return fail(failed())
          finish()
          output.close()
        }
      })
      signal.addEventListener('abort', abort)
      const data = { url: request.url, method, headers: [...request.headers], body: content, redirect: request.redirect }
      ask('fetch', { id }, JSON.stringify(data)).then(outcome => {
        if (!outcome.ok) throw failed()
        const head = JSON.parse(outcome.data)
        // 没有跟随的重定向，之后不会有推送
        if (head.status === 0) finish()
        try { resolve(toResponse(head, stream, request)) } catch (error) {
          // 状态码超出浏览器允许的范围等，原生侧还在接收
          if (jobs.has(id)) tell('fetch.cancel', { id })
          throw error
        }
      }).catch(() => {
        fail(failed())
        reject(failed())
      })
    })
  }

  W.fetch = function fetch(input, init) {
    try {
      const address = input instanceof Request ? input.url : new URL(String(input), W.document.baseURI).href
      return isWeb(address) ? proxied(new Request(input instanceof Request ? input : address, init)) : fetch0.call(W, input, init)
    } catch (error) { return Promise.reject(error) }
  }

  const wrongState = () => new DOMException('The object is in an invalid state.', 'InvalidStateError')
  const charsetOf = type => {
    const label = /charset="?([^\s";]+)/i.exec(type)?.[1] ?? 'utf-8'
    try { return new TextDecoder(label) } catch { return new TextDecoder() }
  }

  // open 决定这一次由谁处理：#job 为空时全部交给系统
  W.XMLHttpRequest = class XMLHttpRequest extends Xhr0 {
    #job

    open(method, url, isAsync = true, ...rest) {
      const { href } = new URL(String(url), W.document.baseURI)
      if (isWeb(href) && !isAsync) throw new DOMException('Synchronous requests to websites are not supported.', 'InvalidAccessError')
      const before = this.#job
      this.#job = undefined
      if (before !== undefined) before.stop()
      if (!isWeb(href)) return super.open(method, url, isAsync, ...rest)
      const aborter = new AbortController()
      const { method: name } = new Request(href, { method })
      const job = {
        method: name, href, headers: new Headers(), aborter, state: 0, isSent: false, isOver: false, timer: 0, type: undefined,
        response: undefined, chunks: [], size: 0, total: 0, text: '', decoder: undefined, result: undefined
      }
      job.stop = () => {
        job.isOver = true
        clearTimeout(job.timer)
        aborter.abort()
      }
      this.#job = job
      this.#change(job, 1)
    }

    setRequestHeader(name, value) {
      const job = this.#job
      if (job === undefined) return super.setRequestHeader(name, value)
      if (job.state !== 1 || job.isSent) throw wrongState()
      job.headers.append(name, value)
    }

    overrideMimeType(type) {
      if (this.#job === undefined) return super.overrideMimeType(type)
      this.#job.type = String(type)
    }

    send(body) {
      const job = this.#job
      if (job === undefined) return super.send(body)
      if (job.state !== 1 || job.isSent) throw wrongState()
      const hasBody = body !== undefined && body !== null && job.method !== 'GET' && job.method !== 'HEAD'
      const request = new Request(job.href, {
        method: job.method, headers: job.headers, body: hasBody ? body : undefined, signal: job.aborter.signal
      })
      job.isSent = true
      if (this.timeout > 0) job.timer = setTimeout(() => this.#fail(job, 'timeout'), this.timeout)
      this.#notify(job, 'loadstart')
      if (!job.isOver) this.#load(job, request).catch(() => this.#fail(job, 'error'))
    }

    abort() {
      const job = this.#job
      if (job === undefined) return super.abort()
      if (job.isSent) this.#fail(job, 'abort')
      if (this.#job === job && job.state === 4) job.state = 0
    }

    async #load(job, request) {
      const response = await proxied(request)
      if (job.isOver) return
      const type = job.type ?? response.headers.get('content-type') ?? ''
      job.response = response
      job.decoder = charsetOf(type)
      job.type = type
      // 压缩过的内容，长度对不上
      job.total = response.headers.has('content-encoding') ? 0 : Number(response.headers.get('content-length')) || 0
      this.#change(job, 2)
      const isBinary = this.responseType === 'arraybuffer' || this.responseType === 'blob'
      const reader = response.body?.getReader()
      while (reader !== undefined && !job.isOver) {
        const { done, value } = await reader.read()
        if (done || job.isOver) break
        job.chunks.push(value)
        job.size += value.length
        if (!isBinary) job.text += job.decoder.decode(value, { stream: true })
        this.#change(job, 3)
        if (!job.isOver) this.#notify(job, 'progress')
      }
      if (job.isOver) return
      job.text += job.decoder.decode()
      job.isOver = true
      clearTimeout(job.timer)
      this.#change(job, 4)
      this.#notify(job, 'load')
      this.#notify(job, 'loadend')
    }

    #fail(job, type) {
      if (job.isOver) return
      job.stop()
      Object.assign(job, { response: undefined, chunks: [], size: 0, total: 0, text: '' })
      this.#change(job, 4)
      this.#notify(job, type)
      this.#notify(job, 'loadend')
    }

    // 监听者可能在事件里重新 open，之后旧请求的事件不再触发
    #change(job, state) {
      job.state = state
      if (this.#job === job) this.dispatchEvent(new Event('readystatechange'))
    }

    #notify(job, type) {
      if (this.#job !== job) return
      this.dispatchEvent(new ProgressEvent(type, { lengthComputable: job.total > 0, loaded: job.size, total: job.total }))
    }

    getResponseHeader(name) {
      return this.#job === undefined ? super.getResponseHeader(name) : this.#job.response?.headers.get(name) ?? null
    }

    getAllResponseHeaders() {
      return this.#job === undefined ? super.getAllResponseHeaders() :
        [...this.#job.response?.headers ?? []].map(([name, value]) => `${name}: ${value}\r\n`).join('')
    }

    get readyState() { return this.#job === undefined ? super.readyState : this.#job.state }
    get status() { return this.#job === undefined ? super.status : this.#job.response?.status ?? 0 }
    get statusText() { return this.#job === undefined ? super.statusText : this.#job.response?.statusText ?? '' }
    get responseURL() { return this.#job === undefined ? super.responseURL : this.#job.response?.url ?? '' }

    get responseText() {
      if (this.#job === undefined) return super.responseText
      if (this.responseType !== '' && this.responseType !== 'text') throw wrongState()
      return this.#job.text
    }

    get responseXML() {
      const job = this.#job
      if (job === undefined) return super.responseXML
      if (this.responseType !== '' && this.responseType !== 'document') throw wrongState()
      return job.state === 4 && job.response !== undefined ? this.#document(job) : null
    }

    get response() {
      const job = this.#job
      if (job === undefined) return super.response
      const kind = this.responseType
      if (kind === '' || kind === 'text') return job.text
      if (job.state !== 4 || job.response === undefined) return null
      // 每次读取都是同一个对象
      if (job.result === undefined) job.result = kind === 'document' ? this.#document(job) : this.#convert(job, kind)
      return job.result
    }

    #convert(job, kind) {
      const blob = new Blob(job.chunks, { type: job.type })
      if (kind === 'blob') return blob
      if (kind === 'json') {
        try { return JSON.parse(job.text) } catch { return null }
      }
      const bytes = new Uint8Array(job.size)
      let at = 0
      for (const chunk of job.chunks) {
        bytes.set(chunk, at)
        at += chunk.length
      }
      return bytes.buffer
    }

    #document(job) {
      const type = job.type.split(';')[0].trim().toLowerCase()
      const isXml = type === '' || /[/+]xml$/.test(type)
      if (!isXml && (type !== 'text/html' || this.responseType !== 'document')) return null
      const made = new DOMParser().parseFromString(job.text, isXml ? 'text/xml' : 'text/html')
      return made.querySelector('parsererror') === null ? made : null
    }
  }
})
