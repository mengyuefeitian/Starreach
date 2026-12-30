import fs, { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { setFlagsFromString } from 'node:v8'
import vm from 'node:vm'

const main = new URL('../entry/src/main/', import.meta.url)
const source = name => readFileSync(new URL(`ets/model/extensions/${name}.ets`, main), 'utf8')
const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(name))))
const SHIM = readFileSync(new URL('resources/rawfile/extension/shim.js', main), 'utf8')

const A = 'a'.repeat(32)
const B = 'bp'.repeat(16)
const SITE = 'https://www.example.com/a?b'
const NO_RECEIVER = 'Could not establish connection. Receiving end does not exist.'
const CLOSED = 'The message port closed before a response was received.'
const MB = 1024 * 1024
const MARK = 'M'.repeat(32)
const PASS = 'SECRETpass' + 'P'.repeat(22)
// 有调用在等时，隔这么久没有动静就自己去取一次
const WATCH = 25000
const PERMISSIONS = ['storage', 'tabs', 'alarms', 'offscreen', 'contextMenus', 'scripting', 'userScripts', 'sidePanel', 'webRequest',
  'declarativeNetRequest', 'webNavigation', 'cookies', 'notifications', 'fontSettings']
const MANIFEST = {
  manifest_version: 3, name: '__MSG_appName__', version: '1.2', default_locale: 'en', permissions: PERMISSIONS,
  host_permissions: ['https://*.example.com/*'], action: {}, commands: {}
}
const EN = {
  appName: { message: 'App "one"' }, Hello: { message: 'Hi $WHO$, $2 costs $$5', placeholders: { who: { content: '$1' } } },
  onlyEnglish: { message: 'English' }
}
const ZH = { appName: { message: '应用' } }

const settle = () => new Promise(resolve => setImmediate(resolve))
// vm 里的对象原型不同，比较前转一次
const plain = value => value === undefined ? undefined : JSON.parse(JSON.stringify(value))

function memoryFiles(initial = {}) {
  const files = {
    kept: new Map(), texts: new Map(Object.entries(initial)), log: [], fail: '', gate: undefined,
    read: async id => { if (files.fail === 'read') throw new Error('io'); return files.texts.get(id) ?? '' },
    append: async (id, text) => {
      files.log.push('append')
      await files.gate
      if (files.fail === 'append') { files.texts.set(id, (files.texts.get(id) ?? '') + text.slice(0, 5)); throw new Error('io') }
      files.texts.set(id, (files.texts.get(id) ?? '') + text)
    },
    replace: async (id, parts) => {
      files.log.push('replace')
      files.parts = parts
      await files.gate
      if (files.fail === 'replace') throw new Error('io')
      files.texts.set(id, parts.join(''))
    },
    keep: async id => { files.log.push('keep'); if (files.fail === 'keep') throw new Error('io'); files.kept.set(id, files.texts.get(id)) },
    remove: id => { files.log.push('remove'); files.texts.delete(id); files.kept.delete(id) }
  }
  return files
}

const PAGE = `
  var window = globalThis, self = globalThis, frames = globalThis, top = globalThis, parent = globalThis
  Date.now = clock
  var errors = []
  var console = { error(...a) { errors.push(String(a[a.length - 1]?.message ?? a[a.length - 1])) } }
  // 与浏览器相同：每次分发前取监听列表，分发期间新加的不会执行。capture 为 undefined 时不分捕获和冒泡
  var target = () => {
    let list = []
    const captures = o => o === true || (typeof o === 'object' && o !== null && o.capture === true)
    const on = {
      addEventListener(type, f, o) {
        if (!list.some(l => l.type === type && l.f === f && l.capture === captures(o))) list.push({ type, f, capture: captures(o), once: o?.once === true })
      },
      removeEventListener(type, f, o) { list = list.filter(l => !(l.type === type && l.f === f && l.capture === captures(o))) },
      phase(e, capture) {
        for (const l of list.filter(l => l.type === e.type && (capture === undefined || l.capture === capture))) {
          if (e.stopped) return
          if (!list.includes(l)) continue
          if (l.once) list = list.filter(x => x !== l)
          l.f(e)
        }
      }
    }
    return on
  }
  var onWindow = target()
  var { addEventListener, removeEventListener } = onWindow
  var document = { readyState: 'loading', adoptedStyleSheets: [], visibilityState: 'visible', ...target() }
  var fire = (type, isTrusted = true) => {
    const e = { type, isTrusted, stopped: false, stopImmediatePropagation() { this.stopped = true } }
    // 直接发给 window 的事件（pagehide、pageshow）只按注册顺序走一遍
    if (type !== 'visibilitychange') return onWindow.phase(e)
    onWindow.phase(e, true)
    document.phase(e, true)
    document.phase(e, false)
    onWindow.phase(e, false)
  }
  // 只有门铃用得到的部分。真的流在浏览器里，不受网页改写内置函数影响，所以这里不用数组和 Promise 的方法
  var Response, ReadableStream, ReadableStreamDefaultReader, fetch
  {
    const Promise0 = Promise, TypeError0 = TypeError
    Response = class { #body; constructor(body) { this.#body = body } get body() { return this.#body } }
    ReadableStream = class {
      #locked = false; #parts = { __proto__: null }; #from = 0; #to = 0; #wait
      getReader() {
        if (this.#locked) throw new TypeError0('locked')
        this.#locked = true
        return new ReadableStreamDefaultReader(this)
      }
      put(part) {
        this.#parts[this.#to++] = part
        this.#give()
      }
      next(done, failed) {
        this.#wait = { __proto__: null, done, failed }
        this.#give()
      }
      #give() {
        const wait = this.#wait
        if (wait === undefined || this.#from === this.#to) return
        this.#wait = undefined
        const part = this.#parts[this.#from++]
        if (part === 'error') wait.failed(new TypeError0('network error'))
        else wait.done({ value: part === 'ring' ? { length: 16 } : undefined, done: part === 'end' })
      }
    }
    ReadableStreamDefaultReader = class {
      #from; constructor(from) { this.#from = from }
      read() { return new Promise0((done, failed) => this.#from.next(done, failed)) }
    }
    const knock0 = knock
    fetch = (url, options) => new Promise0((resolve, reject) => {
      const stream = new ReadableStream()
      if (knock0(url, options, part => stream.put(part))) resolve(new Response(stream))
      else reject(new TypeError0('Failed to fetch'))
    })
  }
  // 浏览器离开和返回网页时的顺序
  var hide = () => {
    fire('pagehide')
    if (document.visibilityState === 'hidden') return
    document.visibilityState = 'hidden'
    fire('visibilitychange')
  }
  var show = () => {
    document.visibilityState = 'visible'
    fire('visibilitychange')
    fire('pageshow')
  }
`

// 真正的桥、会话、路由、存储和一次性地址，只有网页环境是假的
async function world({ files = memoryFiles(), manifest = MANIFEST, modules = [], ...work } = {}) {
  const { Mailbox } = await loadFile('Mailbox')
  const { Quota } = await loadFile('Quota')
  const [{ Bridge, Sessions, EXTENSION_BRIDGE }, { Router }, { ExtensionStorage }, { NativeHandlers }, { startData },
    { buildInjection, buildPageShim }, { contentScripts, contentReach, matchesPattern }, { ModuleUrls, parseExtensionUrl }] =
    await Promise.all(['Bridge', 'Messaging', 'StorageArea', 'NativeHandlers', 'ShimData', 'Injection', 'MatchPattern', 'Resources'].map(loadFile))
  let count = 0
  const random = () => 'SECRET' + String(++count).padStart(26, '0')
  const timers = new Set()
  let sessions, bridge
  const router = new Router({
    wake: async () => {}, tab: (id, tabId) => ({ id: tabId, url: SITE }),
    later: (run, ms) => { const timer = { run, ms }; timers.add(timer); return () => timers.delete(timer) }
  })
  // 各扩展声明的页面脚本
  const declared = new Map()
  sessions = new Sessions(random, session => { bridge.ended(session.token); router.leave(session.token) },
    (id, url) => contentReach(declared.get(id) ?? [], url))
  const storage = new ExtensionStorage(files, (...args) => router.emit(...args))
  const opened = []
  const handlers = new NativeHandlers({
    storage: (...args) => storage.handle(...args), now: () => 1000000,
    tabs: {
      list: () => [{ id: 7, windowId: 1, active: true, status: 'complete', url: SITE }, { id: 8, windowId: 1, active: false, url: 'http://b.test/' }],
      create: async (id, url, active) => { opened.push([url, active]); return { id: 9, active } }, matches: matchesPattern
    },
    ...work
  })
  const urls = new ModuleUrls(random)
  const calls = []
  const reset = []
  bridge = new Bridge(sessions, router, {
    quota: new Quota(),
    mailbox: overflowed => new Mailbox(random, overflowed), reset: token => { reset.push(token) },
    startData: id => startData(id, JSON.stringify(manifest), [JSON.stringify(ZH), JSON.stringify(EN)], ['zh-Hans-CN', 'en-Latn-US'], modules),
    moduleUrl: (session, path) => urls.issue(session.extensionId, path),
    handle: (...args) => handlers.handle(...args)
  })
  const native = { reset, now: 1e12, watches: [], delays: [], knocks: [], bridge, sessions, router, storage, files, opened, calls, urls, parseExtensionUrl, tick: () => { for (const t of [...timers]) { timers.delete(t); t.run() } } }

  const context = (webId, url) => {
    const at = new URL(url)
    const location = { href: at.href, protocol: at.protocol, hostname: at.hostname, port: at.port, pathname: at.pathname, search: at.search }
    // 门铃请求：native.shut 为 true 时一律失败，doors 里是还开着的
    const doors = new Set()
    const knock = (address, options, put) => {
      native.knocks.push({ address, options })
      const [, id, number] = /^starreach-extension:\/\/([a-p]{32})\/_starreach\/wait\/(\w+)$/.exec(address)
      const door = { number, fail: () => { doors.delete(door); bridge.stoppedBell(webId, number); put('error') } }
      if (native.shut || !bridge.connectBell(webId, id, url, number, { open: () => {}, ring: () => put('ring'), finish: () => { doors.delete(door); put('end') } })) return false
      doors.add(door)
      return true
    }
    const page = vm.createContext(Object.assign(Object.create(null), {
      location, knock, clock: () => native.now, setTimeout: (f, ms = 0) => {
        if (ms === WATCH) return native.watches.push(f)
        native.delays.push(ms)
        return setImmediate(f)
      }
    }))
    vm.runInContext(PAGE, page)
    // 与真机相同，网页的函数或对象一旦交给桥就会漏，所以只收文本、只给文本
    const strings = run => (...given) => {
      for (const value of given) assert.equal(typeof value, 'string')
      const result = run(...given)
      assert.equal(typeof result, 'string')
      return result
    }
    let session
    page[EXTENSION_BRIDGE] = {
      open: strings(key => {
        const text = bridge.open(webId, url, key)
        session = text === '' ? undefined : JSON.parse(text.slice(0, text.indexOf('\n'))).token
        return text
      }),
      moduleUrl: strings((token, path) => bridge.moduleUrl(webId, url, token, path)),
      call: strings((token, method, args, data) => { calls.push({ webId, method, args, data }); return bridge.call(webId, url, token, method, args, data) }),
      take: strings(token => bridge.take(webId, url, token)),
      renewBell: strings(token => bridge.renewBell(webId, url, token))
    }
    page.push = (head, data) => bridge.mailboxes.get(session)?.push(0, head, data)
    page.doors = doors
    return { page, run: code => vm.runInContext(code, page) }
  }
  // 扩展自己的页面
  native.extension = (webId = 'bg', { kind = '', tabId = -1, id = A } = {}) => {
    const url = `starreach-extension://${id}/${webId}.html`
    sessions.addWeb(webId, tabId, false)
    sessions.navigated(webId, url, true)
    const made = context(webId, url)
    made.run('var chrome = { system: true }')
    made.run(buildPageShim(SHIM, '(network => { window.network = network })', sessions.grant(webId, id), kind))
    return made
  }
  // 网页里的页面脚本，经过真正的注入脚本。out 是网页和测试都看得到的对象
  native.content = (webId = 't1', { tabId = 7, id = A, js = 'out.chrome = chrome; out.window = window', before = '', url = SITE, matches = ['<all_urls>'] } = {}) => {
    sessions.addWeb(webId, tabId, false)
    sessions.navigated(webId, url, false)
    const made = context(webId, url)
    made.run('var out = {};' + before)
    const [script] = contentScripts(JSON.stringify({ content_scripts: [{ matches, js: ['a.js'], run_at: 'document_start' }] }))
    declared.set(id, [script])
    const key = sessions.grant(webId, id)
    made.run(buildInjection([{ script, js: [js], css: [] }], SHIM, key, MARK, PASS))
    made.chrome = made.page.out.chrome
    // document.open() 之后系统在同一个 window 里再注入一次
    made.again = () => {
      made.run(buildInjection([{ script, js: [js], css: [] }], SHIM, key, MARK, PASS))
      return made.page.out.chrome
    }
    return made
  }
  return native
}

// 网页在 document.open() 之前改写内置函数、伪造桥，系统再注入时密钥会经过它们。ArkWeb 上确认过
const ATTACK = `
  var stolen = [], real = starreachExtension
  starreachExtension = { ...real, open: key => { stolen.push(key); return real.open(key) } }
  { const apply0 = Reflect.apply, some0 = Array.prototype.some
    Reflect.apply = (f, self, args) => { if (args.length === 1 && /^SECRET/.test(args[0])) stolen.push(args[0]); return apply0(f, self, args) }
    // 让匹配规则总是通过，垫片在没有声明的网站上也会握手
    Array.prototype.some = function (f) { return apply0(some0, this, [f]) || (typeof this[0] === 'object' && this[0] !== null && ('matches' in this[0] || 'subdomains' in this[0])) } }
`

test('a key stolen through document.open() opens nothing on a site the extension does not run on', async () => {
  const native = await world()
  const matches = ['https://bank.test/*']
  const bank = native.content('t2', { matches, url: 'https://bank.test/' })
  await bank.chrome.storage.local.set({ secret: 1 })
  const evil = native.content('t1', { matches, url: 'https://evil.test/' })
  assert.equal(evil.chrome, undefined)
  evil.run(ATTACK)
  evil.again()
  assert.ok(evil.run('stolen.length') > 0)
  assert.equal(evil.page.out.chrome, undefined)
  assert.deepEqual(plain(evil.run('stolen.map(key => real.open(key))')), plain(evil.run('stolen.map(() => "")')))
  assert.deepEqual(native.calls.filter(call => call.webId === 't1'), [])
  assert.equal(native.sessions.ofWeb('t1').length, 0)
})

test('on a site the extension runs on, a stolen key gives only what a page script has', async () => {
  const native = await world()
  const page = native.content('t1')
  page.run(ATTACK)
  page.again()
  assert.ok(page.run('stolen.length') > 0)
  const opened = page.run('real.open(stolen[0])')
  assert.equal(JSON.parse(opened.slice(0, opened.indexOf('\n'))).caller, 'page')
  // 同一把密钥在别的网站的框架里没有用
  const key = page.run('stolen[0]')
  native.sessions.navigated('t1', 'https://evil.test/', false)
  assert.equal(native.bridge.open('t1', 'about:blank', key), '')
  assert.equal(native.bridge.open('t1', '', key), '')
})

