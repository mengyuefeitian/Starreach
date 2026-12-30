// 自带的微软翻译扩展：后台和内容脚本一起放进 vm 运行，之间的消息按 JSON 传一遍，联网和网页用假的。
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { createContext, runInContext } from 'node:vm'
import assert from 'node:assert/strict'
import test from 'node:test'

const main = new URL('../entry/src/main/', import.meta.url)
const read = path => readFileSync(new URL(path, main), 'utf8')
const load = name => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(read(`ets/model/extensions/${name}.ets`))))
const bundled = name => read(`resources/rawfile/extension/translator/${name}`)

const ID = 'bingbingbingbingbingbingbingbing'
const ENDPOINT = 'https://edge.microsoft.com/translate/translatetext?from=en&to=zh-Hans&isEnterpriseClient=false'
const NOTICE = '翻译时，网页上的文字会上传到微软（edge.microsoft.com）。无痕标签页默认不启用。'
const clone = value => value === undefined ? undefined : JSON.parse(JSON.stringify(value))
const settle = async () => { for (let i = 0; i < 60; i++) await new Promise(resolve => setImmediate(resolve)) }
const tag = async texts => texts.map(text => '译:' + text)
const zh = async texts => texts.map(() => '词')
const offline = async () => { throw new Error('offline') }
const words = count => Array.from({ length: count }, (_, i) => ['Word number ' + i])

// 一个网页文档和它里面的内容脚本。只实现用到的那部分 DOM
let documents = 0
function documentOf(entries, timers) {
  const observers = []
  const listeners = []
  let next = 0
  const makeNode = ([text, options = {}]) => ({
    nodeValue: text,
    isConnected: true,
    parentElement: {
      closest: selector => options.inside && selector.split(',').includes(options.inside) ? {} : null,
      getClientRects: () => options.hidden ? [] : [1]
    }
  })
  const nodes = entries.map(makeNode)
  const context = createContext({
    chrome: { runtime: { onMessage: { addListener: listener => listeners.push(listener) } } },
    setTimeout: (run, ms) => timers.push({ run, ms }),
    NodeFilter: { SHOW_TEXT: 4 },
    MutationObserver: class {
      constructor(callback) { this.callback = callback; this.disconnected = false; observers.push(this) }
      observe() {}
      disconnect() { this.disconnected = true }
    },
    document: { body: {}, createTreeWalker: () => (next = 0, { nextNode: () => nodes[next++] ?? null }) }
  })
  runInContext(bundled('content.js'), context)
  const touch = () => observers.forEach(observer => { if (!observer.disconnected) observer.callback([]) })
  return {
    id: 'doc' + ++documents,
    nodes, observers, listeners,
    texts: () => nodes.map(node => node.nodeValue),
    add(text, options) { nodes.push(makeNode([text, options])); touch() },
    touch
  }
}

