import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = name => readFileSync(new URL(`../entry/src/main/ets/model/extensions/${name}.ets`, import.meta.url), 'utf8')
const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(name))))

const A = 'a'.repeat(32)
const B = 'bp'.repeat(16)
const at = (path, id = A) => `starreach-extension://${id}/${path}`
const SITE = 'https://www.example.com/a?b'
const NO_RECEIVER = 'Could not establish connection. Receiving end does not exist.'
const CLOSED = 'The message port closed before a response was received.'
const MB = 1024 * 1024

// 在所有框架里运行的扩展。默认只在主页面里运行，与 all_frames 的默认值相同
const ALL = () => 'all'

const flush = async () => { for (let i = 0; i < 20; i++) await Promise.resolve() }

// 一个原生侧：后台网页 bg、标签页网页 t1（编号 7）。计时器由测试推进
async function setup(extra = {}) {
  const { Bridge, Sessions } = await loadFile('Bridge')
  const { Router } = await loadFile('Messaging')
  const { Mailbox } = await loadFile('Mailbox')
  const { Quota } = await loadFile('Quota')
  const quota = new Quota()
  let count = 0
  const timers = new Set()
  const handled = []
  const closed = []
  const random = () => 'r' + String(++count).padStart(31, '0')
  let sessions, bridge
  const reset = []
  const router = new Router({
    wake: extra.wake ?? (async () => {}),
    tab: extra.tab ?? ((id, tabId) => ({ id: tabId, url: 'https://native.example/', active: true })),
    later: (run, ms) => { const timer = { run, ms }; timers.add(timer); return () => timers.delete(timer) }
  })
  sessions = new Sessions(random, session => { bridge.ended(session.token); router.leave(session.token); closed.push(session.documentId); extra.closed?.(session) },
    extra.reach ?? (() => 'main'))
  bridge = new Bridge(sessions, router, {
    quota,
    mailbox: overflowed => new Mailbox(random, overflowed), reset: token => { reset.push(token) },
    startData: extra.startData ?? (id => JSON.stringify({ id })),
    moduleUrl: (session, path) => `${session.extensionId}/${path}`,
    handle: extra.handle ?? (async (session, method, args, data) => {
      handled.push({ caller: session.caller, id: session.extensionId, method, args, data })
      return { ok: true, code: '', error: '', data: '"done"' }
    })
  })
  const tick = () => { for (const timer of [...timers]) { timers.delete(timer); timer.run() } }
  const native = { quota, reset, bridge, sessions, router, timers, handled, closed, tick }
  native.key = (webId, id = A) => sessions.grant(webId, id)
  native.frame = (webId, frameUrl, key, options) => frame(bridge, webId, frameUrl, key, options)
  sessions.addWeb('bg', -1, false)
  sessions.navigated('bg', at('_background'), true)
  sessions.addWeb('t1', 7, false)
  sessions.navigated('t1', SITE, false)
  native.bgKey = native.key('bg')
  native.tabKey = native.key('t1')
  return native
}

const parse = text => {
  const cut = text.indexOf('\n')
  return { ...JSON.parse(text.slice(0, cut)), data: text.slice(cut + 1) }
}

// take 的内容：[{ ticket, head, data }]，会话无效时为 undefined
const taken = text => {
  if (text === '') return undefined
  const { data, items, ...rest } = parse(text)
  let at = 0
  const list = []
  for (let i = 0; i < items.length; i += 3) {
    const middle = at + items[i + 1]
    const end = middle + items[i + 2]
    list.push({ ticket: items[i], head: data.slice(at, middle), data: data.slice(middle, end) })
    at = end
  }
  return { ...rest, items: list }
}

// 与垫片做同样的事：握手、连接门铃、铃响后取内容。connects 为 false 时不连接门铃
function frame(bridge, webId, frameUrl, key, { connects = true } = {}) {
  const got = [], answers = new Map()
  const text = bridge.open(webId, frameUrl, key)
  const opened = text === '' ? undefined : parse(text)
  const self = { got, opened, token: opened?.token, url: frameUrl, webId, finished: 0, resets: 0, collecting: false }
  self.collect = () => {
    if (self.collecting) { self.again = true; return }
    self.collecting = true
    do {
      self.again = false
      const now = taken(bridge.take(webId, self.url, self.token))
      if (now?.reset) self.resets++
      for (const { ticket, head, data } of now?.items ?? []) {
        if (ticket === 0) got.push({ ...JSON.parse(head), data })
        else { answers.get(ticket)({ ...JSON.parse(head), data }); answers.delete(ticket) }
      }
    } while (self.again)
    self.collecting = false
  }
  // 响应结束的消息晚一步到达网页。会话已结束时不会再有结果，与垫片相同
  self.bell = () => ({ open: () => {}, ring: () => self.collect(), finish: () => {
    self.finished++
    queueMicrotask(() => {
      if (bridge.take(webId, self.url, self.token) !== '') return
      for (const resolve of answers.values()) resolve({ ok: false, code: 'session', data: '' })
      answers.clear()
    })
  } })
  self.connect = number => bridge.connectBell(webId, self.opened.extensionId, self.url, number, self.bell())
  self.raw = (web, url, token, method, args, data) => {
    const ticket = bridge.call(web, url, token, method, args, data)
    assert.equal(typeof ticket, 'string')
    return ticket === '' ? Promise.resolve({ ok: false, code: 'session', data: '' }) :
      new Promise(resolve => answers.set(Number(ticket), resolve))
  }
  self.call = (method, args = {}, data = '') => self.raw(webId, self.url, self.token, method, JSON.stringify(args), data)
  self.listen = event => self.call('events.listen', { event, on: true })
  if (connects && opened !== undefined) assert.equal(self.connect(opened.bell), true)
  return self
}

async function pair(extra) {
  const native = await setup(extra)
  const bg = native.frame('bg', at('_background'), native.bgKey)
  const page = native.frame('t1', SITE, native.tabKey)
  await bg.listen('runtime.onMessage')
  await page.listen('runtime.onMessage')
  return { ...native, bg, page }
}

test('the files have no runtime imports', () => {
  for (const name of ['Bridge', 'Messaging', 'Mailbox', 'Quota']) {
    assert.doesNotMatch(source(name), /^import (?!type )/m)
  }
})

test('only an extension page opened by the app counts as the extension', async () => {
  const { callerKind } = await loadFile('Bridge')
  assert.equal(callerKind(at('x.html'), A, A), 'extension')
  assert.equal(callerKind(at('x.html'), A, ''), 'page')
  assert.equal(callerKind(at('x.html'), A, B), 'page')
  assert.equal(callerKind(at('x.html', B), A, A), 'page')
  for (const url of ['', 'about:srcdoc', 'about:blank', 'null', SITE, `blob:${at('x')}`, `data:,${at('x')}`,
    `https://${A}/`, `starreach-extension://${A}.evil/x`, `starreach-extension://u@${A}/x`, ` ${at('x')}`]) {
    assert.equal(callerKind(url, A, A), 'page', url)
  }
})

test('extension addresses are read the same way as in the resource service', async () => {
  const { callerKind } = await loadFile('Bridge')
  const { parseExtensionUrl } = await loadFile('Resources')
  for (const url of [at('a.html'), at('a.html?x#y'), at('a', B), SITE, `starreach-extension://${A}:1/x`,
    `starreach-extension://${A.toUpperCase()}/x`, `starreach-extension://${A}a/x`]) {
    assert.equal(callerKind(url, A, A) === 'extension', parseExtensionUrl(url)?.id === A, url)
  }
})

test('pages cannot use sensitive methods, unknown names are refused for everyone', async () => {
  const { allowed } = await loadFile('Bridge')
  for (const method of ['tabs.query', 'tabs.get', 'tabs.create', 'tabs.sendMessage', 'tabs.connect', 'fetch', 'fetch.cancel',
    'offscreen.createDocument', 'alarms.create', 'runtime.getContexts']) {
    assert.equal(allowed('page', method), false, method)
    assert.equal(allowed('extension', method), true, method)
  }
  for (const method of ['runtime.sendMessage', 'runtime.connect', 'storage.get', 'i18n.detectLanguage']) {
    assert.equal(allowed('page', method), true, method)
  }
  for (const method of ['', 'scripting.executeScript', '__proto__', 'constructor', 'toString', 'has', 'Fetch', 'fetch ']) {
    assert.equal(allowed('page', method), false, method)
    assert.equal(allowed('extension', method), false, method)
  }
})