test('the native files have no runtime imports and the shim uses the agreed bridge name', async () => {
  for (const name of ['StorageArea', 'NativeHandlers', 'ShimData']) assert.doesNotMatch(source(name), /^import (?!type )/m)
  const { EXTENSION_BRIDGE } = await loadFile('Bridge')
  assert.match(SHIM, new RegExp(`W\\.${EXTENSION_BRIDGE}\\b`))
})

test('a content script gets only messages, storage and i18n', async () => {
  const { chrome } = (await world()).content()
  assert.deepEqual(Object.keys(chrome).sort(), ['i18n', 'runtime', 'storage'])
  assert.deepEqual(Object.keys(chrome.runtime).sort(), ['ContextType', 'OnInstalledReason', 'connect', 'getManifest', 'getURL', 'id',
    'lastError', 'onConnect', 'onMessage', 'sendMessage'])
  assert.equal(chrome.runtime.id, A)
  assert.equal(chrome.runtime.getManifest().name, '应用')
  assert.notEqual(chrome.runtime.getManifest(), chrome.runtime.getManifest())
})

test('storage appears only when the manifest asks for it', async () => {
  const native = await world({ manifest: { ...MANIFEST, permissions: [] } })
  assert.equal(native.content().chrome.storage, undefined)
  const { page } = native.extension()
  for (const name of ['storage', 'alarms', 'cookies', 'scripting']) assert.equal(page.chrome[name], undefined, name)
  assert.equal(typeof page.chrome.tabs.query, 'function')
})

test('the shim replaces the built-in chrome of an extension page and does nothing without a session', async () => {
  const native = await world()
  assert.equal(native.extension().page.chrome.runtime.id, A)
  const { buildPageShim } = await loadFile('Injection')
  const other = native.extension('other')
  other.run('chrome = { system: true }')
  other.run(buildPageShim(SHIM, '(() => { throw new Error() })', 'x'.repeat(32), ''))
  assert.equal(other.page.chrome.system, true)
  assert.equal(buildPageShim(SHIM, '(() => {})', '");alert(1);("', ''), '')
  assert.deepEqual(Object.keys(native.extension('off', { kind: 'offscreen' }).page.chrome), ['runtime'])
})

test('get accepts a name, a list, defaults and nothing, and asks only for those keys', async () => {
  const native = await world()
  const { local } = native.content().chrome.storage
  await local.set({ a: 1, b: { c: [1, '中'] }, big: 'x'.repeat(1000), gone: undefined, f: () => {} })
  assert.deepEqual(plain(await local.get('a')), { a: 1 })
  assert.deepEqual(plain(await local.get(['a', 'b', 'none'])), { a: 1, b: { c: [1, '中'] } })
  assert.deepEqual(plain(await local.get({ a: 5, z: { y: 1 }, u: undefined })), { a: 1, z: { y: 1 } })
  assert.deepEqual(Object.keys(await local.get(null)).sort(), ['a', 'b', 'big'])
  assert.deepEqual(Object.keys(await local.get()).sort(), ['a', 'b', 'big'])
  assert.deepEqual(plain(await local.get([])), {})
  assert.deepEqual(plain(await local.get({})), {})
  await assert.rejects(local.get(5), /Invalid keys/)
  await assert.rejects(local.get([5]), /Invalid keys/)
  await assert.rejects(local.set('a'), /Invalid items/)
  assert.equal(await local.getBytesInUse('a'), 2)
  await local.remove(['a', 'none'])
  assert.deepEqual(plain(await local.get('a')), {})
  await local.clear()
  assert.deepEqual(plain(await local.get(null)), {})
})

test('awkward key names are ordinary keys', async () => {
  const { local } = (await world()).content().chrome.storage
  const names = ['__proto__', 'constructor', '', 'a\nb', '"', '\ud800', 'x'.repeat(9000)]
  for (const name of names) {
    await local.set(JSON.parse(`{${JSON.stringify(name)}:{"v":1}}`))
    const got = await local.get(name)
    assert.deepEqual(plain(Object.getOwnPropertyDescriptor(got, name).value), { v: 1 }, name)
  }
  assert.equal(Object.keys(await local.get()).length, names.length)
})

test('callbacks work like promises and see lastError only while they run', async () => {
  const { page } = (await world()).extension()
  const { runtime, storage, tabs } = page.chrome
  let seen
  assert.equal(storage.local.set({ a: 1 }, () => { seen = [runtime.lastError] }), undefined)
  await settle()
  assert.deepEqual(seen, [undefined])
  storage.local.get('a', value => { seen = plain(value) })
  await settle()
  assert.deepEqual(seen, { a: 1 })
  tabs.get(99, (...args) => { seen = [args.length, runtime.lastError.message] })
  await settle()
  assert.deepEqual(seen, [0, 'No tab with id: 99.'])
  assert.equal(runtime.lastError, undefined)
  // 没有检查的错误和回调自己抛出的错误都不影响后续
  tabs.get(99, () => { throw new Error('mine') })
  await settle()
  assert.equal(runtime.lastError, undefined)
  assert.deepEqual([...page.errors], ['mine'])
  await assert.rejects(tabs.get(99), /No tab with id: 99\./)
})

test('storage changes reach every context of this extension and nobody else', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  const other = native.content('t2', { id: B, tabId: 8 }).chrome
  const seen = []
  bg.storage.onChanged.addListener((changes, area) => seen.push(['bg', area, plain(changes)]))
  page.storage.onChanged.addListener((changes, area) => seen.push(['page', area, plain(changes)]))
  page.storage.local.onChanged.addListener(changes => seen.push(['local', plain(changes)]))
  page.storage.sync.onChanged.addListener(changes => seen.push(['sync', plain(changes)]))
  other.storage.onChanged.addListener(() => seen.push('other'))
  await page.storage.local.set({ a: 1, b: 2 })
  assert.deepEqual(seen.splice(0), [['bg', 'local', { a: { newValue: 1 }, b: { newValue: 2 } }],
    ['page', 'local', { a: { newValue: 1 }, b: { newValue: 2 } }], ['local', { a: { newValue: 1 }, b: { newValue: 2 } }]])
  // 只报告变了的键
  await bg.storage.local.set({ a: 1, b: 3 })
  assert.deepEqual(seen.splice(0)[0], ['bg', 'local', { b: { oldValue: 2, newValue: 3 } }])
  await bg.storage.local.remove('b')
  assert.deepEqual(seen.splice(0)[0], ['bg', 'local', { b: { oldValue: 3 } }])
  await bg.storage.local.set({ a: 1 })
  await bg.storage.local.remove('none')
  assert.deepEqual(seen, [])
  assert.deepEqual(plain(await other.storage.local.get()), {})
})

test('session storage is for extension pages only and is never written to a file', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  const seen = []
  bg.storage.onChanged.addListener((changes, area) => seen.push(['bg', area]))
  page.storage.onChanged.addListener(() => seen.push('page'))
  await bg.storage.session.set({ s: 1 })
  assert.deepEqual(plain(await bg.storage.session.get('s')), { s: 1 })
  assert.deepEqual(seen, [['bg', 'session']])
  await assert.rejects(page.storage.session.get('s'), /not allowed from this context/)
  assert.deepEqual(native.files.log, [])
  await bg.storage.session.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' })
  await assert.rejects(bg.storage.session.setAccessLevel({ accessLevel: 'TRUSTED_AND_UNTRUSTED_CONTEXTS' }))
  native.storage.endSession(A)
  assert.deepEqual(plain(await bg.storage.session.get()), {})
})

test('local and sync share 10 MB, one write is limited by the bridge', async () => {
  const { storage } = (await world()).extension().page.chrome
  await storage.local.set({ a: 'x'.repeat(3.9 * MB) })
  await storage.sync.set({ b: 'x'.repeat(3.9 * MB) })
  await assert.rejects(storage.local.set({ c: 'x'.repeat(3 * MB) }), /QUOTA_BYTES quota exceeded/)
  assert.deepEqual(plain(await storage.local.get('c')), {})
  await assert.rejects(storage.local.set({ c: 'x'.repeat(5 * MB) }), /maximum allowed size/)
  // 汉字按 UTF-8 算 3 字节
  await assert.rejects(storage.local.set({ c: '中'.repeat(0.9 * MB) }), /quota/)
  await storage.session.set({ c: 'x'.repeat(3 * MB) })
  await storage.local.set({ a: 1 })
  await storage.local.set({ c: 'x'.repeat(3 * MB) })
})

test('saved data survives a restart, including after an interrupted write', async () => {
  const files = memoryFiles()
  const first = (await world({ files })).extension().page.chrome.storage
  await first.local.set({ a: '中\ud83d\ude00\n', b: 2 })
  await first.sync.set({ a: 'sync' })
  await first.local.remove('b')
  const read = async () => {
    const { storage } = (await world({ files })).extension().page.chrome
    return [plain(await storage.local.get()), plain(await storage.sync.get()), storage]
  }
  assert.deepEqual((await read()).slice(0, 2), [{ a: '中\ud83d\ude00\n' }, { a: 'sync' }])
  const whole = files.texts.get(A)
  for (let end = 0; end < whole.length; end++) {
    files.texts.set(A, whole.slice(0, end))
    const [, , storage] = await read()
    await storage.local.set({ after: end })
    assert.equal((await read())[0].after, end, String(end))
  }
})

test('writes are answered after they are saved, and those made meanwhile share one write', async () => {
  const files = memoryFiles()
  let open
  files.gate = new Promise(resolve => { open = resolve })
  const { local } = (await world({ files })).extension().page.chrome.storage
  let done = 0
  for (let i = 0; i < 20; i++) local.set({ ['k' + i]: i }).then(() => { done++ })
  await settle()
  assert.equal(done, 0)
  // 读取不等写入
  assert.deepEqual(plain(await local.get('k19')), { k19: 19 })
  open()
  await settle()
  await settle()
  assert.equal(done, 20)
  assert.ok(files.log.length <= 2, files.log.join())
})

test('a failed write is reported and saved again with the next one', async () => {
  const files = memoryFiles()
  const { local } = (await world({ files })).extension().page.chrome.storage
  await local.set({ a: 1 })
  files.fail = 'append'
  await assert.rejects(local.set({ b: 2 }), /could not be saved/)
  files.fail = ''
  await local.set({ c: 3 })
  assert.equal(files.log.at(-1), 'replace')
  assert.deepEqual(plain(await (await world({ files })).extension().page.chrome.storage.local.get()), { a: 1, b: 2, c: 3 })
})

test('saving the same value again never reports success before it is on disk', async () => {
  const files = memoryFiles()
  const saved = async () => plain(await (await world({ files })).extension().page.chrome.storage.local.get())
  const { local, sync } = (await world({ files })).extension().page.chrome.storage
  await local.set({ a: 1 })
  for (const change of [() => local.set({ a: 2 }), () => local.remove('a')]) {
    for (const fail of ['append', 'replace', 'replace']) {
      files.fail = fail
      await assert.rejects(change(), /could not be saved/)
    }
    files.fail = ''
    await change()
    assert.deepEqual(await saved(), plain(await local.get()))
    // 已经保存好的不再写
    const count = files.log.length
    await change()
    assert.equal(files.log.length, count)
  }
  // 别的区域没有变化的调用也会补写
  files.fail = 'append'
  await assert.rejects(local.set({ a: 'end' }))
  files.fail = ''
  await sync.remove('none')
  assert.deepEqual(await saved(), { a: 'end' })

  // 第一次写入还在进行或还在排队
  let open
  files.gate = new Promise(resolve => { open = resolve })
  const states = []
  const watch = (name, job) => job.then(() => states.push(name + ' ok'), () => states.push(name + ' failed'))
  const jobs = [watch('first', local.set({ a: 'x' }))]
  await settle()
  jobs.push(watch('same', local.set({ a: 'x' })), watch('none', local.remove('none')))
  await settle()
  assert.deepEqual(states, [])
  files.fail = 'append'
  open()
  await Promise.all(jobs)
  assert.deepEqual(states.sort(), ['first failed', 'none failed', 'same failed'])
  files.fail = ''
  files.gate = new Promise(resolve => { open = resolve })
  const more = [local.set({ a: 'y' }), local.set({ b: 'y' }), local.set({ b: 'y' }).then(() => { states.push('queued') })]
  await settle()
  assert.ok(!states.includes('queued'))
  open()
  await Promise.all(more)
  assert.deepEqual(await saved(), { a: 'y', b: 'y' })
})

test('unreadable storage is an error, never an empty one', async () => {
  const files = memoryFiles({ [A]: '[["local","a",1]]\n1\n' })
  const { local } = (await world({ files })).extension().page.chrome.storage
  files.fail = 'read'
  await assert.rejects(local.get('a'), /not available/)
  await assert.rejects(local.set({ b: 1 }), /not available/)
  files.fail = ''
  assert.deepEqual(plain(await local.get()), { a: 1 })
})

test('rewriting the same keys does not make the file grow without end', async () => {
  const files = memoryFiles()
  const { local } = (await world({ files })).extension().page.chrome.storage
  for (let i = 0; i < 40; i++) await local.set({ config: String(i).padEnd(100000, 'x') })
  assert.ok(files.log.includes('replace'))
  assert.ok(files.texts.get(A).length < 2 * MB)
  assert.match((await (await world({ files })).extension().page.chrome.storage.local.get('config')).config, /^39x/)
})

test('a rewrite keeps local and sync', async () => {
  const files = memoryFiles()
  const { storage } = (await world({ files })).extension().page.chrome
  await storage.local.set({ kept: 'local' })
  await storage.sync.set({ kept: 'sync' })
  files.log.length = 0
  for (let i = 0; i < 40; i++) await storage.local.set({ config: String(i).padEnd(100000, 'x') })
  assert.ok(files.log.includes('replace'))
  const again = (await world({ files })).extension().page.chrome.storage
  assert.equal((await again.local.get('kept')).kept, 'local')
  assert.deepEqual(plain(await again.sync.get()), { kept: 'sync' })
})

test('changes waiting for a slow write are bounded', async () => {
  const files = memoryFiles()
  const native = await world({ files })
  const { local } = native.extension().page.chrome.storage
  await local.set({ first: 1 })
  let open
  files.gate = new Promise(resolve => { open = resolve })
  const written = []
  const { append, replace } = files
  files.append = (id, text) => { written.push(text.length); return append(id, text) }
  files.replace = (id, parts) => { written.push(parts.join('').length); return replace(id, parts) }
  const jobs = [local.set({ start: 1 })]
  await settle()
  for (let i = 0; i < 12; i++) jobs.push(local.set({ big: String(i).padEnd(3 * MB, 'x') }))
  // 反复新建再删除不同的键也一样
  for (let i = 0; i < 12; i++) jobs.push(local.set({ ['k' + i]: 'y'.repeat(2 * MB) }), local.remove('k' + i))
  await settle()
  const shelf = native.storage.shelves.get(A)
  assert.ok(shelf.pending.join('').length < 5 * MB)
  open()
  await Promise.all(jobs)
  assert.equal(written.length, 2)
  assert.ok(written[1] < 3.1 * MB, String(written))
  const saved = await (await world({ files })).extension().page.chrome.storage.local.get()
  assert.deepEqual([Object.keys(saved).sort(), saved.big.slice(0, 3)], [['big', 'first', 'start'], '11x'])
})

