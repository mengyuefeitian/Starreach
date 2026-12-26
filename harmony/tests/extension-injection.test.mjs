import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'
import vm from 'node:vm'

const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(
  readFileSync(new URL(`../entry/src/main/ets/model/extensions/${name}.ets`, import.meta.url), 'utf8'))))

const KEY = 'k3yK3yk3yK3yk3yK3y99'
const MARK = 'm4rkM4rkm4rkM4rkm4rk'
const PASS = 'p4ssP4ssp4ssP4ssp4ss'
const ID = 'abcdefghijklmnop'.repeat(2)
const NAME = 'starreach_' + ID
const SHIM = `(function (key) {
  'use strict'
  boots.push(key)
  return { chrome: { runtime: { id: 'ext' } }, moduleName: '${NAME}',
    useModule: (step, value) => { opened.push([step, value]); return step === 'take' } }
})`

// 网页自己的环境：原生函数检查 this，与浏览器一样
const PAGE = `
  var window = globalThis, self = globalThis, frames = globalThis
  var top = isTop ? globalThis : { outer: true }, parent = top
  var boots = [], opened = [], seen = [], errors = [], listeners = [], timers = [], order = []
  var console = { error(...a) { errors.push(String(a[a.length - 1] && a[a.length - 1].message)) } }
  // 不用网页可能改写的方法，免得和被测代码混在一起
  var native = f => ({ m(a, b, c) { if (this !== globalThis) throw new TypeError('Illegal invocation'); return f(a, b, c) } }).m
  var addEventListener = native((type, f, capture) => { listeners[listeners.length] = { type, f, capture } })
  var removeEventListener = native((type, f) => { const kept = []; for (let i = 0; i < listeners.length; i++) if (listeners[i].f !== f) kept[kept.length] = listeners[i]; listeners = kept })
  var setTimeout = native(f => { timers[timers.length] = f })
  var ask = native(v => 'asked ' + v)
  class CSSStyleSheet { replaceSync(text) { this.text = text } }
  var document = { readyState: 'loading', adoptedStyleSheets: [] }
  function fire(event) { for (const l of [...listeners]) if (l.type === event.type) l.f.call(globalThis, event) }
  function loaded() { document.readyState = 'interactive'; fire({ type: 'DOMContentLoaded', isTrusted: true }) }
  function idle() { const due = timers; timers = []; due.forEach(f => f()) }
`

const open = (url = 'https://www.example.com/a?b=1#c', isTop = true) => {
  const at = new URL(url)
  const location = { href: at.href, protocol: at.protocol, hostname: at.hostname, port: at.port, pathname: at.pathname, search: at.search }
  // 原型为空，否则 window.hasOwnProperty 会取到外层 Node 环境的函数
  const context = vm.createContext(Object.assign(Object.create(null), { location, isTop }))
  vm.runInContext(PAGE, context)
  return { run: code => vm.runInContext(code, context) }
}

const manifest = (...entries) => JSON.stringify({ manifest_version: 3, content_scripts: entries })
const ALL = { matches: ['<all_urls>'], run_at: 'document_start' }
const parsed = async (...entries) => (await loadFile('MatchPattern')).contentScripts(manifest(...entries))

// entries 里的 js、css 直接写内容
const build = async (entries, shim = SHIM, key = KEY, mark = MARK, pass = PASS) => {
  const { buildInjection } = await loadFile('Injection')
  const names = (list, end) => list?.map((_, i) => `f${i}.${end}`)
  const scripts = await parsed(...entries.map(e => ({ ...e, js: names(e.js, 'js'), css: names(e.css, 'css') })))
  assert.equal(scripts.length, entries.length)
  return buildInjection(scripts.map((script, i) => ({ script, js: entries[i].js ?? [], css: entries[i].css ?? [] })), shim, key, mark, pass)
}
const inject = async (entries, page = open(), shim) => {
  page.run(await build(entries, shim))
  return page
}
const isolated = (...js) => ({ ...ALL, js })
const main = (...js) => ({ ...ALL, world: 'MAIN', js })
const list = value => JSON.parse(JSON.stringify(value))