test('a refused call never reaches the handler', async () => {
  const { page, bg, handled } = await pair()
  for (const method of ['fetch', 'tabs.query', 'tabs.create', 'scripting.executeScript', '__proto__']) {
    assert.equal((await page.call(method)).code, 'method')
  }
  assert.equal((await page.call('tabs.sendMessage', { tabId: 7 }, '1')).code, 'method')
  assert.equal(handled.length, 0)
  assert.equal((await bg.call('fetch', { url: SITE }, '"x"')).data, '"done"')
  assert.deepEqual(handled, [{ caller: 'extension', id: A, method: 'fetch', args: { url: SITE }, data: '"x"' }])
})

test('the handshake needs the key of this web view', async () => {
  const native = await setup()
  const good = native.frame('t1', SITE, native.tabKey)
  assert.equal(good.opened.ok, true)
  assert.equal(good.opened.caller, 'page')
  assert.match(good.opened.token, /^[A-Za-z0-9]{16,64}$/)
  assert.deepEqual(JSON.parse(good.opened.data), { id: A })
  for (const key of [native.bgKey, '', undefined, null, 5, {}, 'x'.repeat(32)]) {
    assert.equal(native.bridge.open('t1', SITE, key), '')
  }
  assert.equal(native.bridge.open('t9', SITE, native.tabKey), '')
})

test('frames without a usable address cannot open a session', async () => {
  const native = await setup()
  for (const url of ['', 'about:srcdoc', 'about:blank', 'null', 'file:///a.html', 'data:text/html,x', at('x', B), at('x')]) {
    assert.equal(native.bridge.open('t1', url, native.tabKey), '', url)
  }
})

test('an extension address inside or in place of a web page gives no access', async () => {
  const native = await setup()
  assert.equal(native.frame('t1', at('shared.html'), native.tabKey).opened, undefined)
  // 网页自己跳到可公开的扩展页面，应用没有声明过
  native.sessions.navigated('t1', at('shared.html'), false)
  assert.equal(native.frame('t1', at('shared.html'), native.tabKey).opened, undefined)
  native.sessions.navigated('t1', at('options.html'), true)
  assert.equal(native.frame('t1', at('options.html'), native.tabKey).opened.caller, 'extension')
  // 同一个标签页离开扩展页面后资格随之失效
  native.sessions.navigated('t1', SITE, false)
  assert.equal(native.frame('t1', at('options.html'), native.tabKey).opened, undefined)
})

test('a website frame inside an extension page is still a page', async () => {
  const native = await setup({ reach: ALL })
  assert.equal(native.frame('bg', 'https://evil.example/', native.bgKey).opened.caller, 'page')
})

// bank.test 只在主页面里运行，every.test 在所有框架里运行
const declared = (id, url) => url.startsWith('https://every.test/ok') ? 'all' : url.startsWith('https://bank.test/ok') ? 'main' : ''

test('a key opens a session only where the extension declares its scripts', async () => {
  const asked = []
  const native = await setup({ reach: (id, url) => { asked.push(id); return declared(id, url) } })
  native.sessions.navigated('t1', 'https://evil.test/', false)
  assert.equal(native.frame('t1', 'https://evil.test/', native.tabKey).opened, undefined)
  assert.equal(native.frame('t1', 'https://every.test/other', native.tabKey).opened, undefined)
  // 只在主页面里运行的扩展，不能从别的网站里的框架握手
  assert.equal(native.frame('t1', 'https://bank.test/ok', native.tabKey).opened, undefined)
  assert.notEqual(native.frame('t1', 'https://every.test/ok', native.tabKey).opened, undefined)
  assert.deepEqual([...new Set(asked)], [A])
  native.sessions.navigated('t1', 'https://bank.test/ok', false)
  const page = native.frame('t1', 'https://bank.test/ok', native.tabKey)
  assert.equal(native.sessions.check(page.token, 't1', page.url).frameId, 0)
  // 先于“已显示”的通知到达的握手
  native.sessions.starting('t1', 'https://bank.test/ok/2')
  native.sessions.navigated('t1', 'https://evil.test/', false)
  native.sessions.starting('t1', 'https://bank.test/ok')
  assert.notEqual(native.frame('t1', 'https://bank.test/ok', native.tabKey).opened, undefined)
})

test('a refused handshake costs nothing: no frame number is used and nobody is pushed out', async () => {
  const native = await setup({ reach: declared })
  native.sessions.navigated('t1', 'https://every.test/ok', false)
  const kept = Array.from({ length: 100 }, () => native.frame('t1', 'https://every.test/ok', native.tabKey))
  for (let i = 0; i < 5; i++) assert.equal(native.frame('t1', 'https://evil.test/', native.tabKey).opened, undefined)
  assert.equal(native.closed.length, 0)
  assert.ok(kept.every(page => native.sessions.check(page.token, 't1', page.url) !== undefined))
})

test('a page that changed its own address may open a session again, other sites still may not', async () => {
  const native = await setup({ reach: declared })
  native.sessions.navigated('t1', 'https://bank.test/ok', false)
  const page = native.frame('t1', 'https://bank.test/ok', native.tabKey)
  // pushState 之后，之前的会话和重新握手都有效
  assert.notEqual(native.sessions.check(page.token, 't1', 'https://bank.test/moved'), undefined)
  assert.notEqual(native.frame('t1', 'https://bank.test/moved', native.tabKey).opened, undefined)
  // 换到别的网站后，它只在主页面里运行这一点不变
  native.sessions.navigated('t1', 'https://evil.test/', false)
  assert.equal(native.frame('t1', 'https://bank.test/moved', native.tabKey).opened, undefined)
  assert.equal(native.frame('t1', 'https://evil.test/', native.tabKey).opened, undefined)
  // 只记在这个扩展的这个网页组件里
  native.sessions.addWeb('t2', 8, false)
  native.sessions.navigated('t2', 'https://bank.test/moved', false)
  assert.equal(native.frame('t2', 'https://bank.test/moved', native.key('t2')).opened, undefined)
})

test('a token works by origin, not by full address', async () => {
  const { page } = await pair()
  const ask = async (webId, url) => (await page.raw(webId, url, page.token, 'storage.get', '{}', '')).code
  for (const url of ['https://www.example.com/other#x', 'https://www.example.com:443/', 'https://WWW.example.com']) {
    assert.equal(await ask('t1', url), '', url)
  }
  for (const url of ['http://www.example.com/', 'https://example.com/', 'https://www.example.com:8443/',
    'https://www.example.com.evil.com/', 'https://www.example.com@evil.com/', '', 'about:srcdoc', at('x')]) {
    assert.equal(await ask('t1', url), 'session', url)
  }
  assert.equal(await ask('bg', SITE), 'session')
})

test('navigation, closing and disabling end old sessions; keys survive navigation', async () => {
  const native = await pair()
  native.sessions.navigated('t1', SITE, false)
  assert.equal((await native.page.call('storage.get')).code, 'session')
  const next = native.frame('t1', SITE, native.tabKey)
  assert.equal((await next.call('storage.get')).code, '')
  native.sessions.closeWeb('t1')
  assert.equal((await next.call('storage.get')).code, 'session')
  assert.equal(native.frame('t1', SITE, native.tabKey).opened, undefined)
  native.sessions.closeExtension(A)
  assert.equal((await native.bg.call('storage.get')).code, 'session')
  assert.equal(native.frame('bg', at('_background'), native.bgKey).opened, undefined)
  assert.equal(native.closed.length, 3)
})

test('a frame can end only its own session', async () => {
  const native = await pair()
  const other = native.frame('t1', 'https://ads.example/', native.tabKey)
  await other.call('session.close', { token: native.page.token })
  assert.equal((await other.call('storage.get')).code, 'session')
  assert.equal((await native.page.call('storage.get')).code, '')
})

test('hostile arguments are refused without throwing', async () => {
  const { page, handled } = await pair()
  const raw = async (token, method, args, data) => (await page.raw('t1', SITE, token, method, args, data)).code
  for (const token of [undefined, null, 1, {}, [], '', 'x']) {
    assert.equal(await raw(token, 'storage.get', '{}', ''), 'session')
  }
  for (const method of [undefined, null, 1, ['storage.get'], { toString: () => 'storage.get' }]) {
    assert.equal(await raw(page.token, method, '{}', ''), 'method')
  }
  for (const args of [undefined, null, 1, {}, '', '[]', 'null', '1', '{', '"x"', `{"a":"${'x'.repeat(9000)}"}`]) {
    assert.equal(await raw(page.token, 'storage.get', args, ''), 'input', String(args).slice(0, 20))
  }
  for (const data of [undefined, null, 1, {}, []]) {
    assert.equal(await raw(page.token, 'storage.get', '{}', data), 'input')
  }
  assert.equal(handled.length, 0)
})