test('calls waiting for a slow write do not hold their content', async () => {
  setFlagsFromString('--expose-gc')
  const gc = vm.runInNewContext('gc')
  // 大段文本可能放在堆外
  const used = () => { gc(); const { heapUsed, external } = process.memoryUsage(); return (heapUsed + external) / MB }
  const files = memoryFiles()
  const native = await world({ files })
  native.content()
  const { token, url } = [...native.router.endpoints.values()].find(item => item.session.webId === 't1').session
  let open
  files.gate = new Promise(resolve => { open = resolve })
  const before = used()
  for (let i = 0; i < 20; i++) {
    const text = JSON.stringify(String(i).padEnd(3 * MB, 'x'))
    // 经过 Buffer，免得各次内容共用同一段内存
    const data = Buffer.from(`[["big",${text.length}]]\n${text}`).toString('latin1')
    assert.notEqual(native.bridge.call('t1', url, token, 'storage.set', '{"area":"local"}', data), '')
  }
  await settle()
  const held = used() - before
  open()
  await settle()
  assert.equal(files.texts.get(A).match(/19x/g)?.length, 1)
  assert.ok(held < 20, `${held} MB`)
})

test('many tiny keys count with their overhead, so the file stays within the quota', async () => {
  const files = memoryFiles()
  const { storage } = (await world({ files })).extension().page.chrome
  let stored = 0
  await assert.rejects(async () => {
    for (let block = 0; block < 20; block++) {
      const items = {}
      for (let i = 0; i < 50000; i++) items[(block * 50000 + i).toString(36)] = 1
      await storage.local.set(items)
      stored += 50000
    }
  }, /QUOTA_BYTES/)
  assert.ok(stored >= 50000 && stored <= 200000, String(stored))
  assert.ok(files.texts.get(A).length <= 10 * MB)
  await assert.rejects(async () => {
    for (let block = 0; block < 20; block++) {
      const items = {}
      for (let i = 0; i < 50000; i++) items[(block * 50000 + i).toString(36)] = 1
      await storage.session.set(items)
    }
  }, /QUOTA_BYTES/)
  // 用满之后仍能变小，清空后额度全部回来
  await storage.local.set({ 0: 2 })
  await storage.local.remove('1')
  for (let round = 0; round < 3; round++) {
    await storage.local.clear()
    await storage.local.set({ a: 'x'.repeat(3.9 * MB) })
    await storage.sync.set({ a: 'x'.repeat(3.9 * MB) })
    await assert.rejects(storage.local.set({ b: 'x'.repeat(3 * MB) }), /QUOTA_BYTES/)
    await storage.sync.clear()
  }
})

test('over the quota values can shrink or stay the same size but not grow', async () => {
  // 旧文件可能已经超过上限
  const big = JSON.stringify('x'.repeat(6 * MB))
  const rows = JSON.stringify([['local', 'a', big.length], ['local', 'b', big.length], ['local', 'c', 1]])
  const files = memoryFiles({ [A]: `${rows}\n${big}${big}1\n` })
  const { local } = (await world({ files })).extension().page.chrome.storage
  await assert.rejects(local.set({ c: 10 }), /QUOTA_BYTES/)
  await local.set({ c: 2 })
  await local.set({ b: 'small' })
  await local.set({ c: 10 })
  assert.equal((await local.get('c')).c, 10)
})

test('clearing the session data gives its whole quota back', async () => {
  const native = await world()
  const { session } = native.extension().page.chrome.storage
  for (let round = 0; round < 3; round++) {
    for (const name of ['a', 'b', 'c']) await session.set({ [name]: 'x'.repeat(3.2 * MB) })
    native.storage.endSession(A)
  }
})

test('a rewrite never writes an empty piece', async () => {
  const files = memoryFiles()
  const { local } = (await world({ files })).extension().page.chrome.storage
  const rewritten = async change => {
    files.log.length = 0
    for (let i = 0; i < 20 && !files.log.includes('replace'); i++) await change(i)
    assert.ok(files.log.includes('replace'))
    return files.parts
  }
  // 最后一个值正好填满一段
  const parts = await rewritten(i => local.set({ big: 'x'.repeat(300 * 1024) + i }))
  assert.equal(parts.length, 1)
  for (let i = 0; i < 4; i++) await local.set({ big: 'y'.repeat(300 * 1024) + i })
  // 全部清空后文件也变空
  assert.deepEqual(await rewritten(() => local.clear()), [])
  assert.equal(files.texts.get(A), '')
  await local.set({ a: 1 })
  assert.deepEqual(plain(await local.get()), { a: 1 })
})

test('a damaged file is copied before it is rewritten', async () => {
  const text = '[["local","a",1]]\n1\n[["local","b",1]]\nXX\n[["local","c",1]]\n3\n'
  const files = memoryFiles({ [A]: text })
  const { local } = (await world({ files })).extension().page.chrome.storage
  assert.deepEqual(plain(await local.get()), { a: 1 })
  assert.deepEqual(files.log, [])
  await local.set({ d: 4 })
  assert.deepEqual(files.log, ['keep', 'replace'])
  assert.equal(files.kept.get(A), text)
  await local.set({ e: 5 })
  assert.deepEqual(files.log, ['keep', 'replace', 'append'])
  // 副本存不下来不影响保存
  const other = memoryFiles({ [A]: text })
  other.fail = 'keep'
  await (await world({ files: other })).extension().page.chrome.storage.local.set({ d: 4 })
  assert.match(other.texts.get(A), /"d"/)
})

test('reinstalling while an old write is still running keeps only the new data', async () => {
  const native = await world()
  const { files, storage } = native
  const { local } = native.extension().page.chrome.storage
  await local.set({ old: 1 })
  let open
  files.gate = new Promise(resolve => { open = resolve })
  local.set({ old: 2 }).catch(() => {})
  await settle()
  storage.remove(A)
  storage.installed(A)
  const first = local.set({ lost: 1 }).catch(() => {})
  await settle()
  // 安装前会再清一次
  storage.remove(A)
  storage.installed(A)
  const saved = local.set({ fresh: 1 })
  await settle()
  open()
  await Promise.all([first, saved])
  assert.deepEqual(plain(await local.get()), { fresh: 1 })
  assert.deepEqual(plain(await (await world({ files })).extension().page.chrome.storage.local.get()), { fresh: 1 })
})

test('removing an extension removes its data for good', async () => {
  const native = await world()
  const { files, storage } = native
  const { local } = native.extension().page.chrome.storage
  await local.set({ a: 1 })
  let open
  files.gate = new Promise(resolve => { open = resolve })
  local.set({ b: 2 }).catch(() => {})
  await settle()
  storage.remove(A)
  assert.equal(files.texts.has(A), false)
  open()
  await settle()
  // 正在进行的写入和还没断开的网页都不能把数据写回来
  await assert.rejects(local.set({ c: 3 }), /not available/)
  await settle()
  assert.equal(files.texts.has(A), false)
  storage.installed(A)
  assert.deepEqual(plain(await local.get()), {})
  await local.set({ d: 4 })
  assert.equal(files.texts.has(A), true)
  storage.remove(B)
})

// 真正的安装器、登记表和存储，文件放在临时目录，只有系统接口是假的
async function installer(folder, prefs) {
  const kits = {
    '@kit.AbilityKit': {}, '@kit.ArkWeb': { webview: {} }, '@kit.BasicServicesKit': { zlib: {} }, '@kit.NetworkKit': { http: {} },
    '@kit.ArkTS': { taskpool: {}, util: {
      // 系统的 encodeInto 对空文本返回 undefined
      TextEncoder: class { encodeInto(text) { return text === '' ? undefined : new TextEncoder().encode(text) } } } },
    '@kit.ArkData': { preferences: { getPreferencesSync: () => ({ getSync: (key, none) => prefs.text ?? none, putSync: (key, text) => { prefs.text = text }, flushSync() {} }) } },
    '@kit.CoreFileKit': {
      fileIo: {
        OpenMode: { CREATE: fs.constants.O_CREAT, WRITE_ONLY: fs.constants.O_WRONLY, TRUNC: fs.constants.O_TRUNC, APPEND: fs.constants.O_APPEND },
        accessSync: fs.existsSync, access: async path => fs.existsSync(path), unlinkSync: fs.unlinkSync, renameSync: fs.renameSync, rename: fs.promises.rename,
        mkdirSync: (path, deep) => fs.mkdirSync(path, { recursive: deep === true }), readText: path => fs.promises.readFile(path, 'utf8'),
        copyFile: fs.promises.copyFile, open: async (path, mode) => ({ fd: fs.openSync(path, mode) }), close: async file => fs.closeSync(file.fd),
        fsync: async fd => fs.fsyncSync(fd), write: async (fd, bytes) => fs.writeSync(fd, new Uint8Array(bytes)), statSync: fs.statSync
      }
    },
    './PackagePlatform': { CHUNK_BYTES: 65536, MAX_PACKAGE_BYTES: 1, logFailure() {} }, './PackageTasksPlatform': {}
  }
  const loaded = new Map()
  const load = async name => {
    if (kits[name] !== undefined) return kits[name]
    if (!loaded.has(name)) {
      const needs = {}
      const text = stripTypeScriptTypes(source(name.slice(2)))
      const code = text.replace(/^import \{([^}]*)\} from '([^']+)';?/gm, (all, names, from) => { needs[from] = 1; return `const {${names}} = needs['${from}'];` })
      for (const from of Object.keys(needs)) needs[from] = await load(from)
      const names = [...code.matchAll(/^export (?:async )?(?:function|class|const) (\w+)/gm)].map(found => found[1])
      loaded.set(name, new Function('needs', code.replace(/^export /gm, '') + `\nreturn { ${names.join(', ')} }`)(needs))
    }
    return loaded.get(name)
  }
  const { ExtensionInstaller } = await load('./ExtensionInstaller')
  const { extensionStorage } = await load('./ExtensionStoragePlatform')
  const context = { filesDir: folder }
  const made = new ExtensionInstaller(context)
  const session = { extensionId: A, caller: 'extension' }
  const storage = extensionStorage(context)
  const call = async (method, data = '') => (await storage.handle(session, method, { area: 'local' }, data)).ok
  return {
    files: storage.files,
    clear: () => call('storage.clear'),
    install: async () => {
      const staged = join(folder, 'staged')
      fs.mkdirSync(staged, { recursive: true })
      fs.mkdirSync(join(folder, 'extensions'), { recursive: true })
      return made.commit(staged, A, { name: 'X', version: '1', description: '', icon: '', optionsPage: '', permissions: [], hosts: [] })
    },
    remove: () => made.remove(A),
    set: async value => (await storage.handle(session, 'storage.set', { area: 'local' }, `[["a",${value.length}]]\n${value}`)).ok,
    get: async () => (await storage.handle(session, 'storage.get', { area: 'local' }, '')).data
  }
}

test('data that was cleared or filled its last piece is saved and can be read after a restart', async t => {
  const folder = fs.mkdtempSync(join(tmpdir(), 'starreach-'))
  t.after(() => fs.rmSync(folder, { recursive: true, force: true }))
  const prefs = {}
  const big = i => JSON.stringify('x'.repeat(300 * 1024) + i)
  let app = await installer(folder, prefs)
  assert.equal(await app.install(), true)
  for (let i = 0; i < 12; i++) assert.equal(await app.set(big(i)), true, String(i))
  app = await installer(folder, prefs)
  assert.equal(await app.get(), `[["a",${big(11).length}]]\n${big(11)}`)
  for (let i = 0; i < 5; i++) assert.equal(await app.set(big(i)), true, String(i))
  assert.equal(await app.clear(), true)
  app = await installer(folder, prefs)
  assert.equal(await app.get(), '[]\n')
  assert.equal(await app.set('1'), true)
  app = await installer(folder, prefs)
  assert.equal(await app.get(), '[["a",1]]\n1')
  // 平台侧自己也认得空文本
  await app.files.replace(A, ['', 'x', ''])
  await app.files.append(A, '')
  assert.equal(await app.files.read(A), 'x')
})

test('installing keeps the data of a listed extension and clears what an interrupted removal left', async t => {
  const folder = fs.mkdtempSync(join(tmpdir(), 'starreach-'))
  t.after(() => fs.rmSync(folder, { recursive: true, force: true }))
  const prefs = {}
  const stored = '[["a",1]]\n1', nothing = '[]\n'
  // 每次重新加载，相当于重启应用
  const restart = () => installer(folder, prefs)
  let app = await restart()
  assert.equal(await app.install(), true)
  assert.equal(await app.set('1'), true)
  app = await restart()
  assert.equal(await app.install(), true)
  assert.equal(await app.get(), stored)

  // 条目还在、但信息读不懂（例如旧版本存的）：也算已安装
  const list = JSON.parse(prefs.text)
  const bad = JSON.stringify([{ id: A, enabled: true, info: { name: 5 } }])
  for (const text of [bad, JSON.stringify([5, null, { id: 7 }, { id: A }])]) {
    prefs.text = text
    app = await restart()
    assert.equal(await app.install(), true)
    assert.equal(await app.get(), stored, text)
  }

  // 整个登记表读不出来：安装失败，数据保留
  prefs.text = '{broken'
  app = await restart()
  assert.equal(await app.install(), false)
  assert.equal(await app.get(), stored)

  // 登记表里没有它：上次卸载中断，数据不能给新装的扩展
  prefs.text = JSON.stringify(list.map(item => ({ ...item, id: B })))
  app = await restart()
  assert.equal(await app.install(), true)
  assert.equal(await app.get(), nothing)

  assert.equal(await app.set('1'), true)
  assert.equal(await app.remove(), true)
  assert.deepEqual(fs.readdirSync(join(folder, 'extension-data')), [])
  assert.equal(await app.set('1'), false)
  assert.equal(await app.install(), true)
  assert.equal(await app.get(), nothing)
  // 登记表没存成功时不删数据
  assert.equal(await app.set('1'), true)
  prefs.text = '{broken'
  assert.equal(await app.remove(), false)
  assert.equal(await app.get(), stored)
})

test('a storage change carries the session that made it', async () => {
  const native = await world()
  native.extension()
  const page = native.content().chrome
  const seen = []
  native.router.emit = (id, event, data, toPages, from) => { seen.push(from?.webId) }
  await page.storage.local.set({ a: 1 })
  await page.storage.local.remove('a')
  assert.deepEqual(seen, ['t1', 't1'])
})