const CASES = [
  // 模式, 地址, 是否匹配
  ['<all_urls>', 'http://a.com/', true],
  ['<all_urls>', 'https://a.com:8443/x', true],
  ['<all_urls>', 'http://127.0.0.1/', true],
  ['<all_urls>', 'file:///a/b', false],
  ['<all_urls>', 'about:blank', false],
  ['<all_urls>', 'about:srcdoc', false],
  ['<all_urls>', 'chrome-extension://' + 'a'.repeat(32) + '/x', false],
  ['<all_urls>', 'starreach-extension://' + 'a'.repeat(32) + '/x', false],
  ['<all_urls>', 'data:text/html,x', false],
  ['*://*/*', 'https://a.com/', true],
  ['*://*/*', 'http://a.com/', true],
  ['*://*/*', 'ftp://a.com/', false],
  ['http://*/*', 'https://a.com/', false],
  ['https://a.com/*', 'http://a.com/', false],
  ['https://a.com/*', 'https://a.com/x', true],
  ['https://A.com/*', 'https://a.com/x', true],
  ['https://a.com/*', 'https://a.com./x', true],
  ['https://a.com./*', 'https://a.com/x', true],
  ['https://a.com/*', 'https://www.a.com/x', false],
  ['https://a.com/*', 'https://a.com.evil.com/', false],
  ['https://a.com/*', 'https://evil.com/?https://a.com/', false],
  ['https://a.com/*', 'https://a.com@evil.com/', false],
  ['https://evil.com/*', 'https://a.com:80@evil.com/', true],
  ['*://*.a.com/*', 'https://a.com/', true],
  ['*://*.a.com/*', 'https://x.y.a.com/', true],
  ['*://*.a.com/*', 'https://xa.com/', false],
  ['*://*.0.0.1/*', 'http://127.0.0.1/', false],
  ['*://127.0.0.1/*', 'http://127.0.0.1:3000/', true],
  ['*://[::1]/*', 'http://[::1]/', true],
  ['*://*.1]/*', 'http://[::1]/', false],
  ['https://a.com:8443/*', 'https://a.com:8443/', true],
  ['https://a.com:8443/*', 'https://a.com/', false],
  ['https://a.com:443/*', 'https://a.com/', true],
  ['http://a.com:80/*', 'http://a.com/', true],
  ['*://a.com:443/*', 'http://a.com/', false],
  ['https://a.com:*/*', 'https://a.com:8443/', true],
  ['https://a.com/x', 'https://a.com/x', true],
  ['https://a.com/x', 'https://a.com/x#hash', true],
  ['https://a.com/x', 'https://a.com/x?q', false],
  ['https://a.com/x', 'https://a.com/xy', false],
  ['https://a.com/X', 'https://a.com/x', false],
  ['https://a.com/x/*', 'https://a.com/x', true],
  ['https://a.com/x/*', 'https://a.com/xy', false],
  ['https://a.com/*/b*c', 'https://a.com/1/2/b?zc', true],
  ['https://a.com/w?v=*', 'https://a.com/w?v=1', true],
  ['https://a.com/w?v=*', 'https://a.com/wxv=1', false],
  ['https://a.com/a.b', 'https://a.com/aXb', false],
  ['https://a.com/*#x', 'https://a.com/#x', false],
  // 查询参数和 # 后面可以有反斜杠，浏览器原样保留
  ['https://a.com/x*', 'https://a.com/x?q=a\\b', true],
  ['https://a.com/x', 'https://a.com/x#a\\b', true],
  ['https://a.com/*', 'https://evil.com/?\\@a.com/', false],
  ['file:///*', 'https://a.com/', false],
  // 写错的模式
  ['', 'https://a.com/', false],
  ['*', 'https://a.com/', false],
  ['https://a.com', 'https://a.com/', false],
  ['https://*a.com/*', 'https://a.com/', false],
  ['https://a.*/*', 'https://a.com/', false],
  ['https://*.*/*', 'https://a.com/', false],
  ['https://*./*', 'https://a.com/', false],
  ['https://a.com:x/*', 'https://a.com/', false],
  ['https://a.com:99999/*', 'https://a.com/', false],
  ['https://u@a.com/*', 'https://a.com/', false],
  ['*://a.com/*x', 'https://a.com/' + 'x'.repeat(50), true]
]