test('a message may have 4 MB, counted in UTF-8', async () => {
  const { page, bg } = await pair()
  const send = data => page.call('runtime.sendMessage', {}, data)
  assert.equal((await send('x'.repeat(4 * MB + 1))).code, 'size')
  assert.equal((await send('中'.repeat(4 * MB / 3 + 1))).code, 'size')
  assert.equal((await send('😀'.repeat(MB) + 'x')).code, 'size')
  assert.equal(bg.got.length, 0)
  send('x'.repeat(4 * MB))
  send('😀'.repeat(MB))
  await flush()
  assert.equal(bg.got.length, 2)
})

test('a failing handler gives a plain error', async () => {
  for (const handle of [async () => { throw new Error('/data/secret') }, () => { throw new Error('/data/secret') }]) {
    const { page } = await pair({ handle })
    const reply = await page.call('storage.get')
    assert.equal(reply.code, 'failed')
    assert.doesNotMatch(JSON.stringify(reply), /secret/)
  }
  const native = await setup({ startData: () => { throw new Error('x') } })
  assert.equal(native.bridge.open('t1', SITE, native.tabKey), '')
})

test('module addresses are issued only to a valid session', async () => {
  const { page, bridge } = await pair()
  assert.equal(bridge.moduleUrl('t1', SITE, page.token, 'main.js'), `${A}/main.js`)
  assert.equal(bridge.moduleUrl('t1', 'https://evil.example/', page.token, 'main.js'), '')
  assert.equal(bridge.moduleUrl('t1', SITE, 'x', 'main.js'), '')
  for (const path of [undefined, 1, 'x'.repeat(2000)]) {
    assert.equal(bridge.moduleUrl('t1', SITE, page.token, path), '')
  }
})

test('a message reaches the background with a native sender and gets its reply', async () => {
  const { page, bg } = await pair()
  page.url = 'https://www.example.com/pushed'
  const reply = page.call('runtime.sendMessage', { sender: { id: B }, tabId: 99, extensionId: B }, '{"a":1}')
  await flush()
  const message = bg.got[0]
  assert.equal(message.type, 'message')
  assert.equal(message.data, '{"a":1}')
  assert.deepEqual(message.sender, {
    id: A, url: 'https://www.example.com/pushed', origin: 'https://www.example.com', documentId: page.opened.documentId,
    frameId: 0, tab: { id: 7, url: 'https://native.example/', active: true, incognito: false }
  })
  assert.notEqual(message.sender.documentId, page.token)
  assert.equal(page.got.length, 0)
  await bg.call('message.reply', { id: message.id }, '{"b":2}')
  assert.deepEqual(await reply, { ok: true, code: '', error: '', data: '{"b":2}' })
})

test('a sender without a tab has no tab and no frame number', async () => {
  const { bg, sessions, frame: open, key } = await pair()
  sessions.addWeb('off', -1, false)
  sessions.navigated('off', at('offscreen.html'), true)
  const offscreen = open('off', at('offscreen.html'), key('off'))
  offscreen.call('runtime.sendMessage', {}, '1')
  await flush()
  assert.equal('tab' in bg.got[0].sender || 'frameId' in bg.got[0].sender, false)
})

test('only the main document gets frame number 0', async () => {
  const native = await pair({ reach: ALL })
  const child = native.frame('t1', 'https://ads.example/', native.tabKey)
  const again = native.frame('t1', SITE, native.tabKey)
  child.call('runtime.sendMessage', { frameId: 0 }, '1')
  again.call('runtime.sendMessage', {}, '2')
  await flush()
  const numbers = native.bg.got.map(item => item.sender.frameId)
  assert.equal(numbers.includes(0), false)
  assert.notEqual(numbers[0], numbers[1])
  // 网页脚本没有在主页面运行时，子框架也不能冒充主页面
  native.sessions.navigated('t1', SITE + '#x', false)
  native.frame('t1', 'https://www.example.com/frame', native.tabKey).call('runtime.sendMessage', {}, '3')
  await flush()
  assert.notEqual(native.bg.got[2].sender.frameId, 0)
})

test('without a listener the sender gets the browser error text', async () => {
  const { page, bg } = await pair()
  await bg.call('events.listen', { event: 'runtime.onMessage', on: false })
  const reply = await page.call('runtime.sendMessage', {}, '1')
  assert.equal(reply.ok, false)
  assert.equal(reply.error, NO_RECEIVER)
  assert.equal((await bg.call('tabs.sendMessage', { tabId: 8 }, '1')).error, NO_RECEIVER)
})

test('messages stay inside one extension and never go from page to page', async () => {
  const native = await pair({ reach: ALL })
  native.sessions.addWeb('bgB', -1, false)
  native.sessions.navigated('bgB', at('_background', B), true)
  const bgB = native.frame('bgB', at('_background', B), native.key('bgB', B))
  const pageB = native.frame('t1', SITE, native.key('t1', B))
  const child = native.frame('t1', 'https://ads.example/', native.tabKey)
  for (const item of [bgB, pageB, child]) {
    await item.listen('runtime.onMessage')
  }
  native.page.call('runtime.sendMessage', {}, '1')
  native.bg.call('tabs.sendMessage', { tabId: 7 }, '2')
  await flush()
  assert.deepEqual(native.bg.got.map(item => item.data), ['1'])
  assert.deepEqual(native.page.got.map(item => item.data), ['2'])
  assert.deepEqual(child.got.map(item => item.data), ['2'])
  assert.equal(bgB.got.length + pageB.got.length, 0)
})

test('tabs.sendMessage can pick a frame or a document', async () => {
  const native = await pair({ reach: ALL })
  const child = native.frame('t1', 'https://ads.example/', native.tabKey)
  await child.listen('runtime.onMessage')
  native.bg.call('tabs.sendMessage', { tabId: 7, frameId: 0 }, '1')
  native.bg.call('tabs.sendMessage', { tabId: 7, documentId: child.opened.documentId }, '2')
  await flush()
  assert.deepEqual(native.page.got.map(item => item.data), ['1'])
  assert.deepEqual(child.got.map(item => item.data), ['2'])
  assert.equal((await native.bg.call('tabs.sendMessage', { tabId: 7, documentId: native.page.token }, '3')).error, NO_RECEIVER)
  for (const args of [{}, { tabId: '7' }, { tabId: -1 }, { tabId: 1.5 }, { tabId: 7, frameId: 'x' }, { tabId: 7, documentId: 1 }]) {
    assert.equal((await native.bg.call('tabs.sendMessage', args, '4')).code, 'input', JSON.stringify(args))
  }
})

test('a frame that was not asked cannot answer', async () => {
  const native = await pair()
  const evil = native.frame('t1', 'https://ads.example/', native.tabKey)
  const reply = native.page.call('runtime.sendMessage', {}, '1')
  await flush()
  const id = native.bg.got[0].id
  assert.equal((await evil.call('message.reply', { id }, '"forged"')).ok, false)
  assert.equal((await evil.call('message.ack', { id, later: false })).ok, false)
  await native.bg.call('message.reply', { id }, '"real"')
  assert.equal((await reply).data, '"real"')
  assert.equal((await native.bg.call('message.reply', { id }, '"twice"')).ok, false)
})

test('when every listener declines the reply is empty and marked', async () => {
  const { page, bg } = await pair()
  const reply = page.call('runtime.sendMessage', {}, '1')
  await flush()
  await bg.call('message.ack', { id: bg.got[0].id, later: false })
  assert.deepEqual(await reply, { ok: true, code: 'none', error: '', data: '' })
})

test('closing either side settles a pending reply', async () => {
  const first = await pair()
  const toBackground = first.page.call('runtime.sendMessage', {}, '1')
  await flush()
  first.sessions.closeWeb('bg')
  assert.equal((await toBackground).error, CLOSED)

  const second = await pair()
  const toTab = second.bg.call('tabs.sendMessage', { tabId: 7 }, '1')
  const fromTab = second.page.call('runtime.sendMessage', {}, '1')
  await flush()
  await second.page.call('message.ack', { id: second.page.got[0].id, later: true })
  second.sessions.closeWeb('t1')
  assert.equal((await toTab).error, CLOSED)
  // 自己的会话结束后不再有结果
  assert.equal((await fromTab).code, 'session')
  assert.equal(second.timers.size, 0)
})

test('a removed frame that never confirms does not hang the sender', async () => {
  const native = await pair()
  const lost = native.bg.call('tabs.sendMessage', { tabId: 7 }, '1')
  await flush()
  native.tick()
  assert.deepEqual(native.page.got[1], { type: 'ping', id: native.page.got[0].id, data: '' })
  native.tick()
  assert.equal((await lost).error, CLOSED)
  assert.equal(native.timers.size, 0)
})