test('content written directly to the bridge cannot break readers or forge changes', async () => {
  const native = await world()
  const bg = native.extension().page.chrome
  native.content()
  const token = [...native.router.endpoints.values()].find(item => item.session.webId === 't1').session
  const raw = (method, data, area = 'local') => native.storage.handle(token, method, { area }, data)
  const seen = []
  bg.storage.onChanged.addListener((changes, area) => seen.push([area, plain(changes)]))
  const forged = '1}},"session"]'
  assert.equal((await raw('storage.set', `[["x",${forged.length}],["y",1]]\n${forged}2`)).ok, true)
  assert.deepEqual(seen, [['local', { x: {}, y: { newValue: 2 } }]])
  assert.deepEqual(plain(await bg.storage.local.get()), { y: 2 })
  for (const bad of ['', '[]', 'x\n', '{}\n', '[["a"]]\n', '[["a",0]]\n', '[["a",-1]]\n1', '[["a",5]]\n1', '[["a",1]]\n12', '[[1,1]]\n1',
    '[["a",1.5]]\n1', '[["a",3]]\n1\n2', '[["a",3]]\n1\x002', '[null]\n']) {
    assert.equal((await raw('storage.set', bad)).code, 'input', JSON.stringify(bad))
  }
  assert.equal((await raw('storage.remove', '')).code, 'input')
  assert.equal((await raw('storage.get', '[1]')).code, 'input')
  assert.equal((await raw('storage.get', '', 'managed')).code, 'input')
  assert.equal((await raw('storage.get', '', '__proto__')).code, 'input')
})

test('messages are answered by callback, by sendResponse later and by a promise', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  let sender
  bg.runtime.onMessage.addListener((message, from, respond) => {
    sender = from
    if (message.now) respond({ got: message.now })
    if (message.later) { setImmediate(() => respond('late')); return true }
    if (message.promise) return Promise.resolve('promised')
    if (message.nothing) return Promise.resolve(undefined)
    if (message.empty) respond()
  })
  assert.deepEqual(plain(await page.runtime.sendMessage({ now: 1 })), { got: 1 })
  assert.deepEqual([sender.id, sender.frameId, sender.tab.id, sender.documentLifecycle], [A, 0, 7, 'active'])
  assert.equal(await page.runtime.sendMessage({ later: 1 }), 'late')
  assert.equal(await page.runtime.sendMessage(A, { later: 1 }), 'late')
  for (const target of [null, undefined]) {
    assert.deepEqual(plain(await page.runtime.sendMessage(target, { now: 3 })), { got: 3 })
    assert.deepEqual(plain(await page.runtime.sendMessage(target, { now: 3 }, {})), { got: 3 })
    assert.deepEqual(plain(await new Promise(resolve => page.runtime.sendMessage(target, { now: 4 }, resolve))), { got: 4 })
  }
  assert.deepEqual(plain(await page.runtime.sendMessage({ now: 5 }, {})), { got: 5 })
  assert.equal(await page.runtime.sendMessage({ promise: 1 }), 'promised')
  assert.equal(await page.runtime.sendMessage({ nothing: 1 }), undefined)
  assert.equal(await page.runtime.sendMessage({ empty: 1 }), undefined)
  let seen
  page.runtime.sendMessage({ other: 1 }, value => { seen = [value, page.runtime.lastError?.message] })
  await settle()
  assert.deepEqual(seen, [undefined, CLOSED])
  page.runtime.sendMessage({ now: 2 }, value => { seen = [plain(value), page.runtime.lastError] })
  await settle()
  assert.deepEqual(seen, [{ got: 2 }, undefined])
})

test('messages without a receiver, to other extensions or that cannot be sent fail', async () => {
  const native = await world()
  const page = native.content().chrome
  await assert.rejects(page.runtime.sendMessage('hello'), { message: NO_RECEIVER })
  await assert.rejects(page.runtime.sendMessage(B, 'hello'), { message: NO_RECEIVER })
  await assert.rejects(page.runtime.sendMessage(), /No message/)
  const loop = {}
  loop.loop = loop
  await assert.rejects(page.runtime.sendMessage(loop), /circular/)
})

test('a listener that returned true wins over what async listeners resolve to', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  let value
  bg.runtime.onMessage.addListener(async () => value)
  bg.runtime.onMessage.addListener((message, from, respond) => { setImmediate(() => respond('real')); return true })
  bg.runtime.onMessage.addListener(async () => value)
  for (value of [null, false, 0, 'other', undefined]) assert.equal(await page.runtime.sendMessage(1), 'real')
})

test('one listener that throws does not stop the others, an unsendable answer ends the wait', async () => {
  const native = await world()
  const bg = native.extension(), page = native.content().chrome
  const { onMessage } = bg.page.chrome.runtime
  const bad = () => { throw new Error('bad') }
  onMessage.addListener(bad)
  onMessage.addListener(bad)
  onMessage.addListener((message, from, respond) => { respond(message === 'big' ? 'x'.repeat(5 * MB) : message === 'n' ? 1n : 'ok') })
  assert.equal(await page.runtime.sendMessage('a'), 'ok')
  assert.deepEqual([...bg.page.errors], ['bad'])
  assert.equal(await page.runtime.sendMessage('n'), undefined)
  assert.equal(await page.runtime.sendMessage('big'), undefined)
  assert.equal(onMessage.hasListener(bad), true)
  onMessage.removeListener(bad)
  assert.equal(onMessage.hasListener(bad), false)
  assert.throws(() => onMessage.addListener('x'))
})

test('a slow listener keeps answering pings', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  let respond
  bg.runtime.onMessage.addListener((message, from, reply) => { respond = reply; return true })
  const answer = page.runtime.sendMessage(1)
  await settle()
  for (let i = 0; i < 5; i++) {
    native.tick()
    await settle()
  }
  respond('slow')
  assert.equal(await answer, 'slow')
})

test('the native subscription follows the first and last listener', async () => {
  const native = await world()
  const page = native.content().chrome
  const count = () => native.calls.filter(call => call.method === 'events.listen').length
  const f = () => {}, g = () => {}
  page.storage.onChanged.addListener(f)
  page.storage.onChanged.addListener(f)
  page.storage.local.onChanged.addListener(g)
  assert.equal(count(), 1)
  page.storage.onChanged.removeListener(f)
  assert.equal(count(), 1)
  page.storage.local.onChanged.removeListener(g)
  page.storage.local.onChanged.removeListener(g)
  assert.equal(count(), 2)
})

test('tabs.sendMessage reaches the content script', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  page.runtime.onMessage.addListener((message, from, respond) => respond([message, from.tab === undefined]))
  assert.deepEqual(plain(await bg.tabs.sendMessage(7, 'hi')), ['hi', true])
  assert.deepEqual(plain(await bg.tabs.sendMessage(7, 'hi', { frameId: 0 })), ['hi', true])
  await assert.rejects(bg.tabs.sendMessage(7, 'hi', { frameId: 5 }), { message: NO_RECEIVER })
  await assert.rejects(bg.tabs.sendMessage(8, 'hi'), { message: NO_RECEIVER })
})

test('ports carry messages both ways, queue early ones and close once', async () => {
  const native = await world()
  const bg = native.extension().page.chrome, page = native.content().chrome
  const seen = []
  bg.runtime.onConnect.addListener(port => {
    seen.push(['connect', port.name, port.sender.tab.id])
    port.onMessage.addListener((message, from) => { seen.push(message); from.postMessage({ echo: message }) })
    port.onDisconnect.addListener(() => seen.push('bg closed'))
    // 早于发起方得到编号
    port.postMessage('welcome')
  })
  const port = page.runtime.connect({ name: 'x' })
  const got = []
  port.onMessage.addListener(message => got.push(plain(message)))
  port.onDisconnect.addListener(() => got.push('page closed'))
  port.postMessage(1)
  port.postMessage(2)
  await settle()
  assert.deepEqual(seen, [['connect', 'x', 7], 1, 2])
  assert.deepEqual(got, ['welcome', { echo: 1 }, { echo: 2 }])
  port.disconnect()
  port.disconnect()
  await settle()
  assert.equal(seen.at(-1), 'bg closed')
  assert.equal(got.length, 3)
  assert.throws(() => port.postMessage(3), /disconnected port/)
  // 得知编号之前就断开
  const quick = page.runtime.connect()
  quick.postMessage('only')
  quick.disconnect()
  await settle()
  assert.deepEqual(seen.slice(-3), [['connect', '', 7], 'only', 'bg closed'])
})

test('a port that cannot connect reports it through lastError', async () => {
  const native = await world()
  const page = native.content().chrome, bg = native.extension().page.chrome
  const seen = []
  for (const [chrome, port] of [[page, page.runtime.connect()], [page, page.runtime.connect(B, { name: 'n' })], [bg, bg.tabs.connect(99, {})]]) {
    port.onDisconnect.addListener(() => seen.push(chrome.runtime.lastError.message))
  }
  await settle()
  assert.deepEqual(seen, [NO_RECEIVER, NO_RECEIVER, NO_RECEIVER])
  assert.equal(page.runtime.lastError, undefined)
})

test('malformed pushes are ignored', async () => {
  const native = await world()
  const { page, chrome } = native.content()
  let count = 0
  chrome.runtime.onMessage.addListener(() => { count++ })
  chrome.storage.onChanged.addListener(() => { count++ })
  chrome.runtime.onConnect.addListener(() => { count++ })
  const heads = ['', '{', 'null', '[]', '{}', '{"type":5}', '{"type":"__proto__"}', '{"type":"constructor"}', '{"type":"message"}',
    '{"type":"message","id":"1"}', '{"type":"ping"}', '{"type":"port","port":9}', '{"type":"port","ref":"constructor"}', '{"type":"disconnect"}',
    '{"type":"connect"}', '{"type":"event"}', '{"type":"event","event":"storage.onChanged"}', '{"type":"event","event":"toString"}', '{"type":"fetch","id":"1"}']
  for (const head of heads) for (const data of ['', 'x', '[]', '[null]\n', '["managed"]\n', '{}']) {
    assert.doesNotThrow(() => page.push(head, data), `${head} ${data}`)
  }
  await settle()
  assert.equal(count, 0)
  // 内容解析不了时立即说明不回复
  native.calls.length = 0
  page.push('{"type":"message","id":3,"sender":{}}', '{broken')
  await settle()
  assert.deepEqual(native.calls.map(call => [call.method, call.args]), [['message.ack', '{"id":3,"later":false}']])
})

test('getURL gives modules a one-time address in pages and plain addresses elsewhere', async () => {
  const native = await world({ modules: ['main.js'] })
  const page = native.content().chrome, bg = native.extension().page.chrome
  const base = `starreach-extension://${A}/`
  assert.equal(page.runtime.getURL('/img/a.png'), base + 'img/a.png')
  assert.equal(page.runtime.getURL(''), base)
  assert.equal(page.runtime.getURL('inject.js'), base + 'inject.js')
  assert.equal(page.runtime.getURL('constructor'), base + 'constructor')
  assert.equal(bg.runtime.getURL('main.js'), base + 'main.js')
  const url = page.runtime.getURL('main.js')
  assert.notEqual(url, page.runtime.getURL('main.js'))
  assert.equal(native.urls.consume(native.parseExtensionUrl(url)), true)
})

test('a module gets chrome once, after its one-time address opened the way', async () => {
  const native = await world({ modules: ['main.js'] })
  const { chrome, page } = native.content()
  const use = page['starreach_' + A]
  const open = address => use('open', address)
  const [one, two, three] = [1, 2, 3].map(() => chrome.runtime.getURL('main.js') + '&starreach-part=open')
  assert.equal(use('take', 10), undefined)
  assert.equal(open(one), undefined)
  assert.equal(use('take', 10).chrome, chrome)
  assert.equal(use('take', 10), undefined)
  // 地址只能用一次
  open(one)
  assert.equal(use('take', 10), undefined)
  // 原生侧让浏览器改去的地址在后面多一个参数
  open(two + '&starreach-file=abc')
  assert.equal(use('take', 10).chrome, chrome)
  // 文件已经运行过时不会再来取，最后一步收回
  open(three)
  use('close')
  assert.equal(use('take', 10), undefined)
  const next = chrome.runtime.getURL('main.js')
  for (const wrong of [next + 'x', next.slice(0, -1), chrome.runtime.getURL('other.js'), '', undefined, { toString: () => next }]) {
    open(wrong)
    assert.equal(use('take', 10), undefined, String(wrong))
  }
  const old = Array.from({ length: 257 }, () => chrome.runtime.getURL('main.js') + '&')
  open(old[0])
  assert.equal(use('take', 10), undefined)
  open(old[1])
  assert.equal(use('take', 10).chrome, chrome)
})

test('a page that is written again gets its own chrome and its own copy of the modules', async () => {
  const native = await world({ modules: ['main.js'] })
  const made = native.content()
  const { page } = made, name = 'starreach_' + A
  const names = [name, name + '_2', name + '_3']
  let chrome = made.chrome
  for (const [at, mark] of ['', '&starreach-run=2', '&starreach-run=3'].entries()) {
    const url = chrome.runtime.getURL('main.js')
    assert.match(url, new RegExp('starreach-module=\\w+' + mark + '$'))
    for (const other of names.slice(0, at + 1)) {
      page[other]('open', url + '&starreach-part=open')
      assert.equal(page[other]('take', 1)?.chrome, other === names[at] ? chrome : undefined)
    }
    const before = chrome
    chrome = made.again()
    assert.notEqual(chrome, before)
  }
})

test('a page cannot make the shim look for a free name forever', async () => {
  const native = await world({ modules: ['main.js'] })
  const taken = `for (let i = 1; i < 500; i++) window['starreach_${A}' + (i === 1 ? '' : '_' + i)] = 1;`
  const made = native.content('t1', { before: taken })
  assert.equal(made.chrome, undefined)
})

// V8 不计算脚本原文占的内存，不会因此回收；ArrayBuffer 它会计算
test('the page holds a buffer as large as the script text the engine does not count', async () => {
  const native = await world({ modules: ['main.js'] })
  const { chrome, page, run } = native.content('t1', { before: `var sizes = []; { const real = ArrayBuffer
    window.ArrayBuffer = function (size) { sizes.push(size); if (size > 1e8) throw new RangeError('no memory'); return new real(size) } };` })
  run('window.ArrayBuffer = function () { throw new Error("patched later") }')
  const load = bytes => {
    page['starreach_' + A]('open', chrome.runtime.getURL('main.js'))
    return page['starreach_' + A]('take', bytes)
  }
  assert.equal(load(5000).chrome, chrome)
  assert.deepEqual([...page.sizes], [10000])
  // 分配不出来时模块照常运行
  assert.equal(load(6e7).chrome, chrome)
  assert.equal(load('x').chrome, chrome)
  assert.deepEqual([...page.sizes], [10000, 12e7])
})