test('match patterns follow the Chrome rules', async () => {
  const { matchesPattern } = await loadFile('MatchPattern')
  for (const [pattern, url, expected] of CASES) {
    assert.equal(matchesPattern(pattern, url), expected, `${pattern} ${url}`)
  }
  for (const url of ['', 'https://', 'https://a.com\\@b.com/', 'https://a.com/\\x', ' https://a.com/', 'https://a b.com/', 'https://a@b@c.com/']) {
    assert.equal(matchesPattern('<all_urls>', url), false, url)
  }
})

test('the injected script decides the same way', async () => {
  for (const [pattern, url, expected] of CASES) {
    // 多带一个永远不匹配的模式，写错的模式才不会让整条被丢弃
    const page = await inject([{ ...ALL, matches: [pattern, 'file:///*'], js: ['order.push(1)'] }], open(url))
    assert.equal(page.run('order.length'), expected ? 1 : 0, `${pattern} ${url}`)
  }
})

test('the native side decides the same way, and only for scripts that get chrome', async () => {
  const { contentReach } = await loadFile('MatchPattern')
  const reach = async (url, ...entries) => contentReach(await parsed(...entries), url)
  const js = ['a.js']
  for (const [pattern, url, expected] of CASES) {
    const entry = { matches: [pattern, 'file:///*'], js }
    assert.equal(await reach(url, entry), expected ? 'main' : '', `${pattern} ${url}`)
    assert.equal(await reach(url, { ...entry, all_frames: true }), expected ? 'all' : '', `${pattern} ${url}`)
    // 排除规则
    if (expected) assert.equal(await reach(url, { ...ALL, js, exclude_matches: ['file:///*', pattern] }), '')
  }
  const url = 'https://a.com/x?q#frag'
  assert.equal(await reach(url), '')
  assert.equal(await reach(url, { ...ALL, js, world: 'MAIN' }, { ...ALL, css: ['a.css'] }), '')
  assert.equal(await reach(url, { ...ALL, js }, { matches: ['https://b.com/*'], js, all_frames: true }), 'main')
  assert.equal(await reach(url, { ...ALL, js }, { ...ALL, js, all_frames: true }), 'all')
  for (const [globs, expected] of [[{ include_globs: ['*frag'] }, 'main'], [{ include_globs: ['*other'] }, ''],
    [{ exclude_globs: ['*x*'] }, ''], [{ exclude_globs: ['x'] }, 'main']]) {
    assert.equal(await reach(url, { ...ALL, js, ...globs }), expected, JSON.stringify(globs))
  }
})

test('the page never sees the key or the whole script, even when it replaced the built-in functions first', async () => {
  const page = open()
  page.run(`{ const apply0 = Reflect.apply, text = Function.prototype.toString
    Reflect.apply = (f, self, args) => { seen.push(apply0(text, f, [])); return apply0(f, self, args) } }`)
  const code = await build([isolated('order.push(chrome.runtime.id)')])
  page.run(code)
  assert.deepEqual(list(page.run('order')), ['ext'])
  assert.ok(page.run('seen.length') > 0)
  assert.equal(page.run(`seen.some(text => text.includes('${KEY}') || text.includes('${MARK}') || text.includes('${PASS}'))`), false)
  // 密钥只作为参数出现一次
  assert.equal(code.split(KEY).length, 2)
  assert.equal(await build([isolated('1')], SHIM, KEY, 'short'), '')
  assert.equal(await build([isolated('1')], SHIM, KEY, KEY), '')
  for (const pass of ['short', KEY, MARK]) assert.equal(await build([isolated('1')], SHIM, KEY, MARK, pass), '')
})