test('a page that is blocked for a while and resumes keeps its session', async () => {
  const native = await pair()
  const lost = native.bg.call('tabs.sendMessage', { tabId: 7, frameId: 0 }, '1')
  await flush()
  native.tick()
  native.tick()
  assert.equal((await lost).error, CLOSED)
  assert.equal(native.closed.length, 0)
  const id = native.page.got[0].id
  assert.equal((await native.page.call('message.ack', { id, later: true })).code, 'closed')
  const next = native.bg.call('tabs.sendMessage', { tabId: 7, frameId: 0 }, '2')
  await flush()
  await native.page.call('message.reply', { id: native.page.got.at(-1).id }, '"back"')
  assert.equal((await next).data, '"back"')
})

test('a frame removed after promising an answer does not hang the sender', async () => {
  const native = await pair()
  const lost = native.bg.call('tabs.sendMessage', { tabId: 7 }, '1')
  await flush()
  await native.page.call('message.ack', { id: native.page.got[0].id, later: true })
  for (let i = 0; i < 3; i++) {
    native.tick()
  }
  assert.equal((await lost).error, CLOSED)
  assert.equal(native.closed.length, 0)
})

test('a slow answer has no time limit while the frame keeps confirming', async () => {
  const native = await pair()
  const slow = native.bg.call('tabs.sendMessage', { tabId: 7 }, '1')
  await flush()
  const id = native.page.got[0].id
  for (let i = 0; i < 20; i++) {
    // 每隔一次才确认，模拟刚从后台恢复
    if (i % 2 === 0) {
      await native.page.call('message.ack', { id, later: true })
    }
    native.tick()
  }
  await native.page.call('message.reply', { id }, '"late"')
  assert.equal((await slow).data, '"late"')
  assert.equal(native.closed.length, 0)
  assert.equal(native.timers.size, 0)
})

test('a page collects only its own replies, with the same checks as a call', async () => {
  const { page, bg, bridge } = await pair()
  for (const [web, url, token] of [['bg', SITE, page.token], ['t1', 'https://evil.example/', page.token], ['t1', '', page.token],
    ['t1', SITE, bg.token], ['t1', SITE, 'x'], ['t1', SITE, ''], ['t1', SITE, undefined], ['t1', SITE, {}]]) {
    assert.equal(bridge.take(web, url, token), '')
    assert.equal(bridge.renewBell(web, url, token), '')
    assert.equal(bridge.call(web, url, token, 'storage.get', '{}', ''), '')
  }
})

test('nothing in the bridge returns a promise', async () => {
  const { page, bridge } = await pair({ handle: () => new Promise(() => {}) })
  const made = [bridge.call('t1', SITE, page.token, 'storage.get', '{}', ''), bridge.take('t1', SITE, page.token),
    bridge.renewBell('t1', SITE, page.token), bridge.moduleUrl('t1', SITE, page.token, 'm.js'), bridge.open('t1', SITE, 'x')]
  for (const value of made) assert.equal(typeof value, 'string')
})

test('the first part of a call has run when it returns', async () => {
  const { page, bridge, handled } = await pair()
  const before = handled.length
  bridge.call('t1', SITE, page.token, 'storage.set', '{}', 'x')
  assert.equal(handled.length, before + 1)
})

test('the bell belongs to one session and one extension', async () => {
  const native = await setup()
  const page = native.frame('t1', SITE, native.tabKey, { connects: false })
  const number = page.opened.bell
  assert.match(number, /^[A-Za-z0-9]{16,64}$/)
  const connect = (web, id, url, given) => native.bridge.connectBell(web, id, url, given, page.bell())
  assert.equal(connect('bg', A, SITE, number), false)
  assert.equal(connect('t1', B, SITE, number), false)
  assert.equal(connect('t1', A, 'https://evil.example/', number), false)
  assert.equal(connect('t1', A, SITE, ''), false)
  // 系统可能还不知道框架的地址
  assert.equal(connect('t1', A, '', number), true)
  assert.equal(connect('t1', A, SITE, number), false)
  const next = native.bridge.renewBell('t1', SITE, page.token)
  assert.equal(page.finished, 1)
  assert.equal(connect('t1', A, SITE, number), false)
  assert.equal(connect('t1', A, SITE, next), true)
})

test('a refused second request for the same number does not end the live one when it stops', async () => {
  const native = await pair()
  const { page, bridge } = native
  const number = page.opened.bell
  const door = () => ({ open: () => {}, ring: () => {}, finish: () => {} })
  for (let i = 0; i < 2; i++) {
    assert.equal(bridge.connectBell('t1', A, SITE, number, door()), false)
    bridge.refusedBell('t1', number)
  }
  bridge.refusedBell('t1', 'other')
  bridge.stoppedBell('t1', number)
  bridge.stoppedBell('t1', number)
  let answer
  page.call('storage.get').then(value => { answer = value })
  await flush()
  assert.notEqual(answer, undefined)
  // 真的断开了
  bridge.stoppedBell('t1', number)
  page.call('storage.get').then(() => { answer = 'late' })
  await flush()
  assert.notEqual(answer, 'late')
})

test('replies that arrive while the bell is down are collected after it is connected again', async () => {
  const native = await pair()
  native.bridge.stoppedBell('t1', native.page.opened.bell)
  let answer
  native.page.call('runtime.sendMessage', {}, '1').then(value => { answer = value })
  await flush()
  native.bg.call('message.reply', { id: native.bg.got[0].id }, '2')
  await flush()
  assert.equal(answer, undefined)
  assert.equal(native.page.finished, 0)
  native.page.connect(native.bridge.renewBell('t1', SITE, native.page.token))
  await flush()
  assert.equal(answer.data, '2')
})

test('every way a session ends finishes its bell', async () => {
  for (const end of [n => n.sessions.navigated('t1', SITE, false), n => n.sessions.closeWeb('t1'), n => n.sessions.closeExtension(A),
    n => n.sessions.addWeb('t1', 7, false), n => n.page.call('session.close'),
    n => { n.page.call('session.close', { later: true }); n.tick() }]) {
    const native = await pair()
    end(native)
    assert.equal(native.page.finished, 1, String(end))
    assert.equal(native.bridge.take('t1', SITE, native.page.token), '')
    assert.equal(native.bridge.mailboxes.has(native.page.token), false)
  }
})

test('a page that stopped collecting starts over with the same session', async () => {
  const native = await pair({ reach: ALL })
  const lazy = native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false })
  lazy.listen('runtime.onMessage')
  const sent = native.bg.call('tabs.sendMessage', { tabId: 7, frameId: lazy.opened.frameId, documentId: lazy.opened.documentId }, '1')
  await flush()
  // 代发请求的内容由发送方等着取，见 drained；真的放满时才从头开始
  while (native.router.push(lazy.token, 'fetch.data', '1', 'x'.repeat(4 * MB)));
  await flush()
  assert.deepEqual(native.reset, [lazy.token])
  // 发给它的消息不会再有回复
  assert.equal((await sent).error, CLOSED)
  lazy.connect(lazy.opened.bell)
  assert.equal(lazy.resets, 1)
  await lazy.listen('runtime.onMessage')
  const again = native.bg.call('tabs.sendMessage', { tabId: 7, documentId: lazy.opened.documentId }, '2')
  await flush()
  await lazy.call('message.reply', { id: lazy.got.at(-1).id }, '3')
  assert.equal((await again).data, '3')
  assert.equal(native.closed.length, 0)
})

// 一个不取内容的标签页网页，不影响谁的额度由调用的测试检查
const second = native => {
  native.sessions.addWeb('t2', 8, false)
  native.sessions.navigated('t2', SITE, false)
  return native.frame('t2', SITE, native.key('t2'))
}
const big = 'x'.repeat(4 * MB)

test('a page that floods the background loses its own connection, other tabs notice nothing', async () => {
  const native = await setup()
  const bg = native.frame('bg', at('_background'), native.bgKey, { connects: false })
  const page = native.frame('t1', SITE, native.tabKey), other = second(native)
  bg.listen('runtime.onConnect')
  bg.listen('runtime.onMessage')
  await flush()
  const port = async from => Number((await from.call('runtime.connect', { name: '', ref: 1 })).data)
  const mine = await port(page), theirs = await port(other)
  const codes = []
  for (let i = 0; i < 20; i++) codes.push((await page.call('port.post', { port: mine }, big)).code)
  assert.equal(codes[0], '')
  assert.equal(codes.at(-1), 'closed')
  assert.ok(codes.filter(code => code === '').length <= 4)
  // 发送的一方也会知道
  assert.equal(page.got.at(-1).type, 'disconnect')
  assert.equal((await page.call('runtime.sendMessage', {}, big)).code, 'busy')
  assert.deepEqual(native.reset, [])
  assert.equal((await other.call('port.post', { port: theirs }, '"ok"')).code, '')
  bg.connect(bg.opened.bell)
  await flush()
  assert.equal(bg.resets, 0)
  assert.ok(bg.got.some(item => item.type === 'disconnect' && item.port === mine))
  assert.ok(bg.got.some(item => item.type === 'port' && item.port === theirs))
  const reply = page.call('runtime.sendMessage', {}, '1')
  await flush()
  bg.call('message.reply', { id: bg.got.at(-1).id }, '2')
  assert.equal((await reply).data, '2')
  assert.ok(native.quota.used < 1000)
})