async function harness(entries, translate = tag) {
  const timers = []
  const h = { clock: 1000, states: [], requests: [], messages: [], translate, active: true, closed: false }
  h.page = documentOf(entries, timers)
  let clicked
  const forged = []
  const activated = []
  const removed = []
  const send = (tabId, message, options) => {
    assert.equal(tabId, 7)
    assert.equal(options.frameId, 0)
    h.messages.push(clone(message))
    const at = h.page?.id === options.documentId ? h.page : undefined
    return new Promise((resolve, reject) => {
      // 网页没换，但这一条消息没有回来
      if (h.drop === message.type) {
        h.drop = undefined
        reject(new Error('timed out'))
        return
      }
      if (h.closed || at === undefined || at.listeners.length === 0) {
        reject(new Error('Could not establish connection.'))
        return
      }
      // 回复到达时网页已经换掉，与 Chrome 相同按失败处理
      const reply = value => at === h.page ? resolve(clone(value)) : reject(new Error('The message port closed.'))
      at.listeners[0](clone(message), {}, reply)
    })
  }
  const context = createContext({
    chrome: {
      action: {
        onClicked: { addListener: listener => { clicked = listener } },
        setTitle: async details => { assert.equal(details.tabId, 7); h.states.push(details.title) }
      },
      runtime: { onMessage: { addListener: listener => forged.push(listener) } },
      tabs: {
        onActivated: { addListener: listener => activated.push(listener) },
        onRemoved: { addListener: listener => removed.push(listener) },
        sendMessage: send,
        get: async tabId => {
          if (h.closed) throw new Error('No tab with id: ' + tabId)
          return { id: tabId, active: h.active }
        }
      }
    },
    fetch: async (url, init) => {
      const texts = JSON.parse(init.body)
      h.requests.push({ url, init, texts })
      const translated = await h.translate(texts)
      if (typeof translated === 'string') return { ok: true, status: 200, text: async () => translated }
      return { ok: true, status: 200, text: async () => JSON.stringify(translated.map(text => ({ translations: [{ text }] }))) }
    },
    AbortSignal,
    Date: { now: () => h.clock },
    setTimeout: (run, ms) => timers.push({ run, ms })
  })
  runInContext(bundled('background.js'), context)
  h.forged = forged
  h.pending = () => timers.length
  h.click = async (documentId = h.page.id) => { clicked({ id: 7, documentId }); await settle() }
  // 切走和切回这个标签页
  h.leave = () => { h.active = false }
  h.activated = async info => { activated.forEach(listener => listener(info)); await settle() }
  h.return = async () => { h.active = true; await h.activated({ tabId: 7 }) }
  h.close = async () => { h.closed = true; removed.forEach(listener => listener(7)); await settle() }
  // 过一个跟进周期
  h.tick = async (count = 1) => {
    for (let i = 0; i < count; i++) {
      h.clock += 1500
      for (const timer of timers.splice(0)) timer.run()
      await settle()
    }
  }
  h.sent = () => h.requests.flatMap(request => request.texts)
  h.state = () => h.states.at(-1)
  h.navigate = entries => { h.page = documentOf(entries, timers) }
  return h
}

test('the bundled manifest asks only for the Edge host and runs one script in the main frame', async () => {
  const { readManifest } = await load('Manifest')
  const { contentScripts } = await load('MatchPattern')
  const text = bundled('manifest.json')
  const manifest = JSON.parse(text)

  assert.equal(readManifest(text, '', 132).problem, '')
  assert.deepEqual(manifest.host_permissions, ['https://edge.microsoft.com/*'])
  assert.deepEqual(manifest.permissions ?? [], [])
  assert.equal(manifest.background.service_worker, 'background.js')
  assert.ok(manifest.action)
  const scripts = contentScripts(text)
  assert.equal(scripts.length, 1)
  assert.equal(scripts[0].allFrames, false)
  assert.equal(scripts[0].runAt, 'document_start')
  assert.equal(scripts[0].world, 'ISOLATED')
})

test('nothing is sent until the menu is clicked, and the page cannot make the background send anything', async () => {
  const h = await harness([['Alpha one']])
  await h.tick(3)

  assert.equal(h.requests.length, 0)
  // 网页能冒充页面脚本调用 runtime.sendMessage，后台不监听它
  assert.equal(h.forged.length, 0)
})

test('clicking translates the page and reports it', async () => {
  const h = await harness([['  Hello '], ['Bye']])
  await h.click()

  assert.deepEqual(h.states, ['translating', 'done'])
  assert.deepEqual(h.page.texts(), ['  译:Hello ', '译:Bye'])
  assert.equal(h.requests.length, 1)
  const [{ url, init }] = h.requests
  assert.equal(url, ENDPOINT)
  assert.equal(init.method, 'POST')
  assert.equal(init.credentials, 'omit')
  assert.equal(init.redirect, 'error')
  assert.deepEqual(clone(init.headers), { 'Content-Type': 'application/json' })
  assert.ok(init.signal instanceof AbortSignal)
})

test('collect sends visible English text and leaves code, forms and Chinese alone', async () => {
  const h = await harness([
    ['  Hello\n   world '],
    ['npm install', { inside: 'code' }],
    ['my draft', { inside: 'textarea' }],
    ['Brand', { inside: '[translate="no"]' }],
    ['Red', { inside: 'option:not([value])' }],
    ['hidden words', { hidden: true }],
    ['下载 App'],
    ['2026 — 12'],
    ['Sign in']
  ])
  await h.click()

  assert.deepEqual(h.sent(), ['Hello world', 'Sign in'])
})