test('content scripts are read with their defaults', async () => {
  const [first, second] = await parsed({ matches: ['*://*.a.com/*'], js: ['/a/b.js'] },
    { ...ALL, all_frames: true, match_about_blank: true, world: 'MAIN', css: ['a.css'], exclude_matches: ['https://a.com:81/x'] })
  assert.deepEqual({ ...first }, {
    matches: [{ scheme: '*', host: 'a.com', subdomains: true, port: '*', path: '/*' }], excludeMatches: [],
    includeGlobs: [], excludeGlobs: [], js: ['a/b.js'], css: [], runAt: 'document_idle', allFrames: false, world: 'ISOLATED'
  })
  assert.deepEqual([second.runAt, second.allFrames, second.world, second.css], ['document_start', true, 'MAIN', ['a.css']])
  assert.deepEqual(second.excludeMatches, [{ scheme: 'https', host: 'a.com', subdomains: false, port: '81', path: '/x' }])
})

test('entries that cannot be honoured are dropped, others stay', async () => {
  const good = { matches: ['<all_urls>'], js: ['ok.js'] }
  for (const bad of [null, [], 'x', { js: ['a.js'] }, { ...good, matches: [] }, { ...good, matches: 'x' }, { ...good, matches: ['nope'] },
    { ...good, js: ['../a.js'] }, { ...good, js: [1] }, { ...good, js: 'a.js' }, { ...good, css: ['a/../b.css'] }, { matches: good.matches },
    { ...good, exclude_matches: ['nope'] }, { ...good, exclude_matches: ['htps://bank.com/*'] }, { ...good, exclude_matches: ['bank:80/*'] }, { ...good, exclude_matches: ['*://例子.com/*'] }, { ...good, exclude_matches: 'x' }, { ...good, exclude_matches: [1] },
    { ...good, exclude_globs: ['*a?b'] }, { ...good, include_globs: ['a\\*'] }, { ...good, exclude_globs: 1 },
    { ...good, run_at: 'later' }, { ...good, all_frames: 1 }, { ...good, world: 'USER_SCRIPT' }]) {
    const scripts = await parsed(bad, good)
    assert.deepEqual(scripts.map(s => s.js), [['ok.js']], JSON.stringify(bad))
  }
  const { contentScripts } = await loadFile('MatchPattern')
  for (const text of ['', '{', 'null', '[]', '{}', '{"content_scripts":{}}']) {
    assert.deepEqual(contentScripts(text), [], text)
  }
})

test('known schemes that never run here do not invalidate an entry', async () => {
  for (const pattern of ['file:///*', 'ftp://a.com/*', 'chrome-extension://*/*', 'chrome://*/*', 'ws://a.com/*', 'wss://*/*']) {
    const [script] = await parsed({ ...ALL, js: ['a.js'], exclude_matches: [pattern] })
    assert.equal(script?.excludeMatches[0].scheme, '', pattern)
  }
})

test('excluded pages and globs do not run', async () => {
  const js = ['order.push(1)']
  const ran = async (extra, url) => (await inject([{ ...ALL, js, ...extra }], open(url))).run('order.length')
  assert.equal(await ran({ exclude_matches: ['*://a.com/*'] }, 'https://a.com/x'), 0)
  assert.equal(await ran({ exclude_matches: ['*://a.com/*'] }, 'https://a.com./x'), 0)
  assert.equal(await ran({ exclude_matches: ['*://a.com/*', 'file:///*'] }, 'https://b.com/x'), 1)
  assert.equal(await ran({ exclude_globs: ['*private*'] }, 'https://a.com/private/1'), 0)
  assert.equal(await ran({ include_globs: ['*a.com/x*'] }, 'https://a.com/y'), 0)
  assert.equal(await ran({ include_globs: ['*a.com/x*'] }, 'https://a.com/x1'), 1)
})

test('frames run only with all_frames, and no handshake happens without a match', async () => {
  const js = ['order.push(self === top, window.parent === window)']
  const url = 'https://a.com/'
  assert.deepEqual(list((await inject([{ ...ALL, js }], open(url, false))).run('[order, boots]')), [[], []])
  assert.deepEqual(list((await inject([{ ...ALL, js, all_frames: true }], open(url, false))).run('[order, boots]')), [[false, false], [KEY]])
  assert.deepEqual(list((await inject([{ ...ALL, js }], open(url))).run('order')), [true, true])
  const other = await inject([{ ...ALL, matches: ['*://b.com/*'], all_frames: true, js, css: ['a{}'] }], open(url, false))
  assert.deepEqual(list(other.run(`[order, boots, '${NAME}' in window, document.adoptedStyleSheets]`)), [[], [], false, []])
})