test('storage events from one page are dropped when too many wait, those of others still arrive', async () => {
  const native = await setup()
  const bg = native.frame('bg', at('_background'), native.bgKey, { connects: false })
  const page = native.frame('t1', SITE, native.tabKey), other = second(native)
  bg.listen('storage.onChanged')
  await flush()
  const session = one => native.sessions.check(one.token, one.webId, SITE)
  for (let i = 0; i < 20; i++) native.router.emit(A, 'storage.onChanged', big, true, session(page))
  native.router.emit(A, 'storage.onChanged', 'other', true, session(other))
  native.router.emit(A, 'storage.onChanged', 'app', true)
  assert.deepEqual(native.reset, [])
  bg.connect(bg.opened.bell)
  assert.deepEqual(bg.got.slice(-2).map(item => item.data), ['other', 'app'])
  assert.ok(bg.got.length < 7)
})

test('many senders together never reset the background, and can send again after it collects', async () => {
  const native = await setup()
  const bg = native.frame('bg', at('_background'), native.bgKey, { connects: false })
  bg.listen('runtime.onMessage')
  await flush()
  const senders = Array.from({ length: 6 }, (_, i) => {
    native.sessions.addWeb('s' + i, 20 + i, false)
    native.sessions.navigated('s' + i, SITE, false)
    return native.frame('s' + i, SITE, native.key('s' + i))
  })
  const codes = []
  for (const one of senders) for (let i = 0; i < 4; i++) {
    one.call('runtime.sendMessage', {}, big).then(reply => codes.push(reply.code))
    await flush()
  }
  // 每个发送方放得下 3 条，合计 72 MB，超过一个队列自己内容的上限
  assert.deepEqual(codes, Array(6).fill('busy'))
  assert.deepEqual(native.reset, [])
  bg.connect(bg.opened.bell)
  await flush()
  assert.equal(bg.resets, 0)
  assert.equal(bg.got.length, 18)
  senders[0].call('runtime.sendMessage', {}, big)
  await flush()
  assert.equal(bg.got.length, 19)
})

test('a port message refused by the quota disconnects both ends', async () => {
  for (const isOpener of [true, false]) {
    const native = await pair({ handle: () => new Promise(() => {}) })
    const { bg, page } = native
    await bg.listen('runtime.onConnect')
    const port = Number((await page.call('runtime.connect', { name: '', ref: 1 })).data)
    const from = isOpener ? page : bg
    for (let i = 0; i < 23; i++) from.call('storage.set', {}, big)
    assert.equal((await from.call('port.post', { port }, '"small"')).code, '')
    assert.equal((await from.call('port.post', { port }, big)).code, 'busy')
    await flush()
    for (const one of [bg, page]) assert.equal(one.got.at(-1).type, 'disconnect')
    assert.equal((await from.call('port.post', { port }, '"later"')).code, 'closed')
    // 别人的连接编号不起作用
    const other = Number((await page.call('runtime.connect', { name: '', ref: 2 })).data)
    const stranger = native.frame('t1', SITE, native.tabKey)
    for (let i = 0; i < 3; i++) stranger.call('port.post', { port: other }, big)
    await flush()
    assert.equal((await page.call('port.post', { port: other }, '1')).code, '')
  }
})

test('a reply refused by the quota reaches the sender as an error', async () => {
  const { bg, page } = await pair({ handle: () => new Promise(() => {}) })
  const answer = bg.call('tabs.sendMessage', { tabId: 7 }, '1')
  await flush()
  for (let i = 0; i < 23; i++) page.call('storage.set', {}, big)
  assert.equal((await page.call('message.reply', { id: page.got.at(-1).id }, big)).code, 'busy')
  assert.equal((await answer).code, 'busy')
})

// 编号是连续的，猜得到
test('a refused reply to a message that was not sent to that page changes nothing', async () => {
  const native = await pair({ handle: () => new Promise(() => {}) })
  const { bg, page } = native
  const stranger = second(native)
  const answer = bg.call('tabs.sendMessage', { tabId: 7 }, '1')
  let isDone = false
  void answer.then(() => { isDone = true })
  await flush()
  const { id } = page.got.at(-1)
  for (let i = 0; i < 23; i++) stranger.call('storage.set', {}, big)
  await stranger.call('message.reply', { id }, big)
  await flush()
  assert.equal(isDone, false)
  await page.call('message.reply', { id }, '"mine"')
  assert.equal((await answer).data, '"mine"')
})

test('replies of the background may fill the queue of the page that asked', async () => {
  const { bg, page, quota, reset } = await pair()
  const codes = []
  for (let i = 0; i < 60; i++) page.call('runtime.sendMessage', {}, '1').then(reply => codes.push(reply.code))
  await flush()
  // 网页在忙，先不来取
  page.collecting = true
  for (const item of bg.got.slice()) await bg.call('message.reply', { id: item.id }, 'x'.repeat(580 * 1024))
  await flush()
  page.collecting = false
  page.collect()
  await flush()
  assert.deepEqual(codes, Array(60).fill(''))
  assert.deepEqual(reset, [])
  assert.equal(quota.used, 0)
})

test('one event for many frames of a page counts once', async () => {
  const native = await setup({ reach: ALL })
  const frames = Array.from({ length: 50 }, () => native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false }))
  frames.forEach(one => one.listen('storage.onChanged'))
  await flush()
  native.router.emit(A, 'storage.onChanged', big, true)
  for (const one of frames) one.connect(one.opened.bell)
  assert.ok(frames.every(one => one.got.length === 1))
  assert.equal(native.quota.used, 0)
})

test('results nobody collects are limited for all frames of a page together', async () => {
  const native = await setup({ reach: ALL, handle: async () => ({ ok: true, code: '', error: '', data: 'x'.repeat(4 * MB) }) })
  const frames = Array.from({ length: 10 }, () => native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false }))
  const codes = []
  for (const one of frames) for (let i = 0; i < 10; i++) one.call('storage.get').then(reply => codes.push(reply.code))
  await new Promise(resolve => setImmediate(resolve))
  assert.ok(native.quota.used <= 96 * MB)
  for (const one of frames) one.connect(one.opened.bell)
  await flush()
  // 每次调用都有结果，放不下的是 busy
  assert.equal(codes.length, 100)
  assert.ok(codes.filter(code => code === '').length >= 20)
  assert.ok(codes.filter(code => code === 'busy').length >= 70)
  assert.deepEqual(native.reset, [])
  assert.equal(native.quota.used, 0)
})

test('short results count too, and a page that collects none starts over instead of filling the memory', async () => {
  const native = await setup({ reach: ALL, handle: async () => ({ ok: true, code: '', error: '', data: 'x'.repeat(1000) }) })
  const lazy = Array.from({ length: 2 }, () => native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false }))
  lazy[0].call('storage.get')
  await flush()
  assert.ok(native.quota.used > 1000)
  lazy[0].connect(lazy[0].opened.bell)
  await flush()
  assert.equal(native.quota.used, 0)
  // 这个网页的额度已经用完，短的结果仍能放下一些
  const rest = native.quota.charge('t1 ' + A, 96 * MB)
  assert.equal(native.quota.charge('t1 ' + A, 1), undefined)
  for (let i = 0; i < 100; i++) lazy[1].call('storage.get')
  await flush()
  assert.deepEqual(native.reset, [])
  assert.ok(native.quota.used > 96 * MB)
  for (let i = 0; i < 40000 && native.reset.length === 0; i++) {
    lazy[1].call('storage.get')
    if (i % 100 === 0) await flush()
  }
  assert.deepEqual(native.reset, [lazy[1].token])
  assert.ok(native.quota.used <= 104 * MB)
  rest.release()
  lazy[1].connect(lazy[1].opened.bell)
  await flush()
  assert.equal(lazy[1].resets, 1)
  assert.equal((await lazy[1].call('storage.get')).data.length, 1000)
  assert.equal(native.quota.used, 0)
})

test('short results stay within a small share when other pages have used up the space of the app', async () => {
  const native = await setup({ reach: ALL, handle: async () => ({ ok: true, code: '', error: '', data: 'x'.repeat(1000) }) })
  const others = [96, 96, 64].map((size, i) => native.quota.charge('other' + i, size * MB))
  const lazy = native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false })
  let most = 0
  for (let i = 0; i < 60000 && native.reset.length === 0; i++) {
    lazy.call('storage.get')
    if (i % 100 === 0) {
      await flush()
      most = Math.max(most, native.quota.used - 256 * MB)
    }
  }
  assert.deepEqual(native.reset, [lazy.token])
  assert.ok(most > 8 * MB && most <= 16 * MB, String(most / MB))
  lazy.connect(lazy.opened.bell)
  await flush()
  assert.equal(native.quota.used, 256 * MB)
  others.forEach(one => one.release())
  assert.equal(native.quota.used, 0)
})