test('batches respect both the item and the character limit', async () => {
  const many = await harness(words(250))
  await many.click()
  assert.deepEqual(many.requests.map(request => request.texts.length), [100, 100, 50])

  const big = await harness([['a'.repeat(3000)], ['b'.repeat(2000)], ['cc']])
  await big.click()
  assert.deepEqual(big.requests.map(request => request.texts.map(text => text.length)), [[3000, 2000], [2]])
})

test('clicking again shows the original, stops following and disconnects the observer', async () => {
  const h = await harness([['  Hello '], ['Bye']])
  await h.click()
  await h.click()

  assert.equal(h.state(), 'restored')
  assert.deepEqual(h.page.texts(), ['  Hello ', 'Bye'])
  assert.equal(h.page.observers[0].disconnected, true)
  h.page.add('Late words')
  await h.tick(3)
  assert.equal(h.requests.length, 1)
  assert.equal(h.pending(), 0)

  await h.click()
  assert.equal(h.state(), 'done')
  assert.deepEqual(h.page.texts(), ['  译:Hello ', '译:Bye', '译:Late words'])
})

test('apply and restore never overwrite text the page changed meanwhile', async () => {
  const h = await harness([['Loading'], ['Total']])
  h.translate = async texts => { h.page.nodes[0].nodeValue = 'Done'; return tag(texts) }
  await h.click()
  assert.deepEqual(h.page.texts(), ['Done', '译:Total'])

  h.page.nodes[1].nodeValue = '42'
  await h.click()
  assert.deepEqual(h.page.texts(), ['Done', '42'])
})

test('a page is reported done, partial, failed or empty', async () => {
  const done = await harness(words(250), zh)
  await done.click()
  assert.equal(done.state(), 'done')
  assert.ok(done.page.nodes.every(node => node.nodeValue === '词'))

  let calls = 0
  const partial = await harness(words(250), async texts => { if (++calls === 2) throw new Error('offline'); return zh(texts) })
  await partial.click()
  assert.equal(partial.state(), 'partial')

  const down = await harness(words(250), offline)
  await down.click()
  assert.equal(down.state(), 'failed')

  const chinese = await harness([['你好']])
  await chinese.click()
  assert.equal(chinese.state(), 'empty')
  assert.equal(chinese.requests.length, 0)
})

test('a response is used only when it answers every text', async () => {
  for (const body of [JSON.stringify([{ translations: [{ text: '首页' }] }]), '{"error":{}}', '<html>']) {
    const h = await harness([['Alpha one'], ['Beta two']], async () => body)
    await h.click()
    assert.equal(h.state(), 'failed', body)
    assert.deepEqual(h.page.texts(), ['Alpha one', 'Beta two'])
  }
})

test('a page over the size budget is reported as only partly translated', async () => {
  const h = await harness(Array.from({ length: 30 }, () => ['a'.repeat(4000)]), zh)
  await h.click()

  assert.equal(h.state(), 'truncated')
  assert.equal(h.page.nodes[0].nodeValue, '词')
  assert.equal(h.sent().length, 25)
})

test('an oversized visible block is reported instead of silently skipped', async () => {
  const big = 'word '.repeat(1600)
  const mixed = await harness([['Title'], [big]])
  await mixed.click()
  assert.equal(mixed.state(), 'truncated')

  const only = await harness([[big]])
  await only.click()
  assert.equal(only.state(), 'toolong')
  assert.equal(only.requests.length, 0)

  const hidden = await harness([['Title'], [big, { hidden: true }]])
  await hidden.click()
  assert.equal(hidden.state(), 'done')
})

test('nothing more is sent after a whole round of requests fails', async () => {
  const h = await harness(words(1000), offline)
  await h.click()

  assert.equal(h.state(), 'failed')
  assert.equal(h.requests.length, 3)
})

test('leaving the page stops the translation without reporting a result', async () => {
  const h = await harness(words(1000))
  h.translate = async texts => { h.navigate([['Other page']]); return tag(texts) }
  await h.click()

  assert.ok(h.requests.length <= 3)
  assert.deepEqual(h.states, ['translating'])
  assert.deepEqual(h.page.texts(), ['Other page'])
})