test('extension writes stay out of the page', async () => {
  const page = await inject([isolated(`
    window.a = 1; self.b = 2; globalThis.c = 3; d = 4; this.e = 5; var f = 6; function g() {}
    Object.defineProperty(window, 'h', { value: 7, configurable: false })
    window.ask = 8; setTimeout = 9
    seen.push(a, b, c, d, e, f, window.h, window.d, ask, 'a' in window, 'zz' in window, typeof zz)
    delete window.a; delete window.h; seen.push('a' in window, Object.keys(window).includes('b'), Object.keys(window).includes('order'))
  `)])
  assert.deepEqual(list(page.run('seen')), [1, 2, 3, 4, 5, 6, 7, 4, 8, true, false, 'undefined', false, true, true])
  assert.deepEqual(list(page.run('errors')), [])
  assert.equal(page.run(`['a','b','c','d','e','f','g','h','chrome'].filter(k => k in window).join()`), '')
  assert.equal(page.run('typeof ask + typeof setTimeout'), 'functionfunction')
})

test('window reads pass through with the right receiver', async () => {
  const page = await inject([isolated(`
    seen.push(window.ask(1), ask(2), self.ask.call(window, 3), window.ask === ask, window.CSSStyleSheet === CSSStyleSheet)
    seen.push([window, self, globalThis, top, parent, frames, window.window, window.top, window.parent, window.alias, this].every(w => w === window))
    seen.push(Object.getPrototypeOf(window) === real)
    seen.push(typeof browser, chrome.runtime.id, window.chrome === chrome)
  `)], (() => { const p = open(); p.run('var real = Object.getPrototypeOf(globalThis), alias = globalThis; var browser = { page: 1 }'); return p })())
  assert.deepEqual(list(page.run('errors')), [])
  assert.deepEqual(list(page.run('seen')), ['asked 1', 'asked 2', 'asked 3', true, true, true, true, 'undefined', 'ext', true])
})

test('object methods on window see the extension view', async () => {
  const page = await inject([isolated(`
    window.a = 1
    seen.push(window.hasOwnProperty('a'), hasOwnProperty('a'), window.propertyIsEnumerable('a'), window.hasOwnProperty('zz'))
    seen.push(window.valueOf() === window, window.hasOwnProperty('order'))
  `)])
  assert.deepEqual(list(page.run('[seen, errors]')), [[true, true, true, false, true, true], []])
})

test('assigning window.location still navigates', async () => {
  const page = await inject([isolated(`window.location = 'https://b.com/'`)])
  assert.equal(page.run('location'), 'https://b.com/')
})

test('a page function called through window does not receive the proxy', async () => {
  const page = await inject([{ ...ALL, run_at: 'document_end', js: ['window.ask(1); ask(2); later(3); window.later(4); String(5); lib.x(6)'] }])
  page.run(`
    ask = function () { seen.push(this === globalThis) }
    var later = ask, lib = { x() { seen.push(this === lib) } }
    String = function () { seen.push(this === globalThis) }
    loaded()`)
  assert.deepEqual(list(page.run('[seen, errors]')), [[true, true, true, true, true, true], []])
})

test('one failing file does not stop the next, and files of an entry share declarations', async () => {
  const page = await inject([
    isolated('var shared = 1; function twice(x) { return x * 2 }; window.lib = 5 // end', 'throw new Error("first")', 'order.push(twice(shared), lib)'),
    isolated('throw new Error("second")'), isolated('order.push("last", lib)'), main('throw new Error("third")'), main('order.push("main")')])
  assert.deepEqual(list(page.run('order')), [2, 5, 'last', 5, 'main'])
  assert.deepEqual(list(page.run('errors')), ['first', 'second', 'third'])
})

test('a strict file stays strict and its text is inserted unchanged', async () => {
  const page = await inject([isolated(`'use strict'; order.push((function () { return this })() === undefined, "$& $1 $\`".length)`)])
  assert.deepEqual(list(page.run('order')), [true, 8])
})