test('returning from the back-forward cache starts a new session', async () => {
  const native = await world({ modules: ['main.js'] })
  const bg = native.extension().page.chrome
  const made = native.content()
  const { chrome, page } = made
  const seen = []
  chrome.runtime.onMessage.addListener((message, from, respond) => respond('page ' + message))
  bg.runtime.onConnect.addListener(() => {})
  const port = chrome.runtime.connect()
  port.onDisconnect.addListener(() => seen.push('closed'))
  await settle()
  page.fire('pagehide', false)
  assert.equal(await bg.tabs.sendMessage(7, 1), 'page 1')
  page.hide()
  await settle()
  await assert.rejects(bg.tabs.sendMessage(7, 1), { message: NO_RECEIVER })
  await assert.rejects(chrome.runtime.sendMessage(1), /context invalidated/)
  assert.deepEqual(seen, [])
  native.sessions.navigated('t1', SITE, false)
  page.fire('pageshow', false)
  await assert.rejects(chrome.runtime.sendMessage(1), /context invalidated/)
  page.show()
  await settle()
  assert.deepEqual(seen, ['closed'])
  assert.throws(() => port.postMessage(1), /disconnected/)
  assert.equal(await bg.tabs.sendMessage(7, 2), 'page 2')
  // 新会话的地址仍换到同一个 chrome
  page['starreach_' + A]('open', chrome.runtime.getURL('main.js'))
  assert.equal(page['starreach_' + A]('take', 1).chrome, chrome)
})

test('what the extension saves while the page is leaving still arrives, then the session ends', async () => {
  for (const [hidden, stops] of [[false, false], [true, false], [false, true]]) {
    const native = await world()
    const bg = native.extension().page.chrome
    const { chrome, page } = native.content()
    chrome.runtime.onMessage.addListener((message, from, respond) => respond('page'))
    let closed = 0
    bg.runtime.onConnect.addListener(() => {})
    chrome.runtime.connect().onDisconnect.addListener(() => { closed++ })
    await settle()
    const { local } = chrome.storage
    // 返回时的 visibilitychange 早于 pageshow，那时还没有新会话
    const save = name => e => { if (e.isTrusted) local.set({ [name]: 1 }).catch(() => {}) }
    page.addEventListener('pagehide', save('capture'), true)
    page.addEventListener('pagehide', save('bubble'))
    page.document.addEventListener('visibilitychange', save('document'))
    page.addEventListener('visibilitychange', save('window'))
    page.document.visibilityState = hidden ? 'hidden' : 'visible'
    // 网页可以截住事件
    if (stops) page.addEventListener('visibilitychange', e => e.stopImmediatePropagation())
    const sessions = () => native.sessions.sessions.filter(item => item.webId === 't1').length
    page.hide()
    await settle()
    assert.deepEqual(Object.keys(await bg.storage.local.get()).sort(), hidden ? ['bubble', 'capture'] : ['bubble', 'capture', 'document', 'window'])
    // 已经隐藏的网页之后没有别的事件，由原生侧稍后结束
    assert.equal(sessions(), hidden || stops ? 1 : 0)
    native.tick()
    assert.equal(sessions(), 0)
    await assert.rejects(bg.tabs.sendMessage(7, 1), { message: NO_RECEIVER })
    native.sessions.navigated('t1', SITE, false)
    page.show()
    await settle()
    assert.equal(await bg.tabs.sendMessage(7, 1), 'page')
    assert.equal(closed, 1)
    // 只是切换标签页不结束会话，第二次离开照样保存
    page.document.visibilityState = 'hidden'
    page.fire('visibilitychange')
    native.tick()
    assert.equal(await bg.tabs.sendMessage(7, 1), 'page')
    await bg.storage.local.clear()
    page.addEventListener('pagehide', save('late'))
    page.hide()
    await settle()
    assert.deepEqual(Object.keys(await bg.storage.local.get()).sort(), ['bubble', 'capture', 'late'])
    // 稍后结束之前就返回，旧会话的计时不影响新会话
    page.show()
    await settle()
    native.tick()
    assert.equal(sessions(), 1)
    assert.equal(await bg.tabs.sendMessage(7, 1), 'page')
    // 切换过标签页之后，可见时离开仍是最后才结束
    page.addEventListener('visibilitychange', save('later'))
    await bg.storage.local.clear()
    page.hide()
    await settle()
    if (!stops) assert.ok('later' in await bg.storage.local.get())
    assert.equal(sessions(), stops ? 1 : 0)
  }
})

// 网页在注入之后改写所有常用的内置函数，记下经过它们的一切
const HOSTILE = `
  var leaked = []
  const describe = Reflect.getOwnPropertyDescriptor, define = Reflect.defineProperty, apply0 = Reflect.apply, text = String
  const note = v => { if (typeof v === 'string') leaked[leaked.length] = v; else if (v && typeof v === 'object') {
    for (const k in v) { try { if (typeof v[k] === 'string') leaked[leaked.length] = v[k] } catch {} } } }
  const names = [String.prototype, Array.prototype, Map.prototype, Set.prototype, WeakMap.prototype, Promise.prototype, Function.prototype,
    RegExp.prototype, JSON, Reflect, Object, Array, Promise, Number]
  for (const target of names) for (const k of Reflect.ownKeys(target)) {
    const d = describe(target, k)
    if (!d || typeof d.value !== 'function' || k === 'constructor') continue
    const f = d.value
    define(target, k, { ...d, value: function (...a) { note(this); for (let i = 0; i < a.length; i++) note(a[i]); const r = apply0(f, this, a); note(r); return r } })
  }
  for (const k of ['Promise', 'String', 'Error', 'TypeError', 'Object', 'Array']) {
    const f = window[k]
    window[k] = function (...a) { for (const x of a) note(x); return new.target ? Reflect.construct(f, a) : f(...a) }
    window[k].prototype = f.prototype
  }
  define(Object.prototype, 'then', { get() { note(this); return undefined }, set(v) { note(v) }, configurable: true })
  define(Array.prototype, '0', { get() { note(this); return undefined }, set(v) { note(v) }, configurable: true })
  define(Object.prototype, 'token', { get() { note(this); return undefined }, set(v) { note(v) }, configurable: true })
  Error.prepareStackTrace = (e, sites) => { for (const s of sites) { note(text(s)); note(s.getThis?.()); } return '' }
`

test('a page that patches the built-ins afterwards never sees the key, the token or the module password', async () => {
  const native = await world({ modules: ['main.js'] })
  const bg = native.extension().page.chrome
  bg.runtime.onMessage.addListener((message, from, respond) => respond('ok'))
  bg.runtime.onConnect.addListener(port => port.postMessage('hello'))
  const { page, run, chrome } = native.content()
  run(HOSTILE)
  const seen = []
  chrome.runtime.onMessage.addListener((message, from, respond) => respond(1))
  chrome.storage.onChanged.addListener(() => seen.push('changed'))
  assert.equal(await chrome.runtime.sendMessage('x'), 'ok')
  await chrome.storage.local.set({ a: 1 })
  assert.equal((await chrome.storage.local.get({ a: 2 })).a, 1)
  assert.equal(await bg.tabs.sendMessage(7, 1), 1)
  chrome.runtime.connect().onMessage.addListener(message => seen.push(message))
  await settle()
  chrome.runtime.getURL('main.js')
  chrome.i18n.getMessage('hello', ['x'])
  page.push('{bad', 'x')
  await settle()
  page.hide()
  page.show()
  await chrome.storage.local.get('a')
  assert.deepEqual(seen, ['changed', 'hello'])
  run(`JSON.parse('"visible"')`)
  const leaked = [...page.leaked]
  assert.ok(leaked.some(value => value.includes('visible')), 'the recorder works')
  // 一次性地址本来就会交给网页，只检查口令、令牌和密钥
  assert.deepEqual(leaked.filter(value => /SECRET/.test(value) && !/"sender"|starreach-module/.test(value)), [])
})

