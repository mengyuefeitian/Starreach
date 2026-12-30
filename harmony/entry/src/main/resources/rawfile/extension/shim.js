// 扩展看到的 chrome 对象。同一份源码用于网页里的页面脚本和扩展自己的页面，约定见 Injection.ets，
// 传输格式见 Bridge.ets，各方法的参数见 NativeHandlers.ets，存储的格式见 StorageArea.ets。
//
// - 网页里：由 buildInjection 放进注入脚本，调用方是 page，只有 runtime、storage、i18n。
// - 扩展页面和后台：由 buildPageShim 生成一段可直接运行的脚本，调用方是 extension，接口齐全。
//   kind 为 offscreen 时只有 runtime，与 Chrome 相同。background、offscreen 在脚本都执行过之后通知原生侧（page.ready）。
//
// 网页有敌意，而且握手之后随时会改写内置函数，所以：
// - 只用开头保存的函数和语法本身，不调用原型上的方法，不用 for...of、数组解构和展开；内部的表都没有原型。
// - 密钥和令牌只作为原生方法的直接参数，不放进任何对象、Promise 或错误信息。
// - 所有 Promise 都经过 promised、after 建立，不会用到网页放在 Promise 原型上的 then 和 constructor。
// - 推送的内容认不出时忽略。
//
// 与原生侧之间只传文本：不把函数交给桥，也不等待它的返回值（await 会把函数交过去），否则网页离开后不能释放。
// 结果和推送都排在原生侧，由一个一直不结束的请求（门铃）通知来取，见 Bridge.ets。
//
// 已知限制：
// - 网页给 Object、Array 的原型加了 toJSON 时（旧版 Prototype.js），消息和存储的内容会被它改变。
// - 语言规定用一个对象完成 Promise 时要读取它的 then，网页在 Object.prototype 上装 getter 仍能看到这个对象。
//   扩展自己再用 catch、async 等产生的 Promise 也不受这里保护。
// - 没有处理的 lastError 不在控制台提示。i18n.detectLanguage 只看文字种类和常用词，见该处的说明。
// - 监听者返回 Promise 时，得到的值作为回复，undefined 按不回复处理；Chrome 144 不看返回的 Promise。
//   有监听者返回 true 时只等 sendResponse，与 Chrome 相同。
(function (key, kind, pass) {
  'use strict'
  const W = window
  const bridge = W.starreachExtension
  if (!bridge) return undefined
  const openNative = bridge.open, moduleUrlNative = bridge.moduleUrl, callNative = bridge.call
  const takeNative = bridge.take, renewNative = bridge.renewBell
  const apply = Reflect.apply, define = Reflect.defineProperty, describe = Reflect.getOwnPropertyDescriptor
  const parse = JSON.parse, stringify = JSON.stringify
  const keysOf = Object.keys, hasOwn = Object.hasOwn, isArray = Array.isArray, isInteger = Number.isSafeInteger
  const Promise0 = Promise, then = Promise.prototype.then, Error0 = Error, TypeError0 = TypeError, String0 = String
  const sliceText = String.prototype.slice, findText = String.prototype.indexOf
  const output = console, logError = console.error
  const listen = W.addEventListener, unlisten = W.removeEventListener
  const ArrayBuffer0 = ArrayBuffer, BYTES_PER_CHARACTER = 2
  // 与 Resources.ets 的 MAX_UNUSED_MODULES 相同
  const MAX_ISSUED = 256
  const MAX_RUNS = 100
  // 门铃至少接上这么久才算连得上，否则一接上就断时会不停地重连
  const STABLE_MS = 5000
  // 有调用在等，这么久没有动静就自己去取一次
  const WATCH_MS = 25000
  const now = Date.now, startTimer = W.setTimeout, bodyOf = describe(W.Response.prototype, 'body').get
  const readerOf = W.ReadableStream.prototype.getReader, readNext = W.ReadableStreamDefaultReader.prototype.read

  // 网页脚本运行之前的 fetch。门铃用它，也交给扩展的页面脚本：扩展常在网页里改写 window.fetch，
  // 页面脚本自己的请求再经过改写的版本会不停地触发自己。再次注入时换成第一份保存的，见“一次性模块”
  let fetch0 = W.fetch

  const NO_RECEIVER = 'Could not establish connection. Receiving end does not exist.'
  const CLOSED = 'The message port closed before a response was received.'
  const INVALIDATED = 'Extension context invalidated.'
  // 有监听者但都不回复：回调写法要有 lastError，Promise 写法得到 undefined
  const NONE = { __proto__: null }

  const report = error => { try { apply(logError, output, ['[extension]', error]) } catch {} }
  const slice = (text, from, to) => apply(sliceText, text, [from, to])
  const find = (text, part) => apply(findText, text, [part])
  // 用定义而不是赋值：网页可能在原型上装了 setter，名字也可能是 __proto__
  const put = (target, name, value) =>
    define(target, name, { __proto__: null, value, writable: true, enumerable: true, configurable: true })
  const list = () => ({ __proto__: null, length: 0 })
  const append = (items, item) => { items[items.length] = item; items.length++ }
  const without = (items, item) => {
    const rest = list()
    for (let i = 0; i < items.length; i++) if (items[i] !== item) append(rest, items[i])
    return rest
  }
  // 接在 Promise 后面时，语言会读取它的 constructor，await 和 resolve 还会读取 then，都可能取到网页放的函数。
  // 所以直接放在它自己上：constructor 为空时使用内置的 Promise。
  const sealed = promise => {
    define(promise, 'constructor', { __proto__: null, value: undefined, writable: true, configurable: true })
    define(promise, 'then', { __proto__: null, value: then, writable: true, configurable: true })
    return promise
  }
  const promised = run => sealed(new Promise0(run))
  const after = (promise, done, failed) => sealed(apply(then, promise, [done, failed]))
  const isObject = value => typeof value === 'object' && value !== null

  // undefined 用空文本表示，JSON 文本不会是空的
  const encode = value => {
    const text = stringify(value)
    return text === undefined ? '' : text
  }
  const decode = text => text === '' ? undefined : parse(text)
  const jsonList = names => {
    let text = ''
    for (let i = 0; i < names.length; i++) text += (i === 0 ? '' : ',') + stringify(names[i])
    return '[' + text + ']'
  }

  // ---- 会话 ----
  let token = ''

  const handshake = () => {
    const text = apply(openNative, bridge, [key])
    if (typeof text !== 'string' || text === '') return undefined
    const cut = find(text, '\n')
    const head = parse(slice(text, 0, cut))
    if (head.ok !== true || typeof head.token !== 'string') return undefined
    token = head.token
    return { __proto__: null, head, data: slice(text, cut + 1) }
  }

  // 还没有结果的调用：编号 → 完成它的函数。编号不重复，换了会话也不会混淆
  let calls = { __proto__: null }
  // 没有原型：Promise 会读取结果的 then
  const invalid = () => ({ __proto__: null, ok: false, code: 'session', error: INVALIDATED, data: '' })
  const ask = (method, args, data) => promised(resolve => {
    const ticket = token === '' ? '' : apply(callNative, bridge, [token, method, stringify(args), data])
    if (typeof ticket !== 'string' || ticket === '') resolve(invalid())
    else {
      calls[ticket] = resolve
      watch()
    }
  })
  const answered = (ticket, text, data) => {
    const resolve = calls[ticket]
    if (resolve === undefined) return
    delete calls[ticket]
    const head = parse(text)
    resolve({ __proto__: null, ok: head.ok === true, code: head.code, error: head.error, data })
  }
  const failCalls = () => {
    const waiting = calls
    const tickets = keysOf(waiting)
    calls = { __proto__: null }
    for (let i = 0; i < tickets.length; i++) waiting[tickets[i]](invalid())
  }
  // 不关心结果的调用
  const tell = (method, args, data = '') => { after(ask(method, args, data), undefined, () => {}) }
  const data = outcome => {
    if (!outcome.ok) throw new Error0(outcome.error)
    return outcome.data
  }
  const request = (method, args, text) => after(ask(method, args, text), outcome => decode(data(outcome)))

  // ---- 回调和 Promise 两种写法 ----
  let lastError

  const withError = (message, run) => {
    const before = lastError
    lastError = message === undefined ? undefined : { message }
    try { run() } catch (error) { report(error) } finally { lastError = before }
  }
  const messageOf = error => {
    try { return String0(isObject(error) && typeof error.message === 'string' ? error.message : error) } catch { return 'Unknown error.' }
  }
  // run 收到去掉回调之后的参数，返回值或 Promise；抛错等于失败
  const method = run => function (...args) {
    const last = args.length - 1
    const callback = typeof args[last] === 'function' ? args[last] : undefined
    if (callback !== undefined) args.length = last
    const result = promised(resolve => resolve(run(args)))
    if (callback === undefined) return after(result, value => value === NONE ? undefined : value)
    after(result,
      value => withError(value === NONE ? CLOSED : undefined, () => value === NONE || value === undefined ? callback() : callback(value)),
      error => withError(messageOf(error), () => callback())
    )
  }

  // ---- 事件 ----
  const channels = { __proto__: null }
  // 几个事件可以共用一个原生订阅：第一个监听者加入时订阅，最后一个离开时取消
  const channel = name => {
    if (channels[name] === undefined) channels[name] = { __proto__: null, count: 0 }
    return {
      __proto__: null,
      add: () => { if (channels[name].count++ === 0) tell('events.listen', { __proto__: null, event: name, on: true }) },
      remove: () => { if (--channels[name].count === 0) tell('events.listen', { __proto__: null, event: name, on: false }) }
    }
  }
  const fires = new WeakMap(), getFire = fires.get, setFire = fires.set
  // 没有 remote 的事件可以订阅，但不会触发
  const event = remote => {
    let listeners = list()
    const has = listener => {
      for (let i = 0; i < listeners.length; i++) if (listeners[i] === listener) return true
      return false
    }
    const made = {
      addListener(listener) {
        if (typeof listener !== 'function') throw new TypeError0('Invalid listener.')
        if (has(listener)) return
        append(listeners, listener)
        if (remote !== undefined) remote.add()
      },
      removeListener(listener) {
        if (!has(listener)) return
        listeners = without(listeners, listener)
        if (remote !== undefined) remote.remove()
      },
      hasListener: listener => has(listener),
      hasListeners: () => listeners.length > 0
    }
    // 一个监听者抛错不影响其他监听者；each 收到各自的返回值
    apply(setFire, fires, [made, (args, each) => {
      const now = listeners
      const count = now.length
      for (let i = 0; i < count; i++) {
        try {
          const value = apply(now[i], undefined, args)
          if (each !== undefined) each(value)
        } catch (error) { report(error) }
      }
      return count
    }])
    return made
  }
  const fire = (target, args, each) => apply(getFire, fires, [target])(args, each)

  // ---- 长连接 ----
  let portsById = { __proto__: null }, portsByRef = { __proto__: null }
  let lastRef = 0

  const makePort = (name, sender, ref) => {
    const state = { __proto__: null, id: -1, ref, open: true, queue: list(), port: undefined }
    const port = {
      name,
      onMessage: event(),
      onDisconnect: event(),
      postMessage(message) {
        if (!state.open) throw new Error0('Attempting to use a disconnected port object')
        const text = encode(message)
        if (state.id < 0) append(state.queue, text)
        else post(state, text)
      },
      disconnect() {
        if (!state.open) return
        closePort(state)
        if (state.id >= 0) tell('port.close', { __proto__: null, port: state.id })
      }
    }
    if (sender !== undefined) port.sender = sender
    state.port = port
    if (ref !== undefined) portsByRef[ref] = state
    return state
  }
  const post = (state, text) => {
    after(ask('port.post', { __proto__: null, port: state.id }, text), outcome => {
      if (!outcome.ok && outcome.code !== 'closed') report(outcome.error)
    }, report)
  }
  // 编号来自应答，或先一步到达的推送。得知之前的消息先排队
  const identify = (state, id) => {
    if (state.id >= 0 || !isInteger(id)) return
    state.id = id
    if (state.open) portsById[id] = state
    for (let i = 0; i < state.queue.length; i++) post(state, state.queue[i])
    state.queue = list()
    if (!state.open) tell('port.close', { __proto__: null, port: id })
  }
  const closePort = state => {
    state.open = false
    if (state.id >= 0) delete portsById[state.id]
    if (state.ref !== undefined) delete portsByRef[state.ref]
  }
  const disconnected = (state, error) => {
    if (!state.open) return
    closePort(state)
    withError(error, () => fire(state.port.onDisconnect, [state.port]))
  }
  const connect = (name, how, args) => {
    const state = makePort(name, undefined, ++lastRef)
    args.name = name
    args.ref = state.ref
    after(ask(how, args, ''), outcome => {
      if (outcome.ok) identify(state, +outcome.data)
      else disconnected(state, outcome.error)
    }, error => disconnected(state, messageOf(error)))
    return state.port
  }
  const nameOf = info => isObject(info) && info.name !== undefined ? String0(info.name) : ''

  // ---- 原生侧的推送 ----
  // 还没有回复的消息，用来回答 ping
  let jobs = { __proto__: null }

  const acknowledge = (id, later) => tell('message.ack', { __proto__: null, id, later })
  const readSender = sender => {
    if (!isObject(sender)) return {}
    if (sender.documentId !== undefined) put(sender, 'documentLifecycle', 'active')
    return sender
  }
  const answer = (id, value) => {
    let text
    try { text = encode(value) } catch (error) {
      report(error)
      acknowledge(id, false)
      return
    }
    // 没发出去时要说明不回复了，否则发送方一直等
    after(ask('message.reply', { __proto__: null, id }, text), outcome => {
      if (!outcome.ok && outcome.code !== 'closed') acknowledge(id, false)
    }, () => acknowledge(id, false))
  }
  const received = (id, message, sender) => {
    let done = false, forever = false, promises = 0, started = false
    const finish = () => {
      done = true
      delete jobs[id]
    }
    const respond = value => {
      if (done) return
      finish()
      answer(id, value)
    }
    const settle = () => {
      promises--
      if (started && !done && !forever && promises === 0) {
        finish()
        acknowledge(id, false)
      }
    }
    fire(runtime.onMessage, [message, sender, respond], value => {
      if (value === true) forever = true
      else if (isObject(value) && typeof value.then === 'function') {
        promises++
        after(promised(resolve => resolve(value)), result => {
          if (result !== undefined && !forever) respond(result)
          settle()
        }, error => {
          report(error)
          settle()
        })
      }
    })
    started = true
    if (done) return
    if (forever || promises > 0) {
      jobs[id] = true
      acknowledge(id, true)
    } else {
      done = true
      acknowledge(id, false)
    }
  }

  const portOf = head => head.ref !== undefined ? portsByRef[head.ref] : portsById[head.port]
  // 代发请求的接收方，只有扩展自己的页面有，见 network.js
  let requests
  const pushes = {
    __proto__: null,
    message: (head, text) => {
      if (!isInteger(head.id)) return
      let message
      try { message = decode(text) } catch {
        acknowledge(head.id, false)
        return
      }
      received(head.id, message, readSender(head.sender))
    },
    ping: head => { if (isInteger(head.id)) acknowledge(head.id, jobs[head.id] === true) },
    connect: head => {
      if (!isInteger(head.port)) return
      const state = makePort(typeof head.name === 'string' ? head.name : '', readSender(head.sender), undefined)
      identify(state, head.port)
      if (fire(runtime.onConnect, [state.port]) === 0) state.port.disconnect()
    },
    port: (head, text) => {
      const state = portOf(head)
      if (state === undefined) return
      if (state.open) fire(state.port.onMessage, [decode(text), state.port])
      identify(state, head.port)
    },
    disconnect: head => {
      const state = portOf(head)
      if (state === undefined) return
      // 对方已断开，排队的消息不用再发
      state.id = head.port
      disconnected(state, undefined)
    },
    event: (head, text) => {
      if (head.event === 'storage.onChanged') storageChanged(text)
      else if (events[head.event] !== undefined) {
        const args = decode(text)
        if (isArray(args)) fire(events[head.event], args)
      }
    },
    'fetch.data': (head, text) => { if (requests !== undefined && typeof head.id === 'string') requests.data(head.id, text) },
    'fetch.end': (head, text) => { if (requests !== undefined && typeof head.id === 'string') requests.end(head.id, text) }
  }
  const deliver = (head, text) => {
    try {
      const value = parse(head)
      const handler = isObject(value) && typeof value.type === 'string' ? pushes[value.type] : undefined
      if (handler !== undefined) handler(value, text)
    } catch (error) { report(error) }
  }

  // ---- 门铃 ----
  // 每次换连接加一，旧连接上迟到的事件不再处理
  let bell = 0, failures = 0
  // 最近一次去取的时间，和有没有在计时
  let collected = now(), isWatching = false

  // 门铃可能没有送到。一段安静的时间里只取一次：扩展不回复的消息会一直没有结果
  const watch = () => {
    if (isWatching) return
    isWatching = true
    apply(startTimer, W, [() => {
      isWatching = false
      if (token === '' || keysOf(calls).length === 0) return
      if (now() - collected < WATCH_MS) watch()
      else try { collect() } catch (error) { report(error) }
    }, WATCH_MS])
  }
  const collect = () => {
    if (token === '') return
    collected = now()
    const text = apply(takeNative, bridge, [token])
    if (typeof text !== 'string' || text === '') {
      ended()
      return
    }
    const cut = find(text, '\n')
    const head = parse(slice(text, 0, cut))
    if (head.reset === true) startOver()
    let at = cut + 1
    for (let i = 0; i < head.items.length; i += 3) {
      const middle = at + head.items[i + 1], end = middle + head.items[i + 2]
      const first = slice(text, at, middle), second = slice(text, middle, end)
      at = end
      if (head.items[i] === 0) deliver(first, second)
      else answered(head.items[i], first, second)
    }
  }
  const connectBell = number => {
    const mine = ++bell
    let since
    const failed = () => {
      if (mine !== bell) return
      if (since !== undefined && now() - since >= STABLE_MS) failures = 0
      reconnect()
    }
    const guard = run => value => {
      if (mine !== bell) return
      try { run(value) } catch { failed() }
    }
    guard(() => {
      const options = { __proto__: null, cache: 'no-store', credentials: 'omit' }
      after(sealed(apply(fetch0, W, [BASE + '_starreach/wait/' + number, options])), guard(response => {
        since = now()
        const reader = apply(readerOf, apply(bodyOf, response, []), [])
        const wait = () => after(sealed(apply(readNext, reader, [])), guard(result => {
          if (result.done) {
            failed()
            return
          }
          // 内容处理不了时不影响连接
          try { collect() } catch (error) { report(error) }
          if (mine === bell) wait()
        }), failed)
        wait()
      }), failed)
    })()
  }
  // 连接断开、被拒绝或号码被别人用掉。一直连不上时也定期取一次，间隔越来越长
  const reconnect = () => {
    const mine = ++bell
    let delay = failures === 0 ? 100 : 1000
    for (let i = 1; i < failures && delay < 30000; i++) delay = delay > 15000 ? 30000 : delay * 2
    failures++
    apply(startTimer, W, [() => {
      if (mine !== bell || token === '') return
      const number = apply(renewNative, bridge, [token])
      if (typeof number !== 'string' || number === '') {
        ended()
        return
      }
      try { collect() } catch (error) { report(error) }
      if (mine === bell && token !== '') connectBell(number)
    }, delay])
  }

  // ---- 握手 ----
  const opened = handshake()
  if (opened === undefined) return undefined
  const ID = opened.head.extensionId
  const isPage = opened.head.caller !== 'extension'
  const start = parse(opened.data)
  const manifestText = stringify(start.manifest)
  const granted = { __proto__: null }
  for (let i = 0; isArray(start.manifest.permissions) && i < start.manifest.permissions.length; i++) {
    granted[start.manifest.permissions[i]] = true
  }
  const modules = { __proto__: null }
  if (isPage) for (let i = 0; i < start.modules.length; i++) modules[start.modules[i]] = true
  // 由原生侧触发的事件，storage.onChanged 除外
  const events = { __proto__: null }
  const remoteEvent = name => events[name] = event(channel(name))
  const BASE = 'starreach-extension://' + ID + '/'

  // ---- 建立接口用的小工具 ----
  const add = (target, names, make) => {
    let word = ''
    for (let i = 0; i <= names.length; i++) {
      if (i < names.length && names[i] !== ' ') word += names[i]
      else if (word !== '') {
        put(target, word, make(word))
        word = ''
      }
    }
    return target
  }
  // 'modifyHeaders' → { MODIFY_HEADERS: 'modifyHeaders' }
  const constants = names => {
    const made = {}
    add({ __proto__: null }, names, word => {
      let upper = ''
      for (let i = 0; i < word.length; i++) {
        const letter = word[i]
        const code = letter >= 'a' && letter <= 'z' ? LETTERS[letter] : letter
        upper += (letter >= 'A' && letter <= 'Z' && i > 0 && word[i - 1] >= 'a' ? '_' : '') + (letter === '-' ? '_' : code)
      }
      put(made, upper, word)
    })
    return made
  }
  const LETTERS = { __proto__: null }
  for (let i = 0; i < 26; i++) LETTERS['abcdefghijklmnopqrstuvwxyz'[i]] = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'[i]
  const refused = (space, name) => method(() => { throw new Error0('chrome.' + space + '.' + name + ' is not supported.') })
  // 第 2 步不支持的接口：quiet 是可以订阅但不触发的事件，failing 是返回失败的操作
  const unsupported = (space, target, quiet, failing) => {
    add(target, quiet, () => event())
    return add(target, failing, name => refused(space, name))
  }

  // ---- 一次性模块 ----
  // 网页调用 document.open() 后，系统在同一个 window 里再运行一次这段脚本，旧的取用函数和模块都还在，
  // 所以从第二次起名字和模块地址带上次数，见 Injection.ets 的 moduleAccessor
  let run = 1
  const accessorName = () => 'starreach_' + ID + (run === 1 ? '' : '_' + run)
  if (isPage) while (run <= MAX_RUNS && accessorName() in W) run++
  // 此时 window.fetch 可能已经改写过，要用第一份保存的。口令只用在这里：取用函数可能是网页放的，不能把密钥交给它
  if (run > 1) {
    fetch0 = undefined
    try { fetch0 = W['starreach_' + ID]('fetch', pass) } catch {}
  }
  if (run > MAX_RUNS || typeof fetch0 !== 'function') { tell('session.close', { __proto__: null }); return undefined }
  // 已经发出、还没有用过的地址
  const issued = { __proto__: null }
  const remember = address => {
    issued[address] = true
    const addresses = keysOf(issued)
    if (addresses.length > MAX_ISSUED) delete issued[addresses[0]]
  }
  let uncounted
  // V8 不计算脚本原文占的内存（内部每个字符 2 字节），很多个网页之后也不回收，所以让网页持有同样大的 ArrayBuffer，它会计算。
  // 没有写过的 ArrayBuffer 不占实际内存
  const countScript = bytes => {
    if (!isInteger(bytes)) return
    try { uncounted = { __proto__: null, before: uncounted, buffer: new ArrayBuffer0(bytes * BYTES_PER_CHARACTER) } } catch {}
  }
  // 地址后面会多出参数，见 Resources.ets 的 moduleParts 和 PreparedFiles.ets
  const isIssued = given => {
    if (typeof given !== 'string') return false
    const addresses = keysOf(issued)
    for (let i = 0; i < addresses.length; i++) {
      const address = addresses[i]
      if (given !== address && slice(given, 0, address.length + 1) !== address + '&') continue
      delete issued[address]
      return true
    }
    return false
  }
  // 三个步骤见 Injection.ets 的 moduleWrapper，只有 take 能得到 chrome
  let isOpen = false
  const useModule = (step, value) => {
    if (step === 'fetch') return typeof pass === 'string' && value === pass ? fetch0 : false
    // 模块导入的其他文件，和 document.open() 之后新的一份。都不影响放行
    if (step === 'count') { countScript(value); return false }
    if (step === 'replaced') { giveWay(value); return false }
    const allowed = step === 'take' && isOpen
    isOpen = step === 'open' && isIssued(value)
    if (allowed) countScript(value)
    return allowed
  }

  // ---- runtime ----
  const own = target => target === undefined || target === null || target === ID
  const runtime = {
    id: ID,
    getURL(path) {
      const text = String0(path)
      const name = text[0] === '/' ? slice(text, 1) : text
      // 网页里 import() 的模块拿不到注入闭包里的 chrome，要用一次性地址
      if (modules[name] === true && token !== '') {
        const address = apply(moduleUrlNative, bridge, [token, name])
        if (typeof address === 'string' && address !== '') {
          remember(address)
          return run === 1 ? address : address + '&starreach-run=' + run
        }
      }
      return BASE + name
    },
    getManifest: () => parse(manifestText),
    sendMessage: method(args => {
      // 与 Chrome 相同：去掉回调后有两个参数，且第一个是文本或为空时，它是扩展 ID
      const targeted = args.length > 2 ||
        (args.length === 2 && (typeof args[0] === 'string' || args[0] === null || args[0] === undefined))
      if (args.length === 0) throw new TypeError0('No message given.')
      if (targeted && !own(args[0])) throw new Error0(NO_RECEIVER)
      return send('runtime.sendMessage', { __proto__: null }, args[targeted ? 1 : 0])
    }),
    connect(target, info) {
      const options = isObject(target) ? target : info
      if (!isObject(target) && !own(target)) {
        const state = makePort(nameOf(options), undefined, undefined)
        after(promised(resolve => resolve()), () => disconnected(state, NO_RECEIVER))
        return state.port
      }
      return connect(nameOf(options), 'runtime.connect', { __proto__: null })
    },
    onMessage: event(channel('runtime.onMessage')),
    onConnect: event(channel('runtime.onConnect')),
    ContextType: constants('TAB POPUP BACKGROUND OFFSCREEN_DOCUMENT SIDE_PANEL DEVELOPER_TOOLS'),
    OnInstalledReason: constants('install update chrome_update shared_module_update')
  }
  define(runtime, 'lastError', { __proto__: null, get: () => lastError, enumerable: true, configurable: true })
  const send = (name, args, message) => after(ask(name, args, encode(message)), outcome => {
    const text = data(outcome)
    return outcome.code === 'none' ? NONE : decode(text)
  })

  // ---- storage ----
  // 内容是原生侧保存的 JSON 文本，可能是恶意网页写进去的，解析不了的键当作没有
  const readValue = (target, name, text) => {
    try { put(target, name, parse(text)) } catch {}
  }
  const requestedKeys = keys => {
    if (typeof keys === 'string') return [keys]
    if (!isObject(keys)) throw new TypeError0('Invalid keys.')
    const names = isArray(keys) ? keys : keysOf(keys)
    for (let i = 0; i < names.length; i++) if (typeof names[i] !== 'string') throw new TypeError0('Invalid keys.')
    return names
  }
  const everything = keys => keys === undefined || keys === null
  const readItems = (text, defaults) => {
    const cut = find(text, '\n')
    const rows = parse(slice(text, 0, cut))
    const items = {}
    if (isObject(defaults) && !isArray(defaults)) {
      const names = keysOf(defaults)
      for (let i = 0; i < names.length; i++) {
        const copy = encode(defaults[names[i]])
        if (copy !== '') put(items, names[i], parse(copy))
      }
    }
    let at = cut + 1
    for (let i = 0; i < rows.length; i++) {
      readValue(items, rows[i][0], slice(text, at, at + rows[i][1]))
      at += rows[i][1]
    }
    return items
  }
  const area = (name, quota, isShared) => {
    const args = { __proto__: null, area: name }
    return {
      QUOTA_BYTES: quota,
      get: method(given => {
        const keys = everything(given[0]) ? '' : jsonList(requestedKeys(given[0]))
        return after(ask('storage.get', args, keys), outcome => readItems(data(outcome), given[0]))
      }),
      set: method(given => {
        if (!isObject(given[0]) || isArray(given[0])) throw new TypeError0('Invalid items.')
        const names = keysOf(given[0])
        let rows = '', texts = ''
        for (let i = 0; i < names.length; i++) {
          const text = encode(given[0][names[i]])
          if (text === '') continue
          rows += (rows === '' ? '' : ',') + '[' + stringify(names[i]) + ',' + text.length + ']'
          texts += text
        }
        return request('storage.set', args, '[' + rows + ']\n' + texts)
      }),
      remove: method(given => request('storage.remove', args, jsonList(requestedKeys(given[0])))),
      clear: method(() => request('storage.clear', args, '')),
      getBytesInUse: method(given =>
        request('storage.getBytesInUse', args, everything(given[0]) ? '' : jsonList(requestedKeys(given[0])))),
      // 不能更改，只接受现状
      setAccessLevel: method(given => {
        const level = isObject(given[0]) ? given[0].accessLevel : undefined
        if (level !== (isShared ? 'TRUSTED_AND_UNTRUSTED_CONTEXTS' : 'TRUSTED_CONTEXTS')) throw new Error0('This access level is not supported.')
      }),
      onChanged: event(channel('storage.onChanged'))
    }
  }
  const storage = {
    AccessLevel: constants('TRUSTED_CONTEXTS TRUSTED_AND_UNTRUSTED_CONTEXTS'),
    local: area('local', 10485760, true),
    session: area('session', 10485760, false),
    sync: area('sync', 102400, true),
    onChanged: event(channel('storage.onChanged'))
  }
  put(storage.sync, 'QUOTA_BYTES_PER_ITEM', 8192)
  put(storage.sync, 'MAX_ITEMS', 512)
  const storageChanged = text => {
    const cut = find(text, '\n')
    const rows = parse(slice(text, 0, cut))
    const name = rows[0]
    if (name !== 'local' && name !== 'session' && name !== 'sync') return
    // 每个监听者群拿到自己的一份，一方改动不影响另一方
    const read = () => {
      const changes = {}
      let at = cut + 1
      for (let i = 1; i < rows.length; i++) {
        const change = {}
        const before = rows[i][1], after = rows[i][2]
        if (before >= 0) {
          readValue(change, 'oldValue', slice(text, at, at + before))
          at += before
        }
        if (after >= 0) {
          readValue(change, 'newValue', slice(text, at, at + after))
          at += after
        }
        put(changes, rows[i][0], change)
      }
      return changes
    }
    if (storage.onChanged.hasListeners()) fire(storage.onChanged, [read(), name])
    if (storage[name].onChanged.hasListeners()) fire(storage[name].onChanged, [read()])
  }

  // ---- i18n ----
  const messages = { __proto__: null }
  const messageNames = keysOf(start.messages)
  for (let i = 0; i < messageNames.length; i++) messages[messageNames[i]] = start.messages[messageNames[i]]
  const lower = text => {
    let made = ''
    for (let i = 0; i < text.length; i++) made += text[i] >= 'A' && text[i] <= 'Z' ? LOWER[text[i]] : text[i]
    return made
  }
  const LOWER = { __proto__: null }
  for (let i = 0; i < 26; i++) LOWER['ABCDEFGHIJKLMNOPQRSTUVWXYZ'[i]] = 'abcdefghijklmnopqrstuvwxyz'[i]
  // $1 到 $9 换成参数，$$ 变成 $。命名占位符已由原生侧展开
  const substitute = (text, values) => {
    let made = ''
    for (let i = 0; i < text.length; i++) {
      if (text[i] !== '$' || i + 1 === text.length) {
        made += text[i]
        continue
      }
      i++
      if (text[i] === '$') {
        while (text[i] === '$') {
          made += '$'
          i++
        }
        i--
      } else if (text[i] >= '1' && text[i] <= '9' && values[text[i] - 1] !== undefined) made += String0(values[text[i] - 1])
    }
    return made
  }
  // ---- 语言识别 ----
  // 沉浸式翻译用它判断网页和段落的语言（“总是翻译某语言”“永不翻译某语言”靠它），并且不看 isReliable、
  // 只取第一个语言，所以没有把握时返回空列表。只看文字种类和常用词：
  // - 拉丁字母只认英、法、德、西、葡、意、荷，每种要出现几个不同的虚词；太短的文字和其他语言认不出。
  // - 西里尔字母只认出现特有字母的俄、乌克兰、白俄罗斯、塞尔维亚、马其顿语；保加利亚语等认不出。
  // - 没有假名或谚文的汉字文本按中文；天城文按印地语，阿拉伯字母区分不出波斯、乌尔都以外的语言。
  const DETECT_LIMIT = 20000
  // 只列容易区分语言的虚词；is、of、was、in、a 这类多种语言都有的不列
  const WORD_LISTS = {
    __proto__: null,
    en: 'the and to you that it with this are have not from your be will what how they we or',
    fr: 'le la les des est et que qui dans une pour pas sur avec ce cette sont vous nous mais ou aux du au il elle',
    de: 'der die das und ist nicht ein eine einer mit auf für von zu den dem des sich auch als bei wird sind oder aber wie',
    es: 'el los las que y en por con para una del se su como más pero este esta son al lo sus muy',
    pt: 'que os uma para com não por mais como dos das em ao são mas você também pelo pela seu sua é',
    it: 'il gli che di della delle per non con una sono nel alla anche più come si le dei degli questo è',
    nl: 'het een van en dat niet op zijn voor met ook maar bij naar deze wordt heeft kan uit aan'
  }
  const WORD_LANGUAGES = ['en', 'fr', 'de', 'es', 'pt', 'it', 'nl']
  const TRADITIONAL = '這個們說時會國為來對開發學過還裡麼與無網頁體實現關點電車長門問間東經當從樣進讓應臺灣'
  const SIMPLIFIED = '这个们说时会国为来对开发学过还里么与无网页体实现关点电车长门问间东经当从样进让应台湾'
  const within = (c, from, to) => c >= from && c <= to
  const oneOf = (set, c) => {
    for (let i = 0; i < set.length; i++) if (set[i] === c) return true
    return false
  }
  const scriptOf = c => {
    if (c < '\u0080') return within(c, 'a', 'z') || within(c, 'A', 'Z') ? 'latin' : ''
    if (within(c, '\u00c0', '\u024f')) return c === '\u00d7' || c === '\u00f7' ? '' : 'latin'
    if (within(c, '\u1e00', '\u1eff')) return 'latin'
    if (within(c, '\u0370', '\u03ff')) return 'el'
    if (within(c, '\u0400', '\u04ff')) return 'cyrillic'
    if (within(c, '\u0591', '\u05f4')) return 'iw'
    if (within(c, '\u0620', '\u065f') || within(c, '\u066e', '\u06d3') || within(c, '\u0750', '\u077f')) return 'arabic'
    if (within(c, '\u0900', '\u0963')) return 'hi'
    if (within(c, '\u0e01', '\u0e4e')) return 'th'
    if (within(c, '\u3041', '\u30ff')) return c === '\u30fb' ? '' : 'kana'
    if (within(c, '\u3400', '\u4dbf') || within(c, '\u4e00', '\u9fff') || within(c, '\uf900', '\ufaff')) return 'han'
    if (within(c, '\uac00', '\ud7a3') || within(c, '\u1100', '\u11ff') || within(c, '\u3131', '\u318e')) return 'hangul'
    return ''
  }
  let wordTables
  const tables = () => {
    if (wordTables !== undefined) return wordTables
    wordTables = { __proto__: null }
    for (let i = 0; i < WORD_LANGUAGES.length; i++) {
      const table = { __proto__: null }, words = WORD_LISTS[WORD_LANGUAGES[i]]
      let word = ''
      for (let k = 0; k <= words.length; k++) {
        if (k < words.length && words[k] !== ' ') word += words[k]
        else {
          table[word] = true
          word = ''
        }
      }
      wordTables[WORD_LANGUAGES[i]] = table
    }
    return wordTables
  }
  const detect = text => {
    const known = tables()
    const units = { __proto__: null, latin: 0, cyrillic: 0, el: 0, iw: 0, arabic: 0, hi: 0, th: 0, cjk: 0 }
    const cyrillic = { __proto__: null, ru: 0, uk: 0, be: 0, sr: 0, mk: 0, other: 0 }
    let kana = 0, hangul = 0, han = 0, traditional = 0, simplified = 0, persian = 0, urdu = 0
    let words = 0, word = ''
    const hits = { __proto__: null }, distinct = { __proto__: null }, seen = { __proto__: null }
    for (let i = 0; i < WORD_LANGUAGES.length; i++) hits[WORD_LANGUAGES[i]] = distinct[WORD_LANGUAGES[i]] = 0
    const endWord = () => {
      if (word === '') return
      words++
      for (let i = 0; i < WORD_LANGUAGES.length; i++) {
        const language = WORD_LANGUAGES[i]
        if (known[language][word] !== true) continue
        hits[language]++
        if (seen[language + word] !== true) distinct[language]++
        seen[language + word] = true
      }
      word = ''
    }
    for (let i = 0; i < text.length && i < DETECT_LIMIT; i++) {
      const c = text[i], script = scriptOf(c)
      if (script === 'latin') {
        units.latin++
        word += LOWER[c] ?? c
        continue
      }
      endWord()
      if (script === '') continue
      if (script === 'han' || script === 'kana' || script === 'hangul') {
        // 一个汉字、假名或谚文大约抵两三个字母
        units.cjk += 2.5
        if (script === 'kana') kana++
        else if (script === 'hangul') hangul++
        else {
          han++
          if (oneOf(TRADITIONAL, c)) traditional++
          else if (oneOf(SIMPLIFIED, c)) simplified++
        }
        continue
      }
      units[script]++
      if (script === 'arabic') {
        if (oneOf('ٹڈڑںے', c)) urdu++
        else if (oneOf('پچژگ', c)) persian++
      } else if (script === 'cyrillic') {
        if (oneOf('ыэёЫЭЁ', c)) cyrillic.ru++
        else if (oneOf('іїєґІЇЄҐ', c)) cyrillic.uk++
        else if (oneOf('ўЎ', c)) cyrillic.be++
        else if (oneOf('ћђЋЂ', c)) cyrillic.sr++
        else if (oneOf('ѓќѕЃЌЅ', c)) cyrillic.mk++
        else if (oneOf('әғқңөұүһӘҒҚҢӨҰҮҺ', c)) cyrillic.other++
      }
    }
    endWord()

    let best = '', total = 0
    const scripts = keysOf(units)
    for (let i = 0; i < scripts.length; i++) {
      total += units[scripts[i]]
      if (units[scripts[i]] > (best === '' ? 0 : units[best])) best = scripts[i]
    }
    if (best === '') return ''
    let language = best
    if (best === 'cjk') {
      const count = kana + hangul + han
      language = hangul * 10 > count ? 'ko' : kana * 10 > count ? 'ja' : traditional > simplified ? 'zh-Hant' : 'zh'
    } else if (best === 'arabic') {
      language = urdu * 100 > units.arabic ? 'ur' : persian * 100 > units.arabic ? 'fa' : 'ar'
    } else if (best === 'cyrillic') {
      const { ru, uk, be, sr, mk, other } = cyrillic, letters = units.cyrillic
      language = other * 100 > letters ? '' : be * 100 > letters ? 'be' : mk > sr && mk > ru ? 'mk' :
        sr > ru ? 'sr' : uk > ru ? 'uk' : ru * 200 > letters ? 'ru' : ''
    } else if (best === 'latin') {
      language = ''
      let top = 'en', next = 0
      for (let i = 1; i < WORD_LANGUAGES.length; i++) if (hits[WORD_LANGUAGES[i]] > hits[top]) top = WORD_LANGUAGES[i]
      for (let i = 0; i < WORD_LANGUAGES.length; i++) {
        if (WORD_LANGUAGES[i] !== top && hits[WORD_LANGUAGES[i]] > next) next = hits[WORD_LANGUAGES[i]]
      }
      // 虚词要够多样、占比够高，并且明显多于第二名。链接列表这样的长网页虚词很稀，种类够多时占比可以低些
      const dense = distinct[top] >= 3 && hits[top] * 12 >= words && hits[top] * 2 >= next * 3
      if (dense || distinct[top] >= 8 && hits[top] * 25 >= words && hits[top] >= next * 2) language = top
    }
    if (language === '') return ''
    // 不用 Math.round，网页可能改过它
    return { __proto__: null, language, percentage: (units[best] * 100 / total + 0.5) | 0 }
  }
  const detectLanguage = text => {
    const found = detect(String0(text ?? ''))
    return found === '' ? { isReliable: false, languages: [] }
      : { isReliable: true, languages: [{ language: found.language, percentage: found.percentage }] }
  }

  const i18n = {
    getMessage(name, values) {
      const text = messages[lower(String0(name))]
      return text === undefined ? '' : substitute(text, isArray(values) ? values : [values])
    },
    getUILanguage: () => start.language,
    getAcceptLanguages: method(() => parse(jsonList(start.languages))),
    detectLanguage: method(args => detectLanguage(args[0]))
  }

  // ---- 只给扩展页面的接口 ----
  const extensionApis = chrome => {
    add(runtime, 'onInstalled onStartup', name => remoteEvent('runtime.' + name))
    unsupported('runtime', runtime,
      'onSuspend onSuspendCanceled onUpdateAvailable onRestartRequired onConnectExternal onMessageExternal',
      'setUninstallURL sendNativeMessage')
    runtime.getPlatformInfo = method(() => ({ os: 'android', arch: 'arm64', nacl_arch: 'arm' }))
    runtime.getContexts = method(args => request('runtime.getContexts', {}, encode(args[0] ?? {})))
    runtime.requestUpdateCheck = method(() => ({ status: 'no_update' }))
    runtime.reload = () => {}
    if (kind === 'offscreen') return

    const openTab = (url, active) => {
      // 没有协议的是包内路径
      const address = url === '' || /^[a-z][a-z0-9+.-]*:/i.test(url) ? url : BASE + (url[0] === '/' ? slice(url, 1) : url)
      return request('tabs.create', {}, stringify({ __proto__: null, url: address, active }))
    }
    runtime.openOptionsPage = method(() => {
      const given = parse(manifestText)
      const page = given.options_ui?.page ?? given.options_page
      if (typeof page !== 'string' || page === '') throw new Error0('Could not create an options page.')
      return openTab(page, true)
    })
    chrome.tabs = {
      TAB_ID_NONE: -1,
      TabStatus: constants('unloaded loading complete'),
      query: method(args => request('tabs.query', {}, encode(args[0] ?? {}))),
      get: method(args => request('tabs.get', { __proto__: null, tabId: args[0] }, '')),
      getCurrent: method(() => undefined),
      create: method(args => {
        const given = args[0] ?? {}
        return openTab(given.url === undefined ? '' : String0(given.url), given.active !== false)
      }),
      sendMessage: method(args => send('tabs.sendMessage', target(args[0], args[2]), args[1])),
      connect: (tabId, info) => connect(nameOf(info), 'tabs.connect', target(tabId, info))
    }
    add(chrome.tabs, 'onActivated onUpdated onRemoved', name => remoteEvent('tabs.' + name))
    unsupported('tabs', chrome.tabs, 'onCreated onMoved onAttached onDetached onHighlighted onReplaced onZoomChange',
      'update reload remove move duplicate highlight goBack goForward captureVisibleTab detectLanguage group ungroup ' +
      'discard setZoom getZoom setZoomSettings getZoomSettings')

    chrome.windows = { WINDOW_ID_NONE: -1, WINDOW_ID_CURRENT: -2, getAll: method(() => []) }
    unsupported('windows', chrome.windows, 'onCreated onRemoved onFocusChanged onBoundsChanged',
      'get getCurrent getLastFocused create update remove')

    chrome.extension = {
      inIncognitoContext: false, getURL: path => runtime.getURL(path), getViews: () => [], getBackgroundPage: () => null,
      isAllowedFileSchemeAccess: method(() => false), isAllowedIncognitoAccess: method(() => false)
    }

    const origins = () => parse(manifestText).host_permissions ?? []
    // 只看是否写在 manifest 里；可选权限一律没有
    const contains = wanted => {
      const names = wanted?.permissions ?? [], sites = wanted?.origins ?? [], known = origins()
      for (let i = 0; i < names.length; i++) if (granted[names[i]] !== true) return false
      for (let i = 0; i < sites.length; i++) {
        let found = false
        for (let k = 0; k < known.length; k++) found = found || known[k] === '<all_urls>' || known[k] === sites[i]
        if (!found) return false
      }
      return true
    }
    chrome.permissions = {
      contains: method(args => contains(args[0])),
      request: method(args => contains(args[0])),
      getAll: method(() => ({ permissions: parse(manifestText).permissions ?? [], origins: origins() }))
    }
    unsupported('permissions', chrome.permissions, 'onAdded onRemoved', 'remove')

    if (start.manifest.action !== undefined) {
      chrome.action = {
        getBadgeText: method(() => ''), getTitle: method(() => ''), getPopup: method(() => ''),
        getUserSettings: method(() => ({ isOnToolbar: false })), isEnabled: method(() => true)
      }
      unsupported('action', chrome.action, 'onClicked onUserSettingsChanged',
        'setIcon setTitle setPopup setBadgeText setBadgeBackgroundColor setBadgeTextColor getBadgeBackgroundColor ' +
        'getBadgeTextColor enable disable openPopup')
    }
    // 自带的翻译扩展：网页菜单点击它，它用按钮标题报告翻译状态
    if (ID === 'bingbingbingbingbingbingbingbing') {
      chrome.action.onClicked = remoteEvent('action.onClicked')
      chrome.action.setTitle = method(args => request('action.setTitle', {}, encode(args[0])))
    }
    if (start.manifest.commands !== undefined) {
      chrome.commands = unsupported('commands', { getAll: method(() => []) }, 'onCommand', '')
    }
    permissionApis(chrome)
  }
  const target = (tabId, options) => {
    const made = { __proto__: null, tabId }
    if (isObject(options)) {
      made.frameId = options.frameId
      made.documentId = options.documentId
    }
    return made
  }

  // 与 Chrome 相同，manifest 没有声明权限时没有对应的接口
  const permissionApis = chrome => {
    if (granted.alarms) {
      const name = args => ({ __proto__: null, name: args[0] === undefined ? '' : args[0] })
      chrome.alarms = {
        create: method(args => {
          const named = typeof args[0] === 'string'
          const info = args[named ? 1 : 0] ?? {}
          return request('alarms.create', name(named ? args : []), stringify({
            __proto__: null, when: info.when, delayInMinutes: info.delayInMinutes, periodInMinutes: info.periodInMinutes
          }))
        }),
        get: method(args => request('alarms.get', name(args), '')),
        getAll: method(() => request('alarms.getAll', {}, '')),
        clear: method(args => request('alarms.clear', name(args), '')),
        clearAll: method(() => request('alarms.clearAll', {}, '')),
        onAlarm: remoteEvent('alarms.onAlarm')
      }
    }
    if (granted.offscreen) {
      chrome.offscreen = {
        Reason: constants('TESTING AUDIO_PLAYBACK IFRAME_SCRIPTING DOM_SCRAPING BLOBS DOM_PARSER USER_MEDIA DISPLAY_MEDIA ' +
          'WEB_RTC CLIPBOARD LOCAL_STORAGE WORKERS BATTERY_STATUS MATCH_MEDIA GEOLOCATION'),
        createDocument: method(args => request('offscreen.createDocument', {}, encode(args[0]))),
        closeDocument: method(() => request('offscreen.closeDocument', {}, '')),
        hasDocument: method(() => request('offscreen.hasDocument', {}, ''))
      }
    }
    if (granted.contextMenus) {
      const create = refused('contextMenus', 'create')
      chrome.contextMenus = {
        ACTION_MENU_TOP_LEVEL_LIMIT: 6,
        // 同步返回编号，失败只能从回调里的 lastError 看到
        create(properties, callback) {
          create(properties, typeof callback === 'function' ? callback : () => {})
          return properties?.id
        }
      }
      unsupported('contextMenus', chrome.contextMenus, 'onClicked', 'update remove removeAll')
    }
    if (granted.scripting) {
      chrome.scripting = { getRegisteredContentScripts: method(() => []) }
      unsupported('scripting', chrome.scripting, '',
        'executeScript insertCSS removeCSS registerContentScripts updateContentScripts unregisterContentScripts')
    }
    if (granted.userScripts) {
      chrome.userScripts = { getScripts: method(() => []), getWorldConfigurations: method(() => []) }
      unsupported('userScripts', chrome.userScripts, '', 'register update unregister configureWorld resetWorldConfiguration execute')
    }
    if (granted.sidePanel) {
      chrome.sidePanel = unsupported('sidePanel', {}, 'onOpened onClosed',
        'open close setOptions getOptions setPanelBehavior getPanelBehavior')
    }
    if (granted.webRequest) {
      chrome.webRequest = unsupported('webRequest', {}, 'onBeforeRequest onBeforeSendHeaders onSendHeaders onHeadersReceived ' +
        'onAuthRequired onResponseStarted onBeforeRedirect onCompleted onErrorOccurred', 'handlerBehaviorChanged')
    }
    if (granted.declarativeNetRequest || granted.declarativeNetRequestWithHostAccess) {
      chrome.declarativeNetRequest = {
        RuleActionType: constants('block redirect allow upgradeScheme modifyHeaders allowAllRequests'),
        ResourceType: constants('main_frame sub_frame stylesheet script image font object xmlhttprequest ping csp_report ' +
          'media websocket webtransport webbundle other'),
        RequestMethod: constants('connect delete get head options patch post put other'),
        HeaderOperation: constants('append set remove'),
        DomainType: constants('firstParty thirdParty'),
        getDynamicRules: method(() => []), getSessionRules: method(() => []), getEnabledRulesets: method(() => []),
        getDisabledRuleIds: method(() => []), getAvailableStaticRuleCount: method(() => 0),
        getMatchedRules: method(() => ({ rulesMatchedInfo: [] }))
      }
      unsupported('declarativeNetRequest', chrome.declarativeNetRequest, 'onRuleMatchedDebug',
        'updateDynamicRules updateSessionRules updateEnabledRulesets updateStaticRules setExtensionActionOptions ' +
        'isRegexSupported testMatchOutcome')
    }
    if (granted.webNavigation) {
      chrome.webNavigation = { getFrame: method(() => null), getAllFrames: method(() => []) }
      unsupported('webNavigation', chrome.webNavigation, 'onBeforeNavigate onCommitted onDOMContentLoaded onCompleted ' +
        'onErrorOccurred onCreatedNavigationTarget onReferenceFragmentUpdated onTabReplaced onHistoryStateUpdated', '')
    }
    if (granted.cookies) {
      chrome.cookies = { get: method(() => null), getAll: method(() => []), getAllCookieStores: method(() => []) }
      unsupported('cookies', chrome.cookies, 'onChanged', 'set remove getPartitionKey')
    }
    if (granted.notifications) {
      chrome.notifications = { getAll: method(() => ({})), getPermissionLevel: method(() => 'denied') }
      unsupported('notifications', chrome.notifications,
        'onClosed onClicked onButtonClicked onPermissionLevelChanged onShowSettings', 'create update clear')
    }
    if (granted.fontSettings) chrome.fontSettings = unsupported('fontSettings', { getFontList: method(() => []) }, '', '')
  }

  const chrome = { runtime }
  if (isPage || kind !== 'offscreen') {
    chrome.i18n = i18n
    if (granted.storage) chrome.storage = storage
  }
  if (!isPage) extensionApis(chrome)

  // ---- 离开和返回网页 ----
  // 网页进入往返缓存后不会收到推送，所以离开时结束会话，回来时重新握手。只认浏览器发出的事件。
  // 扩展常在 pagehide 和随后的 visibilitychange 里保存数据，会话要等它们都执行完才能结束。
  // Chromium 分发 pagehide 时不执行这期间新加的监听者，所以在 pagehide 里排不到最后：
  // - 离开时可见：随后一定有 visibilitychange，此时才加的监听排在最后，由它立即结束。
  // - 离开时已经隐藏：之后不一定再有事件（unload 可能被停用，子框架没有 freeze），由原生侧稍后结束。
  // 稍后结束的请求总是先发，网页截住 visibilitychange 也没有影响。
  let lost = list(), leaving = false
  // 原生侧已经不记得这些连接、消息和请求
  const forget = () => {
    jobs = { __proto__: null }
    const gather = ports => {
      const ids = keysOf(ports)
      for (let i = 0; i < ids.length; i++) if (ports[ids[i]].open) {
        ports[ids[i]].open = false
        append(lost, ports[ids[i]].port)
      }
    }
    gather(portsByRef)
    gather(portsById)
    portsByRef = { __proto__: null }
    portsById = { __proto__: null }
    if (requests !== undefined) requests.lost()
  }
  const closeLost = () => {
    const closed = lost
    lost = list()
    for (let i = 0; i < closed.length; i++) withError(undefined, () => fire(closed[i].onDisconnect, [closed[i]]))
  }
  const listenAgain = () => {
    const names = keysOf(channels)
    for (let i = 0; i < names.length; i++) {
      if (channels[names[i]].count > 0) tell('events.listen', { __proto__: null, event: names[i], on: true })
    }
  }
  // 网页调用 document.open() 后，新的一份取代这一份。由原生侧核对，不符合时照常继续
  let isReplaced = false
  const giveWay = documentId => {
    if (typeof documentId !== 'string' || token === '') return
    isReplaced = true
    after(ask('session.close', { __proto__: null, replacement: documentId }, ''),
      outcome => { if (outcome.code === 'closed') isReplaced = false })
  }
  const leave = () => {
    if (token === '') return
    tell('session.close', { __proto__: null })
    token = ''
    bell++
    forget()
  }
  const openAgain = () => {
    const again = handshake()
    failCalls()
    if (again !== undefined) {
      connectBell(again.head.bell)
      listenAgain()
    }
    return again !== undefined
  }
  // 会话被原生侧结束。正在离开的网页等回来时再处理。
  // 可能是扩展已停用，也可能是原生侧认错了网页（它靠地址认，见 Bridge.ets 的 navigated），所以再握手一次；停用后密钥无效
  let hasRetried = false
  const ended = () => {
    token = ''
    bell++
    forget()
    if (leaving) return
    if (hasRetried || isReplaced) failCalls()
    else {
      hasRetried = true
      openAgain()
    }
    closeLost()
  }
  // 太久没有取，原生侧丢掉了所有内容，会话还在
  const startOver = () => {
    forget()
    failCalls()
    listenAgain()
    closeLost()
  }
  const comeBack = () => {
    if (!leaving || isReplaced) return
    leaving = false
    leave()
    hasRetried = false
    if (openAgain()) closeLost()
  }
  const guarded = run => shown => {
    try { if (shown.isTrusted) run() } catch (error) { report(error) }
  }
  const listenLast = (type, run) => {
    apply(unlisten, W, [type, run, false])
    apply(listen, W, [type, run, false])
  }
  const isHidden = () => W.document.visibilityState === 'hidden'
  const afterHidden = guarded(() => { if (leaving && isHidden()) leave() })
  apply(listen, W, ['pagehide', guarded(() => {
    leaving = true
    tell('session.close', { __proto__: null, later: true })
    if (!isHidden()) listenLast('visibilitychange', afterHidden)
  }), true])
  apply(listen, W, ['pageshow', guarded(comeBack), true])

  // 与订阅事件走同一条通道，所以原生侧收到时监听都已登记。DOMContentLoaded 会等 module 脚本，不等图片和子框架；
  // offscreen 文档常在 load 里才加监听，排到它们之后
  const ready = () => tell('page.ready', { __proto__: null })
  if (!isPage && kind === 'background') apply(listen, W, ['DOMContentLoaded', ready, { __proto__: null, once: true }])
  if (!isPage && kind === 'offscreen') apply(listen, W, ['load', () => W.setTimeout(ready), { __proto__: null, once: true }])

  connectBell(opened.head.bell)
  // 同一个 window 里的上一份，网页可能换成了别的
  if (isPage && run > 1) {
    run--
    const before = accessorName()
    run++
    try { apply(W[before], undefined, ['replaced', opened.head.documentId]) } catch {}
  }

  // 代发请求只给扩展自己的页面。原生侧同样只接受它们调用
  const network = isPage ? undefined : { ask, tell, receive: events => { requests = events } }
  return { chrome, moduleName: accessorName(), useModule, network, fetch: fetch0 }
})