test('a large result that comes after its session ended is not counted', async () => {
  let answer
  const native = await setup({ handle: () => new Promise(resolve => { answer = resolve }) })
  const page = native.frame('t1', SITE, native.tabKey)
  page.call('storage.get')
  await flush()
  page.call('session.close')
  answer({ ok: true, code: '', error: '', data: 'x'.repeat(2000) })
  await flush()
  assert.equal(native.quota.used, 0)
})

test('one frame that collects nothing gets busy for its own calls, not a reset', async () => {
  const native = await setup({ handle: async () => ({ ok: true, code: '', error: '', data: 'x'.repeat(4 * MB) }) })
  const lazy = native.frame('t1', SITE, native.tabKey, { connects: false })
  const codes = []
  for (let i = 0; i < 20; i++) lazy.call('storage.get').then(reply => codes.push(reply.code))
  await flush()
  assert.deepEqual(native.reset, [])
  lazy.connect(lazy.opened.bell)
  await flush()
  assert.equal(codes.filter(code => code === '').length, 15)
  assert.equal(codes.filter(code => code === 'busy').length, 5)
})

test('calls that are still running count too, even after their session ended', async () => {
  const waiting = []
  const native = await setup({ handle: () => new Promise(resolve => waiting.push(resolve)) })
  const codes = []
  for (let i = 0; i < 40; i++) {
    const page = native.frame('t1', SITE, native.tabKey)
    page.call('storage.set', {}, big).then(reply => codes.push(reply.code))
    await flush()
    // 控制用的调用不受影响
    assert.equal((await page.call('events.listen', { event: 'runtime.onMessage', on: true })).code, '')
    page.call('session.close')
  }
  assert.ok(waiting.length <= 24)
  assert.equal(codes.filter(code => code === 'busy').length, 40 - waiting.length)
  assert.ok(native.quota.used > 80 * MB)
  waiting.forEach(resolve => resolve({ ok: true, code: '', error: '', data: '' }))
  await flush()
  assert.equal(native.quota.used, 0)
})

test('a page that collects nothing cannot use up the space of the background', async () => {
  const native = await setup({ reach: ALL })
  const bg = native.frame('bg', at('_background'), native.bgKey)
  const lazy = Array.from({ length: 10 }, () => native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false }))
  lazy.forEach(one => one.listen('runtime.onMessage'))
  const other = second(native)
  await other.listen('runtime.onMessage')
  const codes = []
  for (const one of lazy) for (let i = 0; i < 5; i++) {
    bg.call('tabs.sendMessage', { tabId: 7, frameId: one.opened.frameId, documentId: one.opened.documentId }, big).then(reply => codes.push(reply.code))
  }
  await flush()
  assert.ok(codes.length >= 25 && codes.every(code => code === 'busy'))
  const sent = bg.call('tabs.sendMessage', { tabId: 8 }, big)
  await flush()
  await other.call('message.reply', { id: other.got[0].id }, '1')
  assert.equal((await sent).data, '1')
})

test('large replies count for the page that sends them', async () => {
  const native = await setup()
  const bg = native.frame('bg', at('_background'), native.bgKey, { connects: false })
  const page = native.frame('t1', SITE, native.tabKey)
  await page.listen('runtime.onMessage')
  const codes = []
  for (let i = 0; i < 10; i++) bg.call('tabs.sendMessage', { tabId: 7 }, '1').then(reply => codes.push(reply.code))
  await flush()
  for (const item of page.got) await page.call('message.reply', { id: item.id }, big)
  await flush()
  bg.connect(bg.opened.bell)
  await flush()
  assert.equal(codes.filter(code => code === '').length, 3)
  assert.equal(codes.filter(code => code === 'busy').length, 7)
  assert.deepEqual(native.reset, [])
})

test('a sender of chunks can wait for the page to collect them', async () => {
  const native = await pair({ reach: ALL })
  const lazy = native.frame('t1', 'https://ads.example/', native.tabKey, { connects: false })
  assert.equal(native.bridge.drained(lazy.token), undefined)
  for (let i = 0; i < 4; i++) assert.equal(native.router.push(lazy.token, 'fetch.data', '1', 'x'.repeat(MB)), true)
  let drained = false
  native.bridge.drained(lazy.token).then(() => { drained = true })
  await flush()
  assert.equal(drained, false)
  lazy.connect(lazy.opened.bell)
  await flush()
  assert.equal(drained, true)
  assert.equal(native.bridge.drained('gone'), undefined)
  assert.equal(native.router.push('gone', 'fetch.data', '1', ''), false)
})

test('a message wakes the background first, in order, and gives up after a time limit', async () => {
  let started
  const native = await setup({ wake: () => new Promise(resolve => { started = resolve }) })
  const page = native.frame('t1', SITE, native.tabKey)
  page.call('runtime.sendMessage', {}, '1')
  await flush()
  const bg = native.frame('bg', at('_background'), native.bgKey)
  await bg.listen('runtime.onMessage')
  assert.equal(bg.got.length, 0)
  started()
  await flush()
  assert.deepEqual(bg.got.map(item => item.data), ['1'])

  const stuck = await setup({ wake: () => new Promise(() => {}) })
  const reply = stuck.frame('t1', SITE, stuck.tabKey).call('runtime.sendMessage', {}, '1')
  await flush()
  stuck.tick()
  assert.equal((await reply).error, NO_RECEIVER)
  for (const wake of [async () => { throw new Error('x') }, () => { throw new Error('x') }]) {
    const broken = await setup({ wake })
    assert.equal((await broken.frame('t1', SITE, broken.tabKey).call('runtime.sendMessage', {}, '1')).error, NO_RECEIVER)
    assert.equal(broken.timers.size, 0)
  }
})

test('waiting messages are limited in total size', async () => {
  const native = await setup({ reach: ALL, wake: () => new Promise(() => {}) })
  const page = native.frame('t1', SITE, native.tabKey)
  const child = native.frame('t1', 'https://ads.example/', native.tabKey)
  const codes = []
  for (let i = 0; i < 6; i++) {
    (i % 2 ? page : child).call('runtime.sendMessage', {}, 'x'.repeat(4 * MB)).then(reply => codes.push(reply.code))
  }
  await flush()
  assert.deepEqual(codes, ['busy', 'busy'])
})

test('closing the session does not free the quota while the message is still held', async () => {
  const native = await setup({ wake: () => new Promise(() => {}) })
  const codes = []
  // 会话结束后结果不再交给网页，直接看路由给出的
  const send = native.router.send.bind(native.router)
  native.router.send = async (...args) => { const reply = await send(...args); codes.push(reply.code); return reply }
  const spam = () => {
    const page = native.frame('t1', SITE, native.tabKey)
    page.call('runtime.sendMessage', {}, 'x'.repeat(4 * MB))
    page.call('session.close')
  }
  for (let i = 0; i < 10; i++) {
    spam()
  }
  await flush()
  assert.equal(codes.filter(code => code === 'busy').length, 6)
  // 会话结束后等待立即中止，不占着内容等后台
  assert.equal(codes.filter(code => code === 'closed').length, 4)
  assert.equal(native.timers.size, 0)
  spam()
  await flush()
  assert.equal(codes.at(-1), 'closed')
})

test('one tab cannot use up the quota of the background for other tabs', async () => {
  const native = await pair()
  native.sessions.addWeb('t2', 8, false)
  native.sessions.navigated('t2', SITE, false)
  const other = native.frame('t2', SITE, native.key('t2'))
  for (const item of [other, native.page]) {
    await item.listen('runtime.onMessage')
    await item.listen('runtime.onConnect')
  }
  let busy = 0
  for (let i = 0; i < 1001; i++) {
    native.bg.call('tabs.sendMessage', { tabId: 7 }, '1').then(reply => { busy += reply.code === 'busy' ? 1 : 0 })
  }
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(busy, 1)
  native.bg.call('tabs.sendMessage', { tabId: 8 }, '2')
  await flush()
  assert.equal(other.got.length, 1)
  const connect = async tabId => (await native.bg.call('tabs.connect', { tabId, name: '', ref: 1 })).code
  for (let i = 0; i < 100; i++) {
    assert.equal(await connect(7), '')
  }
  assert.equal(await connect(7), 'busy')
  assert.equal(await connect(8), '')
  // 发给标签页的不占用发给扩展页面的额度
  assert.equal((await native.bg.call('runtime.sendMessage', {}, '3')).error, NO_RECEIVER)
})