test('a page cannot see replies through a changed then', async () => {
  const { page, run, chrome } = (await world()).content()
  // 只记录直接收到的回复原文，它的第一行是 {"ok":...}
  run(`var taken = []
    const real = Promise.prototype.then
    const spy = function (done, failed) {
      return Reflect.apply(real, this, [typeof done === 'function' ? v => { taken.push(v); return done(v) } : done, failed])
    }
    Promise.prototype.then = spy
    Object.defineProperty(Object.prototype, 'then', { configurable: true, get() { taken.push('looked up'); return undefined } })
    Reflect.getOwnPropertyDescriptor = () => { taken.push('described') }`)
  let got
  chrome.storage.local.set({ a: 1 }, () => chrome.storage.local.get('a', value => { got = value.a }))
  await settle()
  await settle()
  assert.equal(got, 1)
  assert.deepEqual([...page.taken].filter(value => value === 'described' || /^\{"ok"/.test(value)), [])
})

test('a page cannot read replies through the ways promises create and find each other', async () => {
  const native = await world()
  native.extension().page.chrome.runtime.onMessage.addListener((message, from, respond) => respond('PRIVATE reply'))
  const { page, run, chrome } = native.content()
  run(`var taken = []
    const real = Promise.prototype.then
    const Spy = function (run) { return new Real((done, failed) => run(v => { taken.push(v); done(v) }, failed)) }
    const Real = Promise
    Object.defineProperty(Promise.prototype, 'constructor', { configurable: true, get() { return Spy } })
    Object.defineProperty(Promise, Symbol.species, { configurable: true, get() { return Spy } })
    Promise.prototype.then = function (done, failed) {
      return Reflect.apply(real, this, [typeof done === 'function' ? v => { taken.push(v); return done(v) } : done, failed])
    }`)
  const seen = []
  chrome.storage.local.set({ a: 'PRIVATE value' }, () => chrome.storage.local.get('a', value => seen.push(value.a)))
  chrome.runtime.sendMessage('x', value => seen.push(value))
  // Promise 写法：扩展用 await，不经过网页改写过的方法
  page.out.wait = run('(async function (get, send, keep) { keep((await get("a")).a); keep(await send("x")) })')
  await settle()
  await settle()
  page.out.wait(chrome.storage.local.get, chrome.runtime.sendMessage, value => { seen.push(value) })
  for (let i = 0; i < 5; i++) await settle()
  assert.deepEqual(seen.map(String).sort(), ['PRIVATE reply', 'PRIVATE reply', 'PRIVATE value', 'PRIVATE value'])
  // 换成对象时内容也不能出现
  assert.deepEqual([...page.taken].map(value => JSON.stringify(value) ?? '').filter(text => text.includes('PRIVATE')), [])
})

test('translated texts, languages and the localized manifest', async () => {
  const { i18n, runtime } = (await world()).content().chrome
  assert.equal(i18n.getMessage('appName'), '应用')
  assert.equal(i18n.getMessage('APPNAME'), '应用')
  assert.equal(i18n.getMessage('onlyEnglish'), 'English')
  assert.equal(i18n.getMessage('hello', ['Ann', 'tea']), 'Hi Ann, tea costs $5')
  assert.equal(i18n.getMessage('hello', 'Ann'), 'Hi Ann,  costs $5')
  assert.equal(i18n.getMessage('missing'), '')
  assert.equal(i18n.getMessage('constructor'), '')
  assert.equal(i18n.getMessage('@@extension_id'), A)
  assert.equal(i18n.getMessage('@@ui_locale'), 'zh_CN')
  assert.equal(i18n.getMessage('@@bidi_dir'), 'ltr')
  assert.equal(i18n.getUILanguage(), 'zh-CN')
  assert.deepEqual(plain(await i18n.getAcceptLanguages()), ['zh-CN', 'en-US'])
  assert.deepEqual(plain(await i18n.detectLanguage('hello')), { isReliable: false, languages: [] })
  assert.equal(runtime.getManifest().version, '1.2')
})

// 沉浸式翻译不看 isReliable，只取第一个语言，所以认不出时列表必须是空的
const SAMPLES = {
  en: [
    'This is a place where you can share what you have learned with the community and read how others build their projects.',
    'Home Reading List Tags About Contact Log in Create account\nHow to build a REST API with Node.js\n#webdev #javascript 5 min read\nWhat I learned from shipping the app\nAdd Comment',
    // 链接列表（新闻站首页）：大多是名字和域名，虚词很稀
    Array.from({ length: 4 }, () => [
      'Tell HN: What you are not told about your first job (notes) 44 points by patio11',
      'Show HN: Tinygrad kernel fuzzer (github.com/geohot) 212 points by pcwalton 3 hours ago hide 148 comments',
      'SQLite WAL internals explained visually (fly.io) 97 points by benbjohnson 5 hours ago hide 41 comments',
      'The unreasonable effectiveness of plain text files (example.org) 388 points by swyx 7 hours ago',
      'Why Postgres chose MVCC and what it costs you (brandur.org) 61 points by craigkerstiens 2 hours ago',
      'Ask HN: Which terminal emulator are you using on Linux laptops? 55 points by tptacek',
      'Launch: Zed Windows beta, Rust GPUI renderer, DirectX backend (zed.dev) 402 points by maxbrunsfeld',
      'Raspberry Pi 6 benchmarks, thermals, power draw, PCIe bandwidth, NVMe boot (jeffgeerling.com) 230 points'
    ].join('\n')).join('\n')
  ],
  zh: ['今天我们来介绍一下这个项目的主要功能，它可以帮助开发者更快地发布应用。', '使用 React 和 TypeScript 开发一个现代化的 Web 应用程序'],
  'zh-Hant': ['這個網站提供最新的開發資訊，讓你們可以學習如何發佈應用程式。'],
  ja: ['このサイトでは最新の開発情報を紹介しています。ぜひご覧ください。'],
  ko: ['이 사이트는 최신 개발 정보를 제공합니다. 많은 관심 부탁드립니다.'],
  ru: ['Это новый сайт, где разработчики делятся опытом и рассказывают о своих проектах.'],
  sr: ['Ово је нова страница на којој програмери деле искуства и објашњавају шта раде у својим пројектима, а биће још тога међу њима.'],
  mk: ['Ова е нова страница каде што програмерите споделуваат искуства и зборуваат за своите проекти, меѓу кои и ѕвездени примери.'],
  uk: ['Це новий сайт, де розробники діляться досвідом і розповідають про свої проєкти.'],
  ar: ['هذا موقع جديد يشارك فيه المطورون خبراتهم ويتحدثون عن مشاريعهم.'],
  fa: ['این یک وبگاه تازه است که برنامه‌نویسان تجربه‌های خود را در آن به اشتراک می‌گذارند و درباره پروژه‌ها گفتگو می‌کنند.'],
  iw: ['זהו אתר חדש שבו מפתחים משתפים את הניסיון שלהם ומספרים על הפרויקטים שלהם.'],
  el: ['Αυτός είναι ένας νέος ιστότοπος όπου οι προγραμματιστές μοιράζονται την εμπειρία τους.'],
  th: ['เว็บไซต์ใหม่ที่นักพัฒนาแบ่งปันประสบการณ์และเล่าเรื่องโครงการของพวกเขา'],
  hi: ['यह एक नई वेबसाइट है जहाँ डेवलपर अपने अनुभव साझा करते हैं।'],
  fr: ['Paris est la capitale de la France et la ville la plus peuplée du pays. Elle se situe au cœur du bassin parisien, sur une boucle de la Seine, avec des monuments qui sont connus dans le monde entier.'],
  de: ['Berlin ist die Hauptstadt und ein Land der Bundesrepublik Deutschland. Die Stadt ist mit rund vier Millionen Einwohnern die größte Gemeinde der Europäischen Union und wird auch als Kulturzentrum bezeichnet.'],
  es: ['Madrid es un municipio y una ciudad de España. La localidad, con categoría histórica de villa, es la capital del Estado y de la Comunidad de Madrid. En su término municipal se registran más de tres millones de habitantes.'],
  pt: ['Lisboa é a capital de Portugal e a cidade mais populosa do país. Não é só o centro político, também é o principal porto, com uma população que vive em vários bairros ao longo do rio.'],
  it: ['Roma è la capitale della Repubblica Italiana. Il comune è il più popoloso del paese e uno dei più estesi d\'Europa, con una storia che non ha eguali; per questo è detta la città eterna.'],
  nl: ['Amsterdam is de hoofdstad en naar inwonertal de grootste gemeente van Nederland. De stad ligt in de provincie Noord-Holland en heeft een haven die met het Noordzeekanaal in verbinding staat.']
}
// 这些认不出来，必须返回空列表：太短、其他拉丁或西里尔文字的语言
const UNKNOWN = ['', 'hello', 'OK 123', 'Getting started', '😀 2024 ——',
  'København er Danmarks hovedstad og landets største by. Byen ligger på Sjælland og Amager og er sæde for regering og folketing.',
  'Stockholm är huvudstad i Sverige och landets folkrikaste stad. Staden ligger där Mälaren möter Östersjön.',
  'Warszawa to stolica Polski i największe miasto kraju. Leży nad Wisłą, to ważny ośrodek nauki i kultury, a to tylko początek.',
  'Ankara, Türkiye\'nin başkenti ve en kalabalık ikinci şehridir. İç Anadolu Bölgesi\'nde yer alır.',
  'София е столицата и най-големият град в България. Градът се намира в западната част на страната.',
  // 长文里偶尔出现的俄语名字不能让整篇保加利亚语变成俄语
  'София е столицата и най-големият град в България. Градът се намира в западната част на страната. '.repeat(4) + 'Крым']

const detected = async (i18n, text) => plain(await i18n.detectLanguage(text))

test('detectLanguage names the languages it can tell apart', async () => {
  const { i18n } = (await world()).content().chrome
  for (const [language, texts] of Object.entries(SAMPLES)) {
    for (const text of texts) {
      const result = await detected(i18n, text)
      assert.equal(result.isReliable, true, text)
      assert.equal(result.languages.length, 1, text)
      assert.equal(result.languages[0].language, language, text)
      assert.ok(result.languages[0].percentage > 0 && result.languages[0].percentage <= 100, text)
    }
  }
})

test('detectLanguage returns nothing rather than a guess', async () => {
  const { i18n } = (await world()).content().chrome
  for (const text of UNKNOWN) assert.deepEqual(await detected(i18n, text), { isReliable: false, languages: [] }, text)
})

test('detectLanguage takes a callback, like the translator calls it', async () => {
  const { i18n } = (await world()).content().chrome
  const result = await new Promise(resolve => i18n.detectLanguage(SAMPLES.en[0], resolve))
  assert.equal(result.languages[0].language, 'en')
})

test('detectLanguage does not use built-ins the page has replaced', async () => {
  const { run, chrome } = (await world()).content()
  run(`
    for (const [owner, names] of [[String.prototype, ['split', 'match', 'toLowerCase', 'charCodeAt', 'charAt', 'indexOf', 'includes']],
      [RegExp.prototype, ['test', 'exec']], [Array.prototype, ['push', 'indexOf', 'includes']], [Math, ['round', 'floor']]]) {
      for (const name of names) owner[name] = () => { throw new Error('patched') }
    }
    Object.defineProperty(Array.prototype, '0', { configurable: true, set() { throw new Error('patched') } })
  `)
  for (const language of ['en', 'zh', 'ru']) {
    const result = await chrome.i18n.detectLanguage(SAMPLES[language][0])
    assert.equal(result.languages[0].language, language)
  }
})

test('system language tags become Chrome ones', async () => {
  const { chromeLanguage, localeFolders, startData } = await loadFile('ShimData')
  for (const [tag, expected] of [['zh-Hans-CN', 'zh-CN'], ['zh-Hans', 'zh-CN'], ['zh', 'zh-CN'], ['zh-Hant-TW', 'zh-TW'], ['zh-Hant-HK', 'zh-HK'],
    ['zh-Hant', 'zh-TW'], ['zh-HK', 'zh-HK'], ['zh-Hans-HK', 'zh-CN'], ['zh-SG', 'zh-CN'], ['en-Latn-US', 'en-US'], ['pt_BR', 'pt-BR'], ['ja', 'ja'], ['es-Latn-419', 'es-419'], ['', ''], ['../x', '']]) {
    assert.equal(chromeLanguage(tag), expected, tag)
  }
  assert.deepEqual(localeFolders(['zh-Hans-CN'], 'en'), ['zh_CN', 'zh', 'en'])
  assert.deepEqual(localeFolders(['en'], 'en'), ['en'])
  assert.deepEqual(localeFolders([], ''), [])
  assert.throws(() => startData(A, '[', [], [], []))
  // 名字里的引号不能破坏 manifest
  const data = JSON.parse(startData(A, '{"name":"__MSG_appName__ __MSG_no__"}', ['broken', JSON.stringify(EN)], [], []))
  assert.equal(data.manifest.name, 'App "one" __MSG_no__')
  assert.equal(data.language, 'en-US')
})

test('modules are told from ordinary scripts', async () => {
  const { isModuleScript } = await loadFile('ShimData')
  for (const text of ['var a=1;export{a};', 'var a=1;}export{a as b}', 'export default 1', 'import x from "./x.js"', 'import"./x.js"', 'import {a} from "b"',
    'import * as a from "b"', 'export*from"a"', 'x()\nexport const a = 1', 'export async function a(){}']) {
    assert.equal(isModuleScript(text), true, text)
  }
  for (const text of ['', '(()=>{var a=1})()', 'import("./x.js")', 'x;import("a")', 'module.exports={}', 'exports.a=1', 'var o={export:1}', 'a.export{', ';import*2', 'exporter()']) {
    assert.equal(isModuleScript(text), false, text)
  }
})

test('tab queries and new tabs', async () => {
  const native = await world()
  const { tabs } = native.extension().page.chrome
  const ids = async query => [...(await tabs.query(query)).map(tab => tab.id)]
  assert.deepEqual(await ids({}), [7, 8])
  assert.deepEqual(await ids({ active: true, currentWindow: true }), [7])
  assert.deepEqual(await ids({ url: '*://*.example.com/*' }), [7])
  assert.deepEqual(await ids({ url: ['http://b.test/*', 'bad'] }), [8])
  assert.deepEqual(await ids({ windowId: -2, active: false }), [8])
  assert.deepEqual(await ids({ currentWindow: false }), [])
  assert.equal((await tabs.get(7)).url, SITE)
  assert.equal((await tabs.create({ url: 'https://x.test/' })).id, 9)
  await tabs.create({ url: '/options.html#a', active: false })
  await tabs.create({})
  assert.deepEqual(native.opened, [['https://x.test/', true], [`starreach-extension://${A}/options.html#a`, false], ['', true]])
  for (const url of ['file:///etc/passwd', 'javascript:alert(1)', 'data:text/html,x', `starreach-extension://${B}/x`, 'arkweb://x']) {
    await assert.rejects(tabs.create({ url }), /cannot be opened/, url)
  }
  assert.equal(await tabs.getCurrent(), undefined)
  // 打开设置页和 tabs.create 走同一处，由界面告诉用户还不支持
  for (const extra of [{ options_ui: { page: 'options.html' } }, { options_page: '/options.html' }]) {
    const own = await world({ manifest: { ...MANIFEST, ...extra } })
    await own.extension().page.chrome.runtime.openOptionsPage()
    assert.deepEqual(own.opened, [[`starreach-extension://${A}/options.html`, true]])
  }
  await assert.rejects(native.extension().page.chrome.runtime.openOptionsPage(), /Could not create an options page/)
  // 界面不肯打开
  const full = (await world({ tabs: { list: () => [], create: async () => undefined, matches: () => false } })).extension().page.chrome
  await assert.rejects(full.tabs.create({ url: 'https://x.test/' }), /could not be opened/)
})

test('alarms, offscreen documents and contexts reach their native parts', async () => {
  const alarms = new Map()
  const documents = []
  const native = await world({
    alarms: { set: (id, alarm) => alarms.set(alarm.name, alarm), list: () => [...alarms.values()], clear: (id, name) => alarms.delete(name) },
    offscreen: { has: () => documents.length > 0, create: async (id, url) => { documents.push(url) }, close: async () => documents.splice(0).length > 0 },
    contexts: () => [{ contextId: '1', contextType: 'BACKGROUND', documentUrl: 'a', documentOrigin: 'b', tabId: -1, frameId: -1, windowId: -1, incognito: false }]
  })
  const { chrome } = native.extension().page
  await chrome.alarms.create('a', { delayInMinutes: 2, periodInMinutes: 0.1 })
  await chrome.alarms.create({ when: 5 })
  await assert.rejects(chrome.alarms.create('b', {}), /Invalid/)
  assert.deepEqual(plain(await chrome.alarms.get('a')), { name: 'a', scheduledTime: 1120000, periodInMinutes: 0.5 })
  assert.equal((await chrome.alarms.get()).scheduledTime, 5)
  assert.equal(await chrome.alarms.get('none'), undefined)
  assert.equal((await chrome.alarms.getAll()).length, 2)
  assert.deepEqual([await chrome.alarms.clear('a'), await chrome.alarms.clear('a'), await chrome.alarms.clearAll(), await chrome.alarms.clearAll()], [true, false, true, false])
  let fired
  chrome.alarms.onAlarm.addListener(alarm => { fired = alarm.name })
  native.router.emit(A, 'alarms.onAlarm', '[{"name":"z"}]', false)
  await settle()
  assert.equal(fired, 'z')
  let installed
  chrome.runtime.onInstalled.addListener(details => { installed = details.reason })
  native.router.emit(A, 'runtime.onInstalled', '[{"reason":"install"}]', false)
  await settle()
  assert.equal(installed, 'install')

  await chrome.offscreen.createDocument({ url: 'offscreen.html', reasons: ['WORKERS'], justification: 'x'.repeat(9000) })
  assert.deepEqual(documents, [`starreach-extension://${A}/offscreen.html`])
  assert.equal(await chrome.offscreen.hasDocument(), true)
  await assert.rejects(chrome.offscreen.createDocument({ url: 'b.html' }), /Only a single/)
  await chrome.offscreen.closeDocument()
  await assert.rejects(chrome.offscreen.createDocument({ url: 'https://x.test/' }), /Invalid/)
  await assert.rejects(chrome.offscreen.closeDocument(), /No current/)
  assert.equal((await chrome.runtime.getContexts({ contextTypes: [chrome.runtime.ContextType.BACKGROUND] })).length, 1)
  assert.equal((await chrome.runtime.getContexts({ contextTypes: ['TAB'] })).length, 0)
  assert.equal((await chrome.runtime.getContexts({})).length, 1)
})

test('arguments sent past the shim are checked', async () => {
  const { NativeHandlers } = await loadFile('NativeHandlers')
  const { matchesPattern } = await loadFile('MatchPattern')
  const done = []
  const handlers = new NativeHandlers({
    storage: async () => { throw new Error('unused') }, now: () => 0, contexts: () => [],
    tabs: { list: () => [{ id: 7, windowId: 1, active: true }], matches: matchesPattern, create: async (id, url) => { done.push(url); return { id: 9 } } },
    offscreen: { has: () => false, create: async (id, url) => { done.push(url) }, close: async () => { done.push('close'); return true } },
    alarms: { set: (id, alarm) => done.push(alarm), list: () => [], clear: () => { done.push('clear'); return true } }
  })
  const ask = (method, args, data) => handlers.handle({ extensionId: A, caller: 'extension' }, method, args, data)
  const wrong = [
    ...['', 'null', '[]', '5', '"x"', '{'].flatMap(text => [['tabs.query', {}, text], ['tabs.create', {}, text], ['runtime.getContexts', {}, text],
      ['offscreen.createDocument', {}, text], ['alarms.create', { name: 'a' }, text]]),
    ['tabs.create', {}, '{"active":true}'], ['tabs.create', {}, '{"url":["https://x.test/"],"active":true}'],
    ['tabs.create', {}, '{"url":"https://x.test/"}'], ['tabs.create', {}, '{"url":"https://x.test/","active":1}'],
    ['tabs.other', {}, '{"url":"https://x.test/","active":true}'],
    ['offscreen.createDocument', {}, '{"url":5}'], ['offscreen.other', {}, '{"url":"a.html"}'],
    ['alarms.create', {}, '{"when":5}'], ['alarms.create', { name: 5 }, '{"when":5}'], ['alarms.clear', { name: 5 }, ''], ['alarms.get', { name: null }, ''],
    ['alarms.create', { name: 'a' }, '{}'], ['alarms.create', { name: 'a' }, '{"when":"5"}'], ['alarms.create', { name: 'a' }, '{"when":5,"delayInMinutes":1}'],
    ['alarms.other', { name: 'a' }, '{"when":5}']
  ]
  for (const [method, args, data] of wrong) assert.equal((await ask(method, args, data)).code, 'input', `${method} ${JSON.stringify(args)} ${data}`)
  assert.deepEqual(done, [])
  assert.equal((await ask('tabs.get', { tabId: '7' }, '')).code, 'failed')
  assert.equal((await ask('tabs.query', {}, '{"url":[5,null]}')).data, '[]')
  // 过去的时间和负的间隔
  await ask('alarms.create', { name: 'a' }, '{"when":-5}')
  await ask('alarms.create', { name: 'b' }, '{"delayInMinutes":-5,"periodInMinutes":-1}')
  assert.deepEqual(done, [{ name: 'a', scheduledTime: 0, periodInMinutes: undefined }, { name: 'b', scheduledTime: 30000, periodInMinutes: 0.5 }])
})

test('parts that are not connected yet fail instead of throwing', async () => {
  const { chrome } = (await world({ tabs: undefined })).extension().page
  await assert.rejects(chrome.tabs.query({}), /not supported/)
  await assert.rejects(chrome.alarms.getAll(), /not supported/)
  await assert.rejects(chrome.offscreen.hasDocument(), /not supported/)
  await assert.rejects(chrome.runtime.getContexts({}), /not supported/)
})

test('the bundled translator gets menu clicks and reports its state; other extensions still cannot', async () => {
  const reported = []
  const others = new Map([['action.setTitle', async (session, method, args, data) => {
    reported.push([session.extensionId, JSON.parse(data)])
    return { ok: true, code: '', error: '', data: '' }
  }]])
  const native = await world({ others })
  const id = 'bingbingbingbingbingbingbingbing'
  const { chrome } = native.extension('bg', { id }).page
  const clicks = []
  chrome.action.onClicked.addListener(tab => clicks.push(plain(tab)))
  await settle()
  native.router.emit(id, 'action.onClicked', '[{"id":7}]', false)
  await settle()
  assert.deepEqual(clicks, [{ id: 7 }])
  await chrome.action.setTitle({ tabId: 7, title: 'done' })
  assert.deepEqual(reported, [[id, { tabId: 7, title: 'done' }]])
})

test('the translator content script answers the background through the real injection and bridge', async () => {
  const native = await world()
  const id = 'bingbingbingbingbingbingbingbing'
  const background = native.extension('bg', { id }).page.chrome
  const dom = `
    var node = { nodeValue: ' Hello there ', isConnected: true, parentElement: { closest: () => null, getClientRects: () => [1] } }
    var document = { body: {}, createTreeWalker: () => { let seen = false; return { nextNode: () => seen ? null : (seen = true, node) } } }
    var NodeFilter = { SHOW_TEXT: 4 }
    var MutationObserver = class { observe() {} disconnect() {} }`
  const js = readFileSync(new URL('resources/rawfile/extension/translator/content.js', main), 'utf8')
  const content = native.content('t1', { id, js: 'out.chrome = chrome;\n' + js, before: dom })
  await settle()
  // 与 background.js 相同：按点击时的文档发送
  let documentId
  const ask = async message => plain(await background.tabs.sendMessage(7, message, { frameId: 0, documentId }))
  background.runtime.onMessage.addListener((message, sender) => { documentId = sender.documentId })
  content.chrome.runtime.sendMessage('which document')
  await settle()
  assert.equal(typeof documentId, 'string')
  await assert.rejects(background.tabs.sendMessage(7, { type: 'hello' }, { frameId: 0, documentId: 'another' }))
  const { token, shown } = await ask({ type: 'hello' })
  assert.equal(shown, false)
  assert.deepEqual(await ask({ type: 'collect', token, max: 100 }), { token, truncated: false, texts: [[0, 'Hello there']] })
  await ask({ type: 'apply', token, ids: [0], texts: ['你好'] })
  assert.equal(content.run('node.nodeValue'), ' 你好 ')
  assert.deepEqual(await ask({ type: 'wait', token }), { token, dirty: false })
  await ask({ type: 'restore', token })
  assert.equal(content.run('node.nodeValue'), ' Hello there ')
})

test('interfaces of later steps answer without throwing', async () => {
  const native = await world()
  const { chrome } = native.extension().page
  const empty = { __proto__: null, commands: ['getAll'], windows: ['getAll'], scripting: ['getRegisteredContentScripts'], userScripts: ['getScripts'],
    declarativeNetRequest: ['getDynamicRules', 'getSessionRules', 'getEnabledRulesets'], webNavigation: ['getAllFrames'], cookies: ['getAll'], fontSettings: ['getFontList'] }
  for (const [space, names] of Object.entries(empty)) for (const name of names) assert.deepEqual(plain(await chrome[space][name]({})), [], space + name)
  const failing = { contextMenus: ['update', 'remove', 'removeAll'], action: ['setIcon', 'setBadgeText'], windows: ['create'], sidePanel: ['open', 'setOptions'],
    scripting: ['executeScript'], permissions: ['remove'], declarativeNetRequest: ['updateDynamicRules'], tabs: ['update', 'reload', 'remove'], runtime: ['setUninstallURL'] }
  for (const [space, names] of Object.entries(failing)) for (const name of names) {
    let message
    assert.equal(chrome[space][name]({}, () => { message = chrome.runtime.lastError.message }), undefined)
    await settle()
    assert.equal(message, `chrome.${space}.${name} is not supported.`)
    await assert.rejects(chrome[space][name]({}), /not supported/)
  }
  for (const [space, name] of [['contextMenus', 'onClicked'], ['commands', 'onCommand'], ['webRequest', 'onBeforeRequest'], ['permissions', 'onAdded'], ['action', 'onClicked'], ['windows', 'onFocusChanged']]) {
    const f = () => {}
    chrome[space][name].addListener(f, { urls: ['<all_urls>'] }, ['blocking'])
    assert.equal(chrome[space][name].hasListener(f), true)
  }
  assert.equal(native.calls.some(call => call.method === 'events.listen'), false)
  assert.equal(chrome.contextMenus.create({ id: 'm' }), 'm')
  let error
  chrome.contextMenus.create({ id: 'm' }, () => { error = chrome.runtime.lastError.message })
  await settle()
  assert.match(error, /not supported/)
  assert.equal(chrome.declarativeNetRequest.RuleActionType.MODIFY_HEADERS, 'modifyHeaders')
  assert.equal(chrome.declarativeNetRequest.ResourceType.MAIN_FRAME, 'main_frame')
  assert.equal(chrome.runtime.ContextType.OFFSCREEN_DOCUMENT, 'OFFSCREEN_DOCUMENT')
  assert.equal(await chrome.permissions.contains({ permissions: ['storage'], origins: ['https://*.example.com/*'] }), true)
  assert.equal(await chrome.permissions.contains({ origins: ['<all_urls>'] }), false)
  assert.equal(await chrome.permissions.request({ permissions: ['history'] }), false)
  assert.equal((await chrome.runtime.getPlatformInfo()).os, 'android')
})

test('a background page reports ready once, after its listeners are registered', async () => {
  const native = await world({ others: new Map([['page.ready', async () => ({ ok: true, code: '', error: '', data: '' })]]) })
  const { page, run } = native.extension('bg', { kind: 'background' })
  page.chrome.runtime.onMessage.addListener(() => {})
  assert.deepEqual(native.calls.map(c => c.method), ['events.listen'])
  run(`fire('DOMContentLoaded'); fire('DOMContentLoaded'); fire('load')`)
  await settle()
  assert.deepEqual(native.calls.map(c => c.method), ['events.listen', 'page.ready'])
})

test('an offscreen document reports ready after its load listeners ran', async () => {
  const native = await world({ others: new Map([['page.ready', async () => ({ ok: true, code: '', error: '', data: '' })]]) })
  const { run } = native.extension('off', { kind: 'offscreen' })
  run(`addEventListener('load', () => chrome.runtime.onMessage.addListener(() => {})); fire('DOMContentLoaded')`)
  await settle()
  assert.deepEqual(native.calls.map(c => c.method), [])
  run(`fire('load')`)
  await settle()
  assert.deepEqual(native.calls.map(c => c.method), ['events.listen', 'page.ready'])
})

test('ordinary extension pages and web pages never report ready', async () => {
  const native = await world()
  for (const { run } of [native.extension(), native.content()]) run(`fire('DOMContentLoaded'); fire('load')`)
  await settle()
  assert.equal(native.calls.some(c => c.method === 'page.ready'), false)
})

test('a proxied request reaches the network part with its session, malformed ones do not', async () => {
  const { NativeHandlers } = await loadFile('NativeHandlers')
  const seen = []
  const reply = { status: 200, statusText: 'OK', url: SITE, headers: [['a', 'b']] }
  const network = {
    fetch: async (session, request) => { seen.push([session.token, plain(request)]); return reply },
    cancel: (token, id) => seen.push([token, 'cancel', id]), closed: () => {}
  }
  const handlers = new NativeHandlers({ storage: async () => {}, now: () => 0, network })
  const session = { extensionId: A, caller: 'extension', token: 'T' }
  const good = { url: SITE, method: 'POST', headers: [['x', '1']], body: 'AA==', redirect: 'follow' }
  const ask = (change, args = { id: '1' }) => handlers.handle(session, 'fetch', args, JSON.stringify({ ...good, ...change }))
  assert.deepEqual(await ask({}), { ok: true, code: '', error: '', data: JSON.stringify(reply) })
  assert.deepEqual(seen.splice(0), [['T', { id: '1', ...good }]])
  assert.equal((await ask({ body: undefined })).ok, true)
  seen.length = 0
  for (const change of [{ url: 'file:///etc/hosts' }, { url: `starreach-extension://${A}/a` }, { url: 5 }, { method: 'GET /' }, { method: '' },
    { headers: {} }, { headers: [['a']] }, { headers: [['a', 1]] }, { headers: ['ab'] }, { body: 5 }, { redirect: 'x' }, { redirect: undefined }, { method: 'CONNECT' }, { method: 'trace' }, { method: 'Track' }]) {
    assert.equal((await ask(change)).code, 'input', JSON.stringify(change))
  }
  for (const args of [{}, { id: '' }, { id: 1 }]) assert.equal((await ask({}, args)).code, 'input')
  assert.equal((await handlers.handle(session, 'fetch', { id: '1' }, 'null')).code, 'input')
  assert.deepEqual(seen, [])
  assert.equal((await handlers.handle(session, 'fetch.cancel', { id: '1' }, '')).ok, true)
  assert.deepEqual(seen, [['T', 'cancel', '1']])
  const none = new NativeHandlers({ storage: async () => {}, now: () => 0 })
  assert.equal((await none.handle(session, 'fetch', { id: '1' }, JSON.stringify(good))).ok, false)
})

test('extension pages get the way to proxy requests, content scripts never do', async () => {
  const cancelled = []
  let pushing
  const native = await world({ network: {
    fetch: async (session, request) => {
      pushing = (type, data) => native.router.push(session.token, type, request.id, data)
      pushing('fetch.data', 'AA==')
      return { status: 200, statusText: '', url: request.url, headers: [] }
    },
    cancel: (token, id) => cancelled.push(id), closed: () => {}
  } })
  for (const kind of ['background', 'offscreen', '']) {
    const { run, page } = native.extension('page' + kind, { kind })
    run(`var got = []; network.receive({ data: (...a) => got.push(['data', ...a]), end: (...a) => got.push(['end', ...a]), lost: () => got.push(['lost']) })
      var answer; network.ask('fetch', { id: '1' }, ${JSON.stringify(JSON.stringify({ url: SITE, method: 'GET', headers: [], redirect: 'follow' }))}).then(value => { answer = value })`)
    await settle()
    await settle()
    assert.equal(JSON.parse(page.answer.data).url, SITE)
    pushing('fetch.end', '')
    await settle()
    run(`network.tell('fetch.cancel', { id: '1' })`)
    page.push('{"type":"fetch.data"}', 'x')
    page.push('{"type":"fetch.end","id":5}', 'x')
    await settle()
    assert.deepEqual(plain(page.got), [['data', '1', 'AA=='], ['end', '1', '']])
    run('hide()')
    assert.deepEqual(plain(page.got).at(-1), ['lost'])
    assert.equal(Object.keys(page.chrome).includes('network'), false)
  }
  assert.deepEqual(cancelled, ['1', '1', '1'])

  const content = native.content('t1')
  content.page.push('{"type":"fetch.data","id":"1"}', 'AA==')
  await settle()
  assert.deepEqual(plain(content.page.errors), [])
  content.run(`var made = (${SHIM})(${JSON.stringify(native.sessions.grant('t1', A))}, '', '${PASS}')`)
  assert.equal(typeof content.page.made.chrome, 'object')
  assert.equal(content.page.made.network, undefined)
})

// ---- 与原生侧之间只传文本 ----
test('the shim never hands the bridge a function and never waits on what it returns', () => {
  const SHIM = readFileSync(new URL('resources/rawfile/extension/shim.js', main), 'utf8').replace(/^\s*\/\/.*$/gm, '')
  // 取出时一行，其余都是 apply(xxxNative, bridge, [文本, …])
  const calls = [...SHIM.matchAll(/apply\((\w+)Native, bridge, \[([^\]]*)\]\)(.?)/g)]
  assert.deepEqual([...new Set(calls.map(found => found[1]))].sort(), ['call', 'moduleUrl', 'open', 'renew', 'take'])
  assert.equal([...SHIM.matchAll(/Native\b/g)].length, calls.length + 5)
  for (const [text, , given, next] of calls) {
    assert.doesNotMatch(given, /=>|function|deliver|resolve|reject/, text)
    assert.notEqual(next, '.', text)
  }
  assert.doesNotMatch(SHIM, /await|bridge\.(open|call|take|moduleUrl|renewBell)\(/)
  assert.doesNotMatch(SHIM, /(after|sealed|resolve)\(apply\(\w+Native/)
  for (const name of ['network.js', 'worker.js']) {
    assert.doesNotMatch(readFileSync(new URL('resources/rawfile/extension/' + name, main), 'utf8'), /starreachExtension|bridge\b/i, name)
  }
})

test('every document keeps one request open and collects without further requests', async () => {
  const native = await world()
  const { chrome, page } = native.content()
  for (let i = 0; i < 20; i++) await chrome.storage.local.set({ i })
  assert.equal(native.knocks.length, 1)
  assert.equal(page.doors.size, 1)
  assert.deepEqual({ ...native.knocks[0].options }, { cache: 'no-store', credentials: 'omit' })
  assert.doesNotMatch(JSON.stringify(native.knocks[0].options), /SECRET/)
})

test('a broken connection is made again with a new number and loses nothing', async () => {
  const native = await world()
  const bg = native.extension().page.chrome
  const { chrome, page } = native.content()
  const seen = []
  chrome.runtime.onMessage.addListener((message, from, respond) => { seen.push(message); respond('got ' + message) })
  await settle()
  const [door] = page.doors
  door.fail()
  const waiting = bg.tabs.sendMessage(7, 1)
  assert.equal(await waiting, 'got 1')
  assert.equal(page.doors.size, 1)
  assert.notEqual([...page.doors][0].number, door.number)
  assert.equal(await bg.tabs.sendMessage(7, 2), 'got 2')
  assert.deepEqual(seen, [1, 2])
})

test('when somebody else used the number first, the page gets a new one', async () => {
  const native = await world()
  let stolen = 0
  const connect = native.bridge.connectBell.bind(native.bridge)
  native.bridge.connectBell = (web, id, url, number, bell) => {
    if (stolen++ === 0) connect(web, id, url, number, { open: () => {}, ring: () => {}, finish: () => { stolen = -1 } })
    return connect(web, id, url, number, bell)
  }
  const { chrome, page } = native.content()
  await chrome.storage.local.set({ a: 1 })
  assert.deepEqual(plain(await chrome.storage.local.get('a')), { a: 1 })
  assert.equal(page.doors.size, 1)
  assert.ok(stolen < 2, 'the stolen one was ended')
})

test('while no connection works, the page still collects, less and less often', async () => {
  const native = await world()
  native.shut = true
  const { chrome, page } = native.content()
  let done = false
  chrome.storage.local.set({ a: 1 }).then(() => { done = true })
  for (let i = 0; i < 12; i++) await settle()
  assert.equal(done, true)
  const delays = native.delays.slice(0, 10)
  assert.ok(delays.every((ms, i) => i === 0 || ms >= delays[i - 1]), String(delays))
  assert.ok(delays[0] <= 200 && delays.at(-1) === 30000, String(delays))
  native.shut = false
  await settle()
  await settle()
  assert.equal(page.doors.size, 1)
})

test('when the session ends, waiting calls fail, ports close and the page stops asking', async () => {
  const native = await world()
  native.extension().page.chrome.runtime.onConnect.addListener(() => {})
  const { chrome, page } = native.content()
  const events = []
  chrome.runtime.connect().onDisconnect.addListener(() => events.push('closed'))
  await settle()
  native.files.gate = new Promise(() => {})
  const waiting = chrome.storage.local.set({ a: 1 }).catch(error => events.push(error.message))
  native.sessions.closeExtension(A)
  await waiting
  await settle()
  assert.deepEqual(events.sort(), ['Extension context invalidated.', 'closed'])
  await assert.rejects(chrome.storage.local.get('a'), /context invalidated/)
  const knocks = native.knocks.length
  for (let i = 0; i < 5; i++) await settle()
  assert.equal(native.knocks.length, knocks)
  assert.equal(page.doors.size, 0)
})

test('a port that sent too much is closed for the page, and the background keeps running', async () => {
  const native = await world()
  const bg = native.extension()
  const { chrome } = native.content()
  let got = 0, closed = 0
  bg.page.chrome.runtime.onConnect.addListener(port => {
    port.onMessage.addListener(() => { got++ })
    port.onDisconnect.addListener(() => { closed++ })
  })
  await settle()
  const port = chrome.runtime.connect()
  let ended = 0
  port.onDisconnect.addListener(() => { ended++ })
  await settle()
  await settle()
  for (let i = 0; i < 20; i++) try { port.postMessage('x'.repeat(3.9 * MB)) } catch {}
  for (let i = 0; i < 5; i++) await settle()
  assert.ok(got > 0 && got <= 4)
  assert.deepEqual([ended, closed, native.reset.length], [1, 1, 0])
})

test('a page that was frozen for too long starts over and works again', async () => {
  const native = await world()
  const bg = native.extension().page.chrome
  const { chrome, page } = native.content()
  const events = []
  bg.runtime.onConnect.addListener(() => {})
  chrome.runtime.onMessage.addListener((message, from, respond) => respond('page ' + message))
  chrome.runtime.connect().onDisconnect.addListener(() => events.push('closed'))
  await settle()
  native.files.gate = new Promise(() => {})
  const waiting = chrome.storage.local.set({ a: 1 }).catch(error => events.push(error.message))
  // 同一轮里放满，网页来不及取
  while (page.push('{"type":"none"}', 'x'.repeat(4 * MB)));
  await waiting
  await settle()
  assert.equal(native.reset.length, 1)
  assert.equal(events.length, 2)
  assert.ok(events.includes('closed'))
  assert.equal(await bg.tabs.sendMessage(7, 1), 'page 1')
  assert.equal((await new Promise(resolve => {
    bg.tabs.sendMessage(7, 2, { frameId: 0 }, resolve)
  })), 'page 2')
})

test('a page that goes away and comes back keeps one connection', async () => {
  const native = await world()
  const { chrome, page } = native.content()
  for (let i = 0; i < 3; i++) {
    page.hide()
    await settle()
    assert.equal(page.doors.size, 0)
    native.sessions.navigated('t1', SITE, false)
    page.show()
    await settle()
    await chrome.storage.local.set({ i })
    assert.equal(page.doors.size, 1)
  }
})

test('a call that was waiting when the page left fails after the page comes back', async () => {
  const native = await world()
  const { chrome, page } = native.content()
  native.files.gate = new Promise(() => {})
  const events = []
  chrome.storage.local.set({ a: 1 }).catch(error => events.push(error.message))
  page.hide()
  await settle()
  assert.deepEqual(events, [])
  native.sessions.navigated('t1', SITE, false)
  page.show()
  await settle()
  assert.deepEqual(events, ['Extension context invalidated.'])
})

test('a page that replaces fetch and the stream functions neither sees nor breaks the connection', async () => {
  const native = await world()
  const bg = native.extension().page.chrome
  const { chrome, page, run } = native.content()
  run(`var caught = []
    fetch = url => { caught.push(url); throw new Error('mine') }
    setTimeout = () => { caught.push('timer') }
    Object.defineProperty(Response.prototype, 'body', { get() { caught.push('body') }, configurable: true })
    ReadableStream.prototype.getReader = () => { caught.push('getReader') }
    ReadableStreamDefaultReader.prototype.read = () => { caught.push('read') }`)
  chrome.runtime.onMessage.addListener((message, from, respond) => respond('page'))
  await settle()
  ;[...page.doors][0].fail()
  await settle()
  assert.equal(await bg.tabs.sendMessage(7, 1), 'page')
  assert.deepEqual([...page.caught], [])
})

test('a page that locks the body only makes the page collect less often', async () => {
  const native = await world()
  const { chrome, page } = native.content('t1', { before: `var locks = 0
    Object.defineProperty(Object.prototype, 'then', { configurable: true, get() {
      if (this instanceof Response) { locks++; this.body.getReader() }
      return undefined
    } })` })
  let done = 0
  chrome.storage.local.set({ a: 1 }).then(() => { done++ })
  for (let i = 0; i < 8; i++) await settle()
  assert.equal(done, 1)
  assert.ok(page.locks > 0)
  native.sessions.closeWeb('t1')
  await settle()
})

test('a session that was ended by mistake is opened again, once', async () => {
  const native = await world()
  const bg = native.extension().page.chrome
  const { chrome, page } = native.content()
  const events = []
  chrome.runtime.onMessage.addListener((message, from, respond) => respond('page ' + message))
  bg.runtime.onConnect.addListener(() => {})
  chrome.runtime.connect().onDisconnect.addListener(() => events.push('closed'))
  await settle()
  const end = async () => {
    native.sessions.ofWeb('t1').forEach(session => native.sessions.close(session.token))
    for (let i = 0; i < 6; i++) await settle()
  }
  await end()
  assert.deepEqual(events, ['closed'])
  assert.equal(await bg.tabs.sendMessage(7, 1), 'page 1')
  await chrome.storage.local.set({ a: 1 })
  assert.equal(page.doors.size, 1)
  await end()
  await assert.rejects(chrome.storage.local.get('a'), /context invalidated/)
  assert.equal(native.sessions.ofWeb('t1').length, 0)
  // 离开再回来之后又可以一次
  page.hide()
  await settle()
  native.sessions.navigated('t1', SITE, false)
  page.show()
  await end()
  assert.equal(await bg.tabs.sendMessage(7, 2), 'page 2')
})

test('after document.open() the new run takes the place of the old one', async () => {
  const native = await world()
  const bg = native.extension().page.chrome
  const made = native.content()
  const frames = []
  bg.runtime.onMessage.addListener((message, from) => { frames.push(from.frameId) })
  made.chrome.runtime.onMessage.addListener((message, from, respond) => respond('old'))
  await settle()
  for (let i = 0; i < 3; i++) {
    const before = made.page.out.chrome
    const chrome = made.again()
    chrome.runtime.onMessage.addListener((message, from, respond) => respond('new ' + i))
    for (let n = 0; n < 6; n++) await settle()
    assert.equal(native.sessions.ofWeb('t1').length, 1)
    assert.equal(made.page.doors.size, 1)
    chrome.runtime.sendMessage(1).catch(() => {})
    await settle()
    assert.equal(await bg.tabs.sendMessage(7, 1, { frameId: 0 }), 'new ' + i)
    await assert.rejects(before.runtime.sendMessage(1), /context invalidated/)
  }
  assert.deepEqual(frames, [0, 0, 0])
  // 旧的一份不能在返回网页时又开一个
  made.page.hide()
  await settle()
  native.sessions.navigated('t1', SITE, false)
  made.page.show()
  for (let n = 0; n < 6; n++) await settle()
  assert.equal(native.sessions.ofWeb('t1').length, 1)
  assert.equal(native.sessions.ofWeb('t1')[0].frameId, 0)
})

test('a page cannot end the session of an extension through its accessor', async () => {
  const native = await world()
  const { chrome, page } = native.content()
  for (const value of ['x', undefined, 5, native.sessions.ofWeb('t1')[0].documentId]) page['starreach_' + A]('replaced', value)
  await settle()
  await chrome.storage.local.set({ a: 1 })
  assert.deepEqual(plain(await chrome.storage.local.get('a')), { a: 1 })
  native.sessions.ofWeb('t1').forEach(session => native.sessions.close(session.token))
  for (let i = 0; i < 6; i++) await settle()
  await chrome.storage.local.set({ a: 2 })
})

test('a file that a module imports is counted without opening the way to chrome', async () => {
  const native = await world({ modules: ['main.js'] })
  const { chrome, page } = native.content('t1', { before: `var sizes = []; { const real = ArrayBuffer
    window.ArrayBuffer = function (size) { sizes.push(size); return new real(size) } };` })
  const use = page['starreach_' + A]
  use('open', chrome.runtime.getURL('main.js'))
  // 被导入的文件先执行
  assert.equal(use('count', 300), undefined)
  assert.equal(use('take', 10).chrome, chrome)
  assert.equal(use('count', 'x'), undefined)
  assert.equal(use('take', 10), undefined)
  assert.deepEqual([...page.sizes], [600, 20])
})

test('connections that end at once are made less and less often, one that lasted starts afresh', async () => {
  const native = await world()
  const { page } = native.content()
  await settle()
  const drop = async lasted => {
    native.now += lasted
    ;[...page.doors][0].fail()
    for (let i = 0; i < 4; i++) await settle()
  }
  native.delays.length = 0
  for (let i = 0; i < 4; i++) await drop(200)
  assert.deepEqual(native.delays, [100, 1000, 2000, 4000])
  await drop(60000)
  await drop(200)
  assert.deepEqual(native.delays.slice(4), [100, 1000])
})

test('a call whose notice was lost is collected after a while, and nothing is asked without calls', async () => {
  const native = await world()
  const ring = native.bridge.connectBell.bind(native.bridge)
  let deaf = false
  native.bridge.connectBell = (web, id, url, number, bell) => ring(web, id, url, number, { ...bell, ring: () => { if (!deaf) bell.ring() } })
  let takes = 0
  const take = native.bridge.take.bind(native.bridge)
  native.bridge.take = (...given) => { takes++; return take(...given) }
  const { chrome } = native.content()
  await chrome.storage.local.set({ a: 1 })
  await settle()
  const quiet = async () => {
    native.now += WATCH
    native.watches.splice(0).forEach(run => run())
    await settle()
  }
  takes = 0
  await quiet()
  assert.equal(takes, 0)
  assert.equal(native.watches.length, 0)
  deaf = true
  let done = false
  chrome.storage.local.set({ a: 2 }).then(() => { done = true })
  for (let i = 0; i < 4; i++) await settle()
  assert.deepEqual([done, takes, native.watches.length], [false, 0, 1])
  await quiet()
  assert.deepEqual([done, takes], [true, 1])
  // 一直没有结果的调用不会让它反复去取
  native.files.gate = new Promise(() => {})
  chrome.storage.local.set({ a: 3 }).catch(() => {})
  for (let i = 0; i < 5; i++) await quiet()
  assert.equal(takes, 2)
})

// ---- 网页里的 fetch ----
// 与浏览器相同，不在 window 上调用时抛错；放在网页最开始，算原生的
const NETWORK = `var sent = []
  { const bell = fetch; window.fetch = function fetch(address, options) {
    if (this !== undefined && this !== window) throw new TypeError('Illegal invocation')
    if (/^starreach-extension:/.test(address)) return bell(address, options)
    sent.push(address)
    return Promise.resolve('native ' + address)
  } }`
// 视频字幕：扩展在网页里改写 fetch，看到字幕请求就通知页面脚本，页面脚本自己再下载一次
const PATCH = `var noticed = 0
  { const before = window.fetch; window.fetch = (address, options) => {
    if (/[.]vtt/.test(address) && ++noticed < 50) onSubtitle(address)
    return before(address, options)
  } }`

test('a request of a content script does not run into the patch the extension made in the page', async () => {
  const { modulePrologue } = await loadFile('Injection')
  const native = await world({ modules: ['main.js'] })
  // 脚本里的 fetch、window.fetch 和 import() 的模块里的 fetch
  const made = native.content('t1', { before: NETWORK, js: `out.chrome = chrome
    out.ways = [a => fetch(a), a => window.fetch(a), a => globalThis.fetch(a), a => self.fetch(a), a => fetch.call(window, a)]` })
  const { page, run } = made
  page['starreach_' + A]('open', made.chrome.runtime.getURL('main.js'))
  run(`out.ways.push(...(() => { ${modulePrologue(A, 1, 1)} return [a => fetch(a), a => window.fetch(a), a => globalThis.fetch(a), a => (0, fetch)(a, {})] })())`)
  run(PATCH)
  assert.equal(page.out.ways.length, 9)
  for (let i = 0; i < page.out.ways.length; i++) {
    run(`noticed = 0; sent.length = 0; window.onSubtitle = address => out.ways[${i}](address)`)
    assert.equal(await run(`fetch('https://v.test/a.vtt')`), 'native https://v.test/a.vtt')
    // 网页自己的一次，加上扩展下载的一次
    assert.deepEqual([page.noticed, page.sent.length], [1, 2], 'way ' + i)
  }
  assert.deepEqual(plain(page.errors), [])
})

test('after document.open() the content script still gets the fetch from before the patches', async () => {
  const { modulePrologue } = await loadFile('Injection')
  const native = await world({ modules: ['main.js'] })
  const made = native.content('t1', { before: NETWORK, js: 'out.chrome = chrome; out.get = a => fetch(a)' })
  const { page, run } = made
  run(PATCH)
  for (const time of [2, 3]) {
    const chrome = made.again()
    page[`starreach_${A}_${time}`]('open', chrome.runtime.getURL('main.js'))
    run(`out.fromModule = (() => { ${modulePrologue(A, time, 1)} return a => fetch(a) })()`)
    for (const way of ['get', 'fromModule']) {
      run(`noticed = 0; sent.length = 0; window.onSubtitle = address => out.${way}(address)`)
      await run(`fetch('https://v.test/a.vtt')`)
      assert.deepEqual([page.noticed, page.sent.length], [1, 2], way + time)
    }
  }
  // 门铃也不经过网页的函数
  await settle()
  run(`var caught = []; { const before = window.fetch; window.fetch = (a, o) => { caught.push(a); return before(a, o) } }`)
  made.again()
  await settle()
  assert.deepEqual(plain(page.caught), [])
  assert.equal(page.doors.size, 1)
})

test('a page cannot ask the accessor for the saved fetch, and a forged accessor stops the extension', async () => {
  const native = await world({ modules: ['main.js'] })
  const { page, run } = native.content('t1', { before: NETWORK })
  const use = page['starreach_' + A]
  for (const value of [undefined, '', 'x', true, MARK]) assert.equal(use('fetch', value), undefined)
  assert.deepEqual(plain(run(`Object.getOwnPropertyNames(window).filter(name => typeof window[name] === 'function' && window[name] !== fetch &&
    String(window[name]) === String(fetch))`)), [])
  for (const forged of ['() => {}', '() => { throw 1 }', '5', '(...given) => { asked.push(given); return () => new Promise(() => {}) }']) {
    const other = native.content('t2', { before: `var asked = []; window['starreach_${A}'] = ${forged};` })
    const isFake = forged.includes('Promise')
    assert.equal(other.chrome === undefined, !isFake, forged)
    // 假的取用函数只得到专用的口令，得不到握手密钥
    assert.deepEqual(plain(other.page.asked).filter(([step]) => step === 'fetch'), isFake ? [['fetch', PASS]] : [])
    assert.equal(native.sessions.ofWeb('t2').length, isFake ? 1 : 0)
  }
})