test('a page opened before the extension was enabled asks for a refresh', async () => {
  const h = await harness([['Alpha one']])
  h.page.listeners.length = 0
  await h.click()

  assert.deepEqual(h.states, ['unready'])
  assert.equal(h.requests.length, 0)
})

test('a second click while the first pass is running only says it is busy', async () => {
  const h = await harness([['Alpha one']])
  let finish
  h.translate = texts => new Promise(resolve => { finish = () => resolve(texts.map(text => '译:' + text)) })
  await h.click()
  await h.click()

  assert.equal(h.state(), 'busy')
  finish()
  await settle()
  assert.equal(h.state(), 'done')
  assert.equal(h.requests.length, 1)
})

test('text the page loads later is translated while the page stays translated', async () => {
  const h = await harness([['Alpha one'], ['Beta two']])
  await h.click()
  h.page.add('Gamma three')
  await h.tick()

  assert.deepEqual(h.requests[1].texts, ['Gamma three'])
  assert.equal(h.page.nodes[2].nodeValue, '译:Gamma three')
  assert.equal(h.states.length, 2)
})

test('following waits 1.5 seconds and a clean page is not collected again', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  await h.tick(3)

  assert.equal(h.messages.filter(message => message.type === 'collect').length, 1)
  assert.equal(h.requests.length, 1)
  assert.equal(h.page.observers.length, 1)
  assert.match(bundled('background.js'), /FOLLOW_MS = 1500/)
})

test('a node the page replaced is translated again and restores to the newest original', async () => {
  const h = await harness([['Loading']])
  await h.click()
  h.page.nodes[0].nodeValue = 'Done now'
  h.page.touch()
  await h.tick()
  assert.equal(h.page.nodes[0].nodeValue, '译:Done now')

  await h.click()
  assert.equal(h.page.nodes[0].nodeValue, 'Done now')
})

test('text that stays English after translation is not sent again', async () => {
  const h = await harness([['NYT']], async texts => texts)
  await h.click()
  h.page.touch()
  await h.tick(2)

  assert.equal(h.requests.length, 1)
})

test('showing the original while a follow request is in flight drops its translation', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  let finish
  h.translate = texts => new Promise(resolve => { finish = () => resolve(texts.map(text => '译:' + text)) })
  h.page.add('Late words')
  await h.tick()
  await h.click()
  finish()
  await settle()
  await h.tick(3)

  assert.equal(h.state(), 'restored')
  assert.deepEqual(h.page.texts(), ['Alpha one', 'Late words'])
  assert.equal(h.requests.length, 2)
})

test('three passes in a row where every request fails stop the loop', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  h.translate = offline
  h.page.add('Fresh line')
  await h.tick(10)

  assert.deepEqual(h.sent().slice(1), ['Fresh line', 'Fresh line', 'Fresh line'])
  assert.equal(h.pending(), 0)
})

test('the total character budget for a page is never exceeded and stops the loop', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  for (let i = 0; i < 150; i++) h.page.add('b'.repeat(3999))
  await h.tick(20)

  const total = h.sent().join('').length
  assert.ok(total <= 500000 && total > 495000, String(total))
  const sent = h.requests.length
  h.page.add('c'.repeat(4000))
  await h.tick(3)
  assert.equal(h.requests.length, sent)
})

test('switching away pauses following, and content added meanwhile is translated on return', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  h.leave()
  h.page.add('Late words')
  await h.tick(3)
  assert.equal(h.requests.length, 1)

  await h.return()
  await h.tick()
  assert.equal(h.page.nodes[1].nodeValue, '译:Late words')
})

test('a pass interrupted by switching away sends nothing more and resumes the rest on return', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  for (let i = 0; i < 1000; i++) h.page.add('Word number ' + i)
  h.translate = async texts => { h.leave(); return tag(texts) }
  await h.tick(4)
  // 只有已经发出的那一轮
  assert.ok(h.requests.length >= 2 && h.requests.length <= 4, String(h.requests.length))
  const before = h.requests.length

  await h.tick(3)
  assert.equal(h.requests.length, before)
  h.translate = tag
  await h.return()
  await h.tick(3)
  assert.ok(h.page.nodes.slice(1).every(node => node.nodeValue.startsWith('译:Word number ')))
})