test('granting again on a loaded page does not free frame number 0', async () => {
  const native = await pair()
  const key = native.key('t1')
  assert.equal(native.frame('t1', SITE, native.tabKey).opened, undefined)
  native.frame('t1', SITE, key).call('runtime.sendMessage', {}, '1')
  await flush()
  assert.notEqual(native.bg.got[0].sender.frameId, 0)
})

test('the private flag comes from the web view and can be ended on its own', async () => {
  for (const tab of [() => undefined, (id, tabId) => ({ id: tabId, incognito: false, title: 't' })]) {
    const native = await pair({ tab })
    native.sessions.addWeb('p', 9, true)
    native.sessions.navigated('p', SITE, false)
    const key = native.key('p')
    const hidden = native.frame('p', SITE, key)
    hidden.call('runtime.sendMessage', {}, '1')
    native.page.call('runtime.sendMessage', {}, '2')
    await flush()
    assert.deepEqual(native.bg.got.map(item => [item.sender.tab.id, item.sender.tab.incognito]), [[9, true], [7, false]])
    native.sessions.closeIncognito(B)
    assert.equal((await hidden.call('storage.get')).code, '')
    native.sessions.closeIncognito(A)
    assert.equal((await hidden.call('storage.get')).code, 'session')
    assert.equal(native.frame('p', SITE, key).opened, undefined)
    assert.equal((await native.page.call('storage.get')).code, '')
  }
})

test('a failing cleanup callback does not stop the others', async t => {
  t.mock.method(console, 'error', () => {})
  const native = await pair({ reach: ALL, closed: () => { throw new Error('x') } })
  native.frame('t1', 'https://ads.example/', native.tabKey)
  native.sessions.navigated('t1', at('options.html'), true)
  assert.equal(native.closed.length, 2)
  assert.equal(native.frame('t1', at('options.html'), native.tabKey).opened.caller, 'extension')
})

test('pending messages are limited', async () => {
  const native = await pair()
  let busy = 0
  for (let i = 0; i < 1005; i++) {
    native.page.call('runtime.sendMessage', {}, '1').then(reply => { busy += reply.code === 'busy' ? 1 : 0 })
  }
  await flush()
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(busy, 5)
})

test('open ports and sessions are limited, the main document is kept', async () => {
  const native = await pair({ reach: ALL })
  await native.bg.listen('runtime.onConnect')
  const codes = []
  for (let i = 0; i < 101; i++) {
    codes.push((await native.page.call('runtime.connect', { name: '', ref: i })).code)
  }
  assert.deepEqual(codes.filter(code => code !== ''), ['busy'])

  const children = []
  for (let i = 0; i < 100; i++) {
    children.push(native.frame('t1', 'https://ads.example/', native.tabKey))
  }
  assert.equal((await children[0].call('storage.get')).code, 'session')
  assert.equal((await children[1].call('storage.get')).code, '')
  assert.equal((await native.page.call('storage.get')).code, '')
})

test('only known events can be subscribed to', async () => {
  const { page, bg } = await pair()
  for (const event of ['tabs.onUpdated', 'alarms.onAlarm', 'runtime.onInstalled', '__proto__', '', 1]) {
    assert.equal((await page.call('events.listen', { event, on: true })).code, 'input', String(event))
  }
  assert.equal((await bg.listen('tabs.onUpdated')).ok, true)
  assert.equal((await bg.listen('tabs.onNothing')).code, 'input')
})

test('events go to subscribers of one extension, private ones skip pages', async () => {
  const { page, bg, router } = await pair()
  await page.listen('storage.onChanged')
  await bg.listen('storage.onChanged')
  router.emit(A, 'storage.onChanged', '1', true)
  router.emit(A, 'storage.onChanged', '2', false)
  router.emit(B, 'storage.onChanged', '3', true)
  assert.deepEqual(page.got, [{ type: 'event', event: 'storage.onChanged', data: '1' }])
  assert.deepEqual(bg.got.map(item => item.data), ['1', '2'])
  assert.equal(router.push(bg.token, 'fetch', '5', 'abc'), true)
  assert.deepEqual(bg.got[2], { type: 'fetch', id: '5', data: 'abc' })
  assert.equal(router.push('gone', 'fetch', '5', 'abc'), false)
})

test('a port carries messages both ways until one side closes it', async () => {
  const { page, bg, sessions } = await pair()
  assert.equal((await page.call('runtime.connect', { name: 'p', ref: 3 })).error, NO_RECEIVER)
  await bg.listen('runtime.onConnect')
  const port = JSON.parse((await page.call('runtime.connect', { name: 'p', ref: 3 })).data)
  assert.equal(bg.got[0].type, 'connect')
  assert.equal(bg.got[0].port, port)
  assert.equal(bg.got[0].name, 'p')
  assert.equal(bg.got[0].sender.tab.id, 7)
  await page.call('port.post', { port }, '1')
  await bg.call('port.post', { port }, '2')
  assert.deepEqual(bg.got[1], { type: 'port', port, data: '1' })
  assert.deepEqual(page.got[0], { type: 'port', port, ref: 3, data: '2' })
  await bg.call('port.close', { port })
  assert.deepEqual(page.got[1], { type: 'disconnect', port, ref: 3, data: '' })
  assert.equal((await page.call('port.post', { port }, '3')).ok, false)

  const next = JSON.parse((await page.call('runtime.connect', { name: 'q', ref: 4 })).data)
  sessions.closeWeb('t1')
  assert.deepEqual(bg.got.at(-1), { type: 'disconnect', port: next, data: '' })
})

test('a port belongs to its two ends', async () => {
  const native = await pair()
  await native.bg.listen('runtime.onConnect')
  const evil = native.frame('t1', 'https://ads.example/', native.tabKey)
  const port = JSON.parse((await native.page.call('runtime.connect', { name: '', ref: 1 })).data)
  assert.equal((await evil.call('port.post', { port }, '"x"')).ok, false)
  assert.equal((await evil.call('port.close', { port })).ok, false)
  assert.equal((await native.page.call('port.post', { port }, '1')).ok, true)
  for (const args of [{ name: 1, ref: 1 }, { name: 'x'.repeat(1025), ref: 1 }, { name: '', ref: 'x' }, { name: '' }]) {
    assert.equal((await native.page.call('runtime.connect', args)).code, 'input')
  }
})

test('the background can open a port to a tab', async () => {
  const { page, bg } = await pair()
  await page.listen('runtime.onConnect')
  assert.equal((await bg.call('tabs.connect', { tabId: 7, name: 'n', ref: 1, frameId: 0 })).ok, true)
  assert.equal(page.got[0].type, 'connect')
})

test('a leaving page can have its session closed a moment later, once', async () => {
  const native = await pair()
  const before = native.timers.size
  const open = () => native.sessions.sessions.filter(item => item.webId === 't1').length
  assert.equal((await native.page.call('session.close', { later: true })).ok, true)
  for (let i = 0; i < 50; i++) await native.page.call('session.close', { later: true })
  assert.equal(native.timers.size, before + 1)
  assert.equal((await native.page.call('storage.set')).ok, true)
  assert.equal(open(), 1)
  native.tick()
  assert.equal(open(), 0)
  assert.equal(native.bridge.leaving.size, 0)
  assert.equal((await native.page.call('storage.set')).code, 'session')
  // 其他值按立即结束处理
  const again = native.frame('t1', SITE, native.tabKey)
  await again.call('session.close', { later: 'x' })
  assert.equal(open(), 0)
})

test('a new document that opens before its navigation is reported keeps its session as the main frame', async () => {
  const { sessions, tabKey, closed } = await setup({ reach: ALL })
  const NEXT = 'https://www.example.com/next'
  const old = sessions.open(tabKey, 't1', SITE)
  sessions.starting('t1', NEXT)
  const lateChild = sessions.open(tabKey, 't1', 'https://ads.example.net/')
  const early = sessions.open(tabKey, 't1', NEXT + '#part')
  // 通知到达之前发出的消息也带着正确的编号
  assert.equal(early.frameId, 0)
  sessions.navigated('t1', NEXT, false)
  assert.deepEqual(closed.sort(), [old.documentId, lateChild.documentId].sort())
  assert.equal(sessions.check(early.token, 't1', NEXT), early)
  assert.notEqual(sessions.open(tabKey, 't1', NEXT).frameId, 0)
})