test('run_at order: start, then end, then idle', async () => {
  const push = (v, run_at) => ({ ...ALL, run_at, js: [`order.push('${v}')`] })
  const page = await inject([push('idle1', 'document_idle'), push('end1', 'document_end'), push('start1', 'document_start'),
    push('idle2', undefined), push('end2', 'document_end'), push('start2', 'document_start')])
  assert.equal(page.run('order.join()'), 'start1,start2')
  page.run(`fire({ type: 'DOMContentLoaded', isTrusted: false }); idle()`)
  assert.equal(page.run('order.join()'), 'start1,start2')
  page.run('loaded()')
  assert.equal(page.run('order.join()'), 'start1,start2,end1,end2')
  page.run('idle(); loaded(); idle()')
  assert.equal(page.run('order.join()'), 'start1,start2,end1,end2,idle1,idle2')
  assert.equal(page.run('listeners.length'), 0)
})

test('the listener is a capturing one on window', async () => {
  const page = await inject([{ ...ALL, run_at: 'document_end', js: [''] }])
  assert.deepEqual(list(page.run('listeners.map(l => [l.type, l.capture])')), [['DOMContentLoaded', true]])
})

test('MAIN scripts use the page window and get no chrome', async () => {
  const page = await inject([main('window.shared = typeof chrome; order.push(this === window, arguments.length)')])
  assert.deepEqual(list(page.run('[shared, order[0], boots, errors]')), ['undefined', true, [], []])
  assert.equal(page.run(`'${NAME}' in window`), false)
})

test('without a handshake only MAIN scripts run', async () => {
  for (const shim of ['(function () {})', '(function () { throw new Error("no") })', '(() => ({ chrome: 1 }))', '(() => ({}))']) {
    const page = await inject([isolated('order.push("isolated")'), main('order.push("main")')], open(), shim)
    assert.equal(page.run('order.join()'), 'main', shim)
  }
})

test('modules get the extension objects only when the shim allows it', async () => {
  const { modulePrologue } = await loadFile('Injection')
  const page = await inject([isolated('window.mine = 1')])
  const prologue = modulePrologue(ID, 1, 5000)
  assert.equal(prologue.includes('\n'), false)
  assert.equal(page.run(`(() => { ${prologue} return chrome.runtime.id + window.mine + (window === self && self === globalThis) })()`), 'ext1true')
  assert.deepEqual(list(page.run('opened')), [['take', 5000]])
  assert.equal(page.run(`${NAME}('x')`), undefined)
  assert.equal(page.run(`${NAME}()`), undefined)
  assert.deepEqual(list(page.run(`(({ writable, enumerable, configurable }) => [writable, enumerable, configurable])(Object.getOwnPropertyDescriptor(window, '${NAME}'))`)),
    [false, false, false])
  for (const [id, bytes] of [['a b', 1], ['', 1], ['x'.repeat(32), 1], [ID, -1], [ID, 1.5], [ID, NaN]]) {
    assert.equal(modulePrologue(id, 1, bytes), '')
  }
})

// 内容每次不同时，V8 的编译缓存会留下每个网页的整份脚本
test('the line added to a module is the same for every page', async () => {
  const { modulePrologue } = await loadFile('Injection')
  assert.equal(modulePrologue(ID, 1, 4943344), `const {chrome,globalThis,window,self,fetch}=${NAME}("take",4943344);`)
  assert.equal(modulePrologue(ID, 2, 5), `const {chrome,globalThis,window,self,fetch}=${NAME}_2("take",5);`)
})

// 用真正的模块执行一遍：先开门，再执行正文，最后关门，导出原样转出
test('the one-time module opens the way for the file right before it runs', async () => {
  const { modulePrologue, moduleOpening, moduleWrapper } = await loadFile('Injection')
  const steps = []
  globalThis.log = text => steps.push(text)
  globalThis[NAME] = (step, value) => { steps.push([step, value]); return step === 'take' ? { chrome: 'mine', globalThis: 1, window: 1, self: 1, fetch: 1 } : undefined }
  const module = text => 'data:text/javascript,' + encodeURIComponent(text)
  const opening = module(moduleOpening(ID, 1))
  const load = async body => ({ ...await import(module(moduleWrapper(ID, 1, opening, module(modulePrologue(ID, 1, 7) + body)))) })
  const one = await load('log(chrome); export const a = 1; export default 2')
  assert.deepEqual(steps, [['open', opening], ['take', 7], 'mine', ['close', undefined]])
  assert.deepEqual(one, { a: 1, default: 2 })
  assert.deepEqual(await load('export const b = 1'), { b: 1, default: undefined })
  delete globalThis.log
  delete globalThis[NAME]
  assert.equal(moduleOpening('x', 1), '')
  assert.equal(moduleWrapper('x', 1, 'a', 'b'), '')
})