test('closing the tab ends the follow loop', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  await h.close()
  await h.tick(3)

  assert.equal(h.pending(), 0)
})

test('a page script that answers in place of the content script cannot exceed the limits', async () => {
  const replies = [
    { truncated: false, texts: [[0, 'a'.repeat(5001)]] },
    { truncated: false, texts: Array.from({ length: 30 }, (_, i) => [i, 'a'.repeat(4000)]) },
    { truncated: false, texts: [[0, { toString: 'x' }]] },
    { truncated: false, texts: [['0', 'Hello']] },
    { truncated: false, texts: [[0, '']] },
    { truncated: false, texts: 'Hello' },
    { truncated: false }
  ]
  for (const forged of replies) {
    const h = await harness([['Alpha one']])
    h.page.listeners[0] = (message, sender, reply) => reply(message.type === 'hello' ?
      { token: 't', shown: false } : { token: 't', ...forged })
    await h.click()
    assert.equal(h.state(), 'error', JSON.stringify(forged).slice(0, 60))
    assert.equal(h.requests.length, 0)
  }
})

test('a forged answer that comes back at once does not make following spin', async () => {
  const h = await harness([['Alpha one']])
  h.page.listeners[0] = (message, sender, reply) => reply({ token: 't', shown: false, dirty: true,
    truncated: false, texts: message.type === 'collect' ? [[0, 'Again']] : [] })
  await h.click()
  assert.equal(h.requests.length, 1)

  await h.tick()
  assert.ok(h.requests.length <= 2, String(h.requests.length))
})

// ---- 自带扩展的登记、同意和保护 ----

const info = { name: '微软翻译', description: '', version: '1.0.0', icon: '', permissions: [],
  hosts: ['https://edge.microsoft.com/*', '<all_urls>'], minimumChrome: 0, hasPageScripts: true }

test('the bundled translator is listed, off and not in incognito until the user consents', async () => {
  const { addBuiltin, canRun, withConsent, withSwitch } = await load('Registry')
  const added = addBuiltin([], ID, info)

  assert.deepEqual(added, [{ id: ID, info, enabled: false, incognito: false, riskAccepted: false }])
  assert.equal(canRun(added[0]), false)
  assert.equal(canRun(withSwitch(added, ID, 'enabled', true)[0]), false)
  const consented = withConsent(added, ID)
  assert.equal(canRun(consented[0]), true)
  assert.equal(consented[0].incognito, false)
  // 随应用更新时保留用户的开关
  const updated = addBuiltin(withSwitch(consented, ID, 'enabled', false), ID, { ...info, version: '1.1' })
  assert.deepEqual([updated[0].info.version, updated[0].enabled, updated[0].riskAccepted], ['1.1', false, true])
})

const queueFixture = async (list) => {
  const { InstallQueue } = await load('InstallQueue')
  const { withSwitch, withConsent } = await load('Registry')
  const calls = []
  const state = { list, writes: 0 }
  const never = async (...args) => { calls.push(args); throw new Error('must not be called') }
  const queue = new InstallQueue({
    readable: () => state.list,
    write: next => { state.list = next; state.writes++; return true },
    withSwitch, withConsent, isBuiltin: id => id === ID,
    ready: async () => {}, prepare: never, finish: never, discard: never, remove: never,
    riskLines: next => next.hasPageScripts ? ['RISK'] : [], allAccess: () => [], addedAccess: () => []
  })
  const texts = []
  queue.attach({ changed: () => {}, notice: text => texts.push(text) })
  return { queue, state, calls, texts }
}
const off = () => [{ id: ID, info, enabled: false, incognito: false, riskAccepted: false }]

test('only consent turns the bundled translator on, in one write', async () => {
  const { queue, state } = await queueFixture(off())

  assert.equal(queue.setSwitch(ID, 'enabled', true), false)
  assert.equal(queue.setSwitch(ID, 'riskAccepted', true), false)
  assert.equal(state.writes, 0)

  assert.equal(queue.consent(ID), true)
  assert.equal(state.writes, 1)
  assert.deepEqual([state.list[0].enabled, state.list[0].riskAccepted, state.list[0].incognito], [true, true, false])
  // 停用可以直接做，再启用还要重新看告知
  assert.equal(queue.setSwitch(ID, 'enabled', false), true)
  assert.equal(queue.setSwitch(ID, 'enabled', true), false)
  assert.equal(state.list[0].enabled, false)
  assert.equal(queue.consent(ID), true)
  assert.equal(state.list[0].enabled, true)
})