test('reloading the same address ends the old session, only the one opened since then stays', async () => {
  const { sessions, tabKey } = await setup()
  const old = sessions.open(tabKey, 't1', SITE)
  sessions.starting('t1', SITE)
  const early = sessions.open(tabKey, 't1', SITE)
  sessions.navigated('t1', SITE, false)
  assert.equal(sessions.check(old.token, 't1', SITE), undefined)
  assert.equal(sessions.check(early.token, 't1', SITE)?.frameId, 0)
  // 没有报告过开始跳转时分不清新旧
  sessions.navigated('t1', SITE, false)
  assert.equal(sessions.check(early.token, 't1', SITE), undefined)
  assert.equal(sessions.open(tabKey, 't1', SITE).frameId, 0)
})

test('a redirect that was not reported still leaves the new document as the main frame', async () => {
  const { sessions, tabKey } = await setup({ reach: ALL })
  sessions.starting('t1', 'https://short.example/')
  const early = sessions.open(tabKey, 't1', 'https://long.example/')
  sessions.navigated('t1', 'https://long.example/', false)
  assert.equal(sessions.check(early.token, 't1', 'https://long.example/')?.frameId, 0)
})

// 模拟器上每一次跳转都报告过，包括后退、前进、POST、逐步重定向和网页打开的新窗口，所以这种情况没有遇到过
test('an extension for main pages is refused at an address that was not reported, and works once the page is shown', async () => {
  const { sessions, tabKey } = await setup()
  sessions.starting('t1', 'https://short.example/')
  assert.equal(sessions.open(tabKey, 't1', 'https://long.example/'), undefined)
  sessions.starting('t1', 'https://long.example/')
  const early = sessions.open(tabKey, 't1', 'https://long.example/')
  sessions.navigated('t1', 'https://long.example/', false)
  assert.equal(sessions.check(early.token, 't1', 'https://long.example/')?.frameId, 0)
  sessions.navigated('t1', 'https://other.example/', false)
  assert.notEqual(sessions.open(tabKey, 't1', 'https://other.example/'), undefined)
})

test('an iframe of the old page at the next address does not take the place of the new main page', async () => {
  const { sessions, tabKey, closed } = await setup()
  const NEXT = 'https://www.example.com/next'
  const old = sessions.open(tabKey, 't1', SITE)
  sessions.starting('t1', NEXT)
  const frame = sessions.open(tabKey, 't1', NEXT)
  const early = sessions.open(tabKey, 't1', NEXT)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(early.token, 't1', NEXT)?.frameId, 0)
  // 分不清哪个是主页面，另一个留作子框架，不结束
  assert.notEqual(sessions.check(frame.token, 't1', NEXT)?.frameId ?? 0, 0)
  assert.deepEqual(closed, [old.documentId])
})

test('a late notice about one navigation does not end the pages of that one or of the next', async () => {
  const { sessions, tabKey } = await setup()
  const FIRST = 'https://www.example.com/1', SECOND = 'https://www.example.com/2'
  sessions.starting('t1', FIRST)
  const first = sessions.open(tabKey, 't1', FIRST)
  sessions.starting('t1', SECOND)
  const second = sessions.open(tabKey, 't1', SECOND)
  sessions.navigated('t1', FIRST, false)
  assert.equal(sessions.check(first.token, 't1', FIRST)?.frameId, 0)
  assert.equal(sessions.check(second.token, 't1', SECOND), second)
  sessions.navigated('t1', SECOND, false)
  assert.equal(sessions.check(first.token, 't1', FIRST), undefined)
  assert.equal(sessions.check(second.token, 't1', SECOND)?.frameId, 0)
})

test('a commit of another address keeps the navigation that is still under way', async () => {
  const { sessions, tabKey } = await setup()
  const NEXT = 'https://www.example.com/next'
  sessions.starting('t1', NEXT)
  sessions.navigated('t1', 'https://other.example/', false)
  const early = sessions.open(tabKey, 't1', NEXT)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(early.token, 't1', NEXT)?.frameId, 0)
})

test('after an abandoned navigation an iframe at that address is an ordinary iframe', async () => {
  const { sessions, tabKey } = await setup()
  const FILE = 'https://www.example.com/file.zip', NEXT = 'https://www.example.com/next'
  assert.equal(sessions.open(tabKey, 't1', SITE).frameId, 0)
  for (const url of [FILE + '#x', '']) {
    sessions.starting('t1', FILE)
    sessions.abandoned('t1', url)
    assert.notEqual(sessions.open(tabKey, 't1', FILE).frameId, 0)
  }
  // 被新的跳转取代时，旧的那次也会报告失败，不能影响新的
  sessions.starting('t1', FILE)
  sessions.starting('t1', NEXT)
  sessions.abandoned('t1', FILE)
  const early = sessions.open(tabKey, 't1', NEXT)
  assert.equal(early.frameId, 0)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(early.token, 't1', NEXT)?.frameId, 0)
  assert.doesNotThrow(() => sessions.abandoned('none', NEXT))
})

test('a new page that changed its address before it was reported keeps its session', async () => {
  const { sessions, tabKey } = await setup()
  const NEXT = 'https://www.example.com/next', PUSHED = 'https://www.example.com/next/part'
  sessions.starting('t1', NEXT)
  const early = sessions.open(tabKey, 't1', NEXT)
  // pushState 之后的调用带着新地址
  assert.equal(sessions.check(early.token, 't1', PUSHED), early)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(early.token, 't1', PUSHED)?.frameId, 0)
  // 反过来，旧网页改成要去的地址也不算新网页
  const other = sessions.open(tabKey, 't1', NEXT + '/child')
  sessions.starting('t1', NEXT)
  sessions.check(other.token, 't1', NEXT)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(other.token, 't1', NEXT), undefined)
})

test('when one of two navigations to the same address fails, the other one stays', async () => {
  const { sessions, tabKey } = await setup()
  const NEXT = 'https://www.example.com/next'
  const old = sessions.open(tabKey, 't1', SITE)
  sessions.starting('t1', NEXT)
  sessions.starting('t1', NEXT)
  sessions.abandoned('t1', NEXT)
  const early = sessions.open(tabKey, 't1', NEXT)
  assert.equal(early.frameId, 0)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(early.token, 't1', NEXT)?.frameId, 0)
  assert.equal(sessions.check(old.token, 't1', SITE), undefined)
})

test('of two navigations to the same address the last one decides which sessions are new', async () => {
  const { sessions, tabKey } = await setup()
  const NEXT = 'https://www.example.com/next'
  sessions.starting('t1', NEXT)
  const first = sessions.open(tabKey, 't1', NEXT)
  sessions.starting('t1', NEXT)
  const second = sessions.open(tabKey, 't1', NEXT)
  sessions.navigated('t1', NEXT, false)
  assert.equal(sessions.check(first.token, 't1', NEXT), undefined)
  assert.equal(sessions.check(second.token, 't1', NEXT)?.frameId, 0)
})

test('only the last navigations are remembered', async () => {
  const { sessions, tabKey } = await setup()
  const at = i => 'https://www.example.com/' + i
  sessions.open(tabKey, 't1', SITE)
  for (let i = 0; i < 500; i++) sessions.starting('t1', at(i))
  assert.ok(sessions.webs.find(web => web.webId === 't1').pending.length <= 8)
  const early = sessions.open(tabKey, 't1', at(499))
  sessions.navigated('t1', at(499), false)
  assert.equal(sessions.check(early.token, 't1', at(499))?.frameId, 0)
})

test('a queue that is dropped lets everyone waiting for it go on', async () => {
  const { Mailbox } = await loadFile('Mailbox')
  for (const end of [box => { while (box.push(0, '', 'x'.repeat(4 * 1024 * 1024))); }, box => box.close()]) {
    const box = new Mailbox(() => 'n'.repeat(16), () => {})
    box.push(0, '', 'x'.repeat(3 * 1024 * 1024))
    let released = 0
    box.drained().then(() => { released++ })
    box.drained().then(() => { released++ })
    await Promise.resolve()
    assert.equal(released, 0)
    end(box)
    await new Promise(resolve => setImmediate(resolve))
    assert.equal(released, 2)
  }
})

test('a session gives its place only to a later one of the same extension, site and web view', async () => {
  const native = await setup({ reach: ALL })
  const { sessions, tabKey } = native
  const main = await native.frame('t1', SITE, tabKey)
  const elsewhere = sessions.open(tabKey, 't1', 'https://ads.example.net/')
  const mine = () => sessions.ofWeb('t1').find(one => one.frameId === 0)
  for (const replacement of ['none', '', 5, elsewhere.documentId, mine().documentId]) {
    assert.equal((await main.call('session.close', { replacement })).ok, false, String(replacement))
    assert.notEqual(mine(), undefined)
  }
  const old = mine(), next = sessions.open(tabKey, 't1', SITE)
  assert.notEqual(next.frameId, 0)
  await main.call('session.close', { replacement: next.documentId })
  assert.equal(sessions.check(old.token, 't1', SITE), undefined)
  assert.equal(sessions.check(next.token, 't1', SITE)?.frameId, 0)
})