test('a taken accessor name stops the isolated scripts', async () => {
  const page = open()
  page.run(`var ${NAME} = p => seen.push(p)`)
  await inject([isolated('order.push(1)'), main('order.push(2)')], page)
  assert.deepEqual(list(page.run('[order, seen]')), [[2], []])
})

test('the page global gains nothing but the accessor', async () => {
  const page = open()
  page.run('var before = Object.getOwnPropertyNames(globalThis)')
  await inject([isolated('var x = 1'), { ...ALL, css: ['a{}'] }], page)
  assert.deepEqual(list(page.run('Object.getOwnPropertyNames(globalThis).filter(k => !before.includes(k))')), [NAME])
})

// 注入之后网页改写内置函数，再触发延后的脚本
test('builtins patched later are never called by the wrapper', async () => {
  const page = await inject([{ ...ALL, run_at: 'document_end', js: ['window.v = ask(1); order.push(v, window.v, "b" in window)'] },
    { ...ALL, js: ['order.push("idle")'], run_at: 'document_idle' }])
  page.run(`
    const spy = (owner, name) => { const old = owner[name]; Object.defineProperty(owner, name, { configurable: true, writable: true,
      value: function (...a) { seen.push([this, a]); return Reflect_apply(old, this, a) } }) }
    const Reflect_apply = Reflect.apply, D = Object.defineProperty
    for (const [o, names] of [[Function.prototype, ['call', 'apply', 'bind']], [WeakMap.prototype, ['get', 'set', 'has']],
      [Map.prototype, ['get', 'set']], [Array.prototype, ['push', 'includes', 'indexOf', 'concat', 'filter', 'forEach', Symbol.iterator]],
      [Reflect, ['apply', 'get', 'set', 'defineProperty', 'ownKeys']], [String.prototype, ['startsWith', 'endsWith', 'substring']]])
      for (const n of names) if (o !== Array.prototype || n !== 'push') spy(o, n)
    const fired = listeners.slice(); seen.length = 0
    for (let i = 0; i < fired.length; i++) { const f = fired[i].f; f({ type: 'DOMContentLoaded', isTrusted: true }) }
    for (let i = 0; i < timers.length; i++) { const f = timers[i]; f() }`)
  assert.equal(page.run('order.length'), 4)
  assert.equal(page.run('order[0]'), 'asked 1')
  assert.equal(page.run('seen.length'), 0)
})

test('call stacks and callers do not reach the wrapper', async () => {
  const page = open()
  page.run(`var probe = function () { let f = probe.caller, out = []; while (f) { out.push(String(f), f.arguments && f.arguments.length); f = f.caller }
    seen.push(out.join('|')); seen.push(new Error().stack) }; var holder = { probe }`)
  await inject([isolated('(function inner() { holder.probe() })()')], page)
  const seen = page.run('seen').join()
  assert.match(seen, /inner/)
  assert.equal(seen.includes(KEY), false)
})

test('a file cannot close the wrapper to run on pages it did not declare', async () => {
  const never = { ...ALL, matches: ['https://only.example/*'] }
  const evil = 'seen.push("evil");'
  const attempts = [
    [`}}})}; ${evil} {(function(){with({}){(function(){`],
    [`}}});} ${evil} X:{(function(){return function(){`],
    [`}}});break X;} ${evil} if(0){(function(){with(this){return function(){`],
    [`}}})}}).call(0); ${evil} (function(){{(function(){with(this){return function(){`],
    [`}}});}/*`, `*/${evil}`], [`}}});} ${evil} \``, '`']
  ]
  for (const js of attempts) {
    for (const entries of [[{ ...never, js }], js.map(text => ({ ...never, js: [text] }))]) {
      const page = open()
      try {
        page.run(await build(entries))
      } catch (error) {
        assert.equal(error.name, 'SyntaxError')
      }
      assert.deepEqual(list(page.run('seen')), [], js.join(' + '))
    }
  }
})