test('disabling the bundled translator says nothing of its own, so the refresh hint is not replaced', async () => {
  const { queue, texts } = await queueFixture(off())
  queue.consent(ID)
  texts.length = 0

  queue.setSwitch(ID, 'enabled', false)

  assert.deepEqual(texts, [])
})

test('the bundled translator cannot be removed, updated or installed from the store', async () => {
  const { queue, calls, texts, state } = await queueFixture(off())
  await queue.remove(ID)
  await queue.start(ID)

  assert.equal(calls.length, 0)
  assert.equal(state.list.length, 1)
  assert.equal(queue.isBusy(ID), false)
  assert.equal(texts.length, 2)

  const { prepareInstall, finishInstall, BUILTIN_TRANSLATOR_ID } = await load('InstallFlow')
  assert.equal(BUILTIN_TRANSLATOR_ID, ID)
  assert.match(ID, /^[a-p]{32}$/)
  const touched = []
  const steps = { download: async () => { touched.push('download') }, commit: async () => { touched.push('commit'); return true },
    discard: async () => {} }
  assert.equal((await prepareInstall(ID, steps)).problem, 'id')
  assert.equal(await finishInstall(ID, { id: ID, stage: 'ready', folder: '/x', info, problem: '' }, steps), false)
  assert.deepEqual(touched, [])

  const installer = read('ets/model/extensions/ExtensionInstaller.ets')
  for (const method of ['download', 'commit', 'remove']) {
    const body = installer.slice(installer.indexOf(`async ${method}(`))
    assert.match(body.slice(0, body.indexOf('\n  }')), /BUILTIN_TRANSLATOR_ID/, method)
  }
})