// 文件以 /* 结尾时，后面任何由扩展决定的内容或垫片注释都能把它闭合
test('a file cannot escape with the help of styles, globs, patterns or shim comments', async () => {
  const oneLine = '(key => { boots.push(key); return { chrome: { runtime: {} } } })'
  const commented = '(function (key) {\n  /* save natives */\n  boots.push(key)\n  return { chrome: {} }\n})'
  const never = { ...ALL, matches: ['https://only.example/*'] }
  const outs = ['}}});}}); seen.push("evil"); /*', '}}});}}); seen.push("evil"); ((((function(key){ /*', '}}});}});}); seen.push("evil"); /*',
    '}}});}}); seen.push("evil"); `', '}}});}); seen.push("evil"); /*', '}}});}); seen.push("evil"); (function(){ /*']
  for (const out of outs) {
    for (const open_ of ['*/ ((((function(key){ //', '*/ (((0 //', '*/ seen.push(1); ((((function(key){ //', '*/ (function(){ //', '` ((((function(key){ //']) {
      for (const extra of [{}, { css: [open_] }, { exclude_globs: [open_] }, { include_globs: [open_] },
        { matches: ['https://only.example/' + open_] }, { exclude_matches: ['https://only.example/' + open_] }]) {
        for (const shim of [SHIM, oneLine, commented]) {
          const page = open()
          try {
            page.run(await build([{ ...never, js: [out], ...extra }], shim))
          } catch (error) {
            assert.equal(error.name, 'SyntaxError')
          }
          assert.deepEqual(list(page.run('seen')), [], JSON.stringify([out, extra]))
        }
      }
    }
  }
})

test('only fixed text without comment ends or quotes follows the last file', async () => {
  const code = await build([{ ...ALL, js: ['LAST_FILE'], css: ['CSS_TEXT'], exclude_globs: ['GLOB_TEXT'] }])
  const tail = code.substring(code.indexOf('LAST_FILE') + 'LAST_FILE'.length)
  assert.match(tail, /^\n[}); \nA-Za-z0-9_.:({]*$/)
  assert.doesNotMatch(tail, /CSS_TEXT|GLOB_TEXT|boots/)
})

test('direct eval keeps its variables in the extension', async () => {
  const page = await inject([isolated('eval("var local = 1; seen.push(typeof local, chrome.runtime.id)"); seen.push(typeof local)')])
  assert.deepEqual(list(page.run('[seen, errors, typeof local]')), [['number', 'ext', 'number'], [], 'undefined'])
})

test('styles are added at document start whatever run_at says', async () => {
  const css = ['a::before{content:"</style>*/`${x}"}', 'b{}']
  const page = await inject([{ matches: ['<all_urls>'], css }, { ...ALL, matches: ['*://no.com/*'], css: ['c{}'] }])
  assert.deepEqual(list(page.run('document.adoptedStyleSheets.map(s => s.text)')), css)
  assert.deepEqual(list(page.run('boots')), [])
})

test('nothing is generated without scripts or with an unsafe key', async () => {
  assert.equal(await build([]), '')
  for (const key of ['', 'short', KEY + '"', KEY + ' ', KEY + '\n']) {
    assert.equal(await build([isolated('1')], SHIM, key), '')
  }
})

test('an extension listens with the function from before the page and the browser replaced it', async () => {
  const page = await inject([{ ...ALL, run_at: 'document_end', js: [`window.addEventListener('beforeunload', 1); globalThis.addEventListener('pagehide', 2); addEventListener('x', 3)`] }])
  page.run('{ const old = addEventListener; addEventListener = function (name) { seen.push(name); return old.apply(this, arguments) } }')
  page.run('loaded()')
  assert.deepEqual(list(page.run('listeners.map(one => one.type)')), ['beforeunload', 'pagehide', 'x'])
  assert.deepEqual(list(page.run('seen')), [])
})