test('the bundled files are copied from rawfile at start and listed without enabling them', () => {
  const installer = read('ets/model/extensions/ExtensionInstaller.ets')
  const shared = read('ets/model/extensions/SharedQueuePlatform.ets')

  assert.match(installer, /'extension\/translator\/' \+ name/)
  assert.match(installer, /addBuiltin\(/)
  assert.match(shared, /installBuiltin\(/)
  assert.match(shared, /isBuiltin: \(id: string\): boolean => id === BUILTIN_TRANSLATOR_ID/)
})

test('the card names the service, is verified and built in', async () => {
  const { cardFromInstalled } = await load('ExtensionCard')
  const card = cardFromInstalled(off()[0], '', undefined, true)

  assert.equal(card.developer, '星域提供，使用微软翻译服务')
  assert.equal(card.support, '已验证')
  assert.equal(card.builtin, true)
})

test('enabling shows exactly the upload notice, and the bundled one has no delete or update button', async () => {
  const { BUILTIN_TRANSLATOR_NOTICE } = await load('Builtin')
  const center = read('ets/components/extensions/ExtensionCenter.ets')
  const detail = read('ets/components/extensions/ExtensionDetail.ets')

  assert.equal(BUILTIN_TRANSLATOR_NOTICE, NOTICE)
  assert.match(center, /message: BUILTIN_TRANSLATOR_NOTICE/)
  assert.match(center, /queue\.consent\(id\)/)
  // 每次启用都要看，不因为以前同意过而跳过
  assert.match(center, /if \(id === BUILTIN_TRANSLATOR_ID && key === 'enabled' && value\) \{/)
  assert.match(center, /if \(item\.id !== BUILTIN_TRANSLATOR_ID\) \{\s*Row\(\{ space: 10 \}\) \{\s*Button\(this\.isBusy/)
  assert.match(detail, /if \(!this\.card\.builtin\) \{\s*Button\('删除'\)/)
})

test('each reported state has its own message and label', async () => {
  const { translationReport } = await load('Builtin')
  const table = {
    translating: ['正在翻译…', undefined], busy: ['正在翻译…', undefined], done: ['已翻译为中文', true],
    truncated: ['页面内容过长，部分内容未翻译', true], partial: ['部分内容翻译失败', true],
    failed: ['翻译失败，请稍后重试', undefined], empty: ['没有可翻译的英文内容', undefined],
    toolong: ['页面内容过长，无法翻译', undefined], restored: ['', false], unready: ['请刷新网页后再翻译', false],
    error: ['无法翻译此网页', undefined], loading: ['网页正在加载，请稍后再试', undefined]
  }
  for (const [state, [message, translated]] of Object.entries(table)) {
    assert.deepEqual(translationReport(state), { message, translated }, state)
  }
  for (const other of ['', 'constructor', 'toString', '<b>', 7, undefined]) {
    assert.equal(translationReport(other), undefined)
  }
})

test('only the extension pages can report, and only the bundled translator is listened to', async () => {
  const { allowed } = await load('Bridge')
  assert.equal(allowed('extension', 'action.setTitle'), true)
  assert.equal(allowed('page', 'action.setTitle'), false)

  const runtime = read('ets/model/extensions/ExtensionRuntimePlatform.ets')
  assert.match(runtime, /others\.set\('action\.setTitle'/)
  assert.match(runtime, /session\.extensionId !== BUILTIN_TRANSLATOR_ID \|\| session\.caller !== 'extension'/)
  assert.match(runtime, /'action\.onClicked'/)
})

test('debug builds drive the extension from the menu, release builds keep the built-in translation', () => {
  const browser = read('ets/components/Browser.ets')

  assert.match(browser, /if \(BuildProfile\.DEBUG\) \{\n\s+await this\.clickTranslator\(tab, page\);\n\s+return;\n\s+\}/)
  assert.match(browser, /const result = await translatePage\(run, requestTranslations, isCurrent, sent\)/)
  assert.equal(browser.match(/if \(this\.translationOffered\(\)\)/g).length, 2)
  assert.match(browser, /!BuildProfile\.DEBUG \|\|/)
})

test('the privacy policy says what is sent to Microsoft', () => {
  for (const path of ['../../../../docs/privacy-policy.md', '../../../../docs/privacy-policy.html', 'resources/rawfile/privacy-policy.md']) {
    const text = read(path)
    for (const host of ['edge.microsoft.com', 'microsoftedge.microsoft.com', 'store-images.s-microsoft.com']) {
      assert.ok(text.includes(host), path + ' ' + host)
    }
    assert.match(text, /网页上的文字(会)?(上传|发送)到微软/, path)
  }
  assert.match(read('ets/pages/Index.ets'), /CONSENT_REVISION = '2'/)
})

test('a lost message or a failing page script does not leave the tab busy', async () => {
  for (const type of ['collect', 'apply']) {
    const h = await harness([['Alpha one']])
    h.drop = type
    await h.click()
    assert.deepEqual(h.states, ['translating', 'error'], type)
    await h.click()
    assert.equal(h.state(), 'done', type)
    assert.deepEqual(h.page.texts(), ['译:Alpha one'], type)
  }

  const h = await harness([['Alpha one']])
  const parent = h.page.nodes[0].parentElement
  h.page.nodes[0].parentElement = { closest: () => { throw new Error('the page changed the DOM') } }
  await h.click()
  assert.deepEqual(h.states, ['translating', 'error'])
  h.page.nodes[0].parentElement = parent
  await h.click()
  assert.equal(h.state(), 'done')
})

test('a navigation between the click and the first message sends nothing from the new page', async () => {
  const h = await harness([['Alpha one']])
  const clickedPage = h.page.id
  h.navigate([['Private words']])
  await h.click(clickedPage)

  assert.equal(h.requests.length, 0)
  assert.deepEqual(h.page.texts(), ['Private words'])
})

test('a translated tab in the background gets no messages until it is shown again', async () => {
  const h = await harness([['Alpha one']])
  await h.click()
  h.leave()
  await h.tick()
  const before = h.messages.length
  h.page.add('Late words')
  await h.tick(5)
  assert.equal(h.messages.length, before)
  assert.equal(h.pending(), 0)

  await h.return()
  await h.tick()
  assert.equal(h.page.nodes[1].nodeValue, '译:Late words')
})

// Browser.ets 里与扩展翻译有关的方法，取出来单独运行
async function browser() {
  const source = read('ets/components/Browser.ets')
  const methods = source.slice(source.indexOf('  private translationOffered('),
    source.indexOf('  private async toggleTranslation('))
  const pageKey = source.match(/  private pageKey\(tab: BrowserTab\)[^]*?\n  }\n/)[0]
  const { translationReport } = await load('Builtin')
  const code = stripTypeScriptTypes(`class Shell {\n${pageKey}${methods}}`)
  const Shell = new Function('BuildProfile', 'translationReport', code + '\nreturn Shell')({ DEBUG: true }, translationReport)
  const shell = new Shell()
  const tab = { id: 1, navigationVersion: 1, attached: true, controller: {}, privateMode: false }
  const toasts = []
  const runtime = { runs: true, clicks: [], translates: () => runtime.runs,
    clickTranslator: async (...args) => { runtime.clicks.push(args); return true } }
  Object.assign(shell, { tabs: [tab], translatedPages: [], translatorPages: new Map(), extensionRuntime: runtime,
    selected: () => tab, toast: text => toasts.push(text) })
  return { shell, tab, toasts, runtime }
}

test('the menu says it is translating at once, and the click is tied to the clicked page', async () => {
  const { shell, tab, toasts, runtime } = await browser()
  const clicking = shell.clickTranslator(tab, '1:1')
  assert.deepEqual(toasts, ['正在翻译…'])
  await clicking
  const [, , isCurrent] = runtime.clicks[0]
  assert.equal(isCurrent(), true)
  tab.navigationVersion = 2
  assert.equal(isCurrent(), false)

  // 显示原文时不提示正在翻译
  shell.translatedPages = ['1:2']
  toasts.length = 0
  await shell.clickTranslator(tab, '1:2')
  assert.deepEqual(toasts, [])
})

test('switching the translator off tells translated pages how to get the original back', async () => {
  const { shell, tab, toasts, runtime } = await browser()
  await shell.clickTranslator(tab, '1:1')
  shell.showTranslation(1, 'done')
  toasts.length = 0
  shell.releaseTranslations()
  assert.deepEqual(toasts, [])

  runtime.runs = false
  shell.releaseTranslations()
  shell.releaseTranslations()
  assert.deepEqual(toasts, ['刷新网页可恢复原文'])
  assert.deepEqual(shell.translatedPages, [])

  // 已经显示原文、没翻成或换了页的不提示
  for (const state of ['restored', 'empty', 'failed']) {
    runtime.runs = true
    await shell.clickTranslator(tab, '1:1')
    shell.showTranslation(1, state)
    toasts.length = 0
    runtime.runs = false
    shell.releaseTranslations()
    assert.deepEqual(toasts, [], state)
  }
  runtime.runs = true
  await shell.clickTranslator(tab, '1:1')
  shell.showTranslation(1, 'done')
  tab.navigationVersion = 2
  runtime.runs = false
  toasts.length = 0
  shell.releaseTranslations()
  assert.deepEqual(toasts, [])
  assert.match(read('ets/components/Browser.ets'),
    /onRunnable = \(\): void => \{\s*this\.keeper\.soon\(\);\s*this\.releaseTranslations\(\);/)
})

test('following resumes after a visit to an incognito tab the extension cannot see', async () => {
  const { visibleTabs, tabEvents } = await load('TabEvents')
  const h = await harness([['Alpha one']])
  await h.click()
  // 与应用相同：每次标签变化都和上一次比较
  const access = { incognito: false, everything: false, hosts: [] }
  const states = active => [{ id: 7, incognito: false }, { id: 8, incognito: true }]
    .map(tab => ({ ...tab, active: tab.id === active, loading: false, url: '', title: '' }))
  let known = states(7)
  const select = async id => {
    const next = states(id)
    const events = tabEvents(visibleTabs(known, access, () => false), visibleTabs(next, access, () => false))
    known = next
    h.active = id === 7
    for (const event of events) if (event.name === 'tabs.onActivated') await h.activated(JSON.parse(event.data)[0])
  }

  await select(8)
  h.page.add('Late words')
  await h.tick(3)
  assert.equal(h.requests.length, 1)
  await select(7)
  await h.tick()
  assert.equal(h.page.nodes[1].nodeValue, '译:Late words')
})
