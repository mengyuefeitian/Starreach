import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import vm from 'node:vm'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = name => readFileSync(new URL(name, ets), 'utf8')
const load = async () => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source('model/TabDiscard.ets'))))

// 编号越小越久没用
const page = (id, extra = {}) => ({ id, lastUsedAt: id * 10, isLive: true, version: 'v' + id, openerId: 0, hasUnsaved: false, isPosted: false,
  isPlaying: false, isDownloading: false, hasPrompt: false, ...extra })
const pages = (count, extra = {}) => Array.from({ length: count }, (_, i) => page(i + 1, extra[i + 1]))
const order = async (tabs, active, limit = 2) => (await load()).discardable(tabs, active, limit)

test('nothing is discarded within the limit, and the least recently used pages go first beyond it', async () => {
  assert.deepEqual(await order(pages(10), 10, 10), [])
  assert.deepEqual(await order(pages(4), 4, 4), [])
  assert.deepEqual(await order(pages(4), 4, 3), [1, 2, 3])
  const mixed = [page(1, { lastUsedAt: 50 }), page(2, { lastUsedAt: 30 }), page(3, { lastUsedAt: 40 }), page(4, { lastUsedAt: 60 })]
  assert.deepEqual(await order(mixed, 4), [2, 3, 1])
})

test('tabs without a page of their own do not count', async () => {
  assert.deepEqual(await order([page(1, { isLive: false }), page(2, { isLive: false }), page(3), page(4)], 4), [])
})

test('the current tab stays, even when it was used before the others', async () => {
  assert.deepEqual(await order(pages(3), 1), [2, 3])
})

for (const [name, extra] of [
  ['a page that is playing', { isPlaying: true }],
  ['a page that is downloading', { isDownloading: true }],
  ['a page with input that was not sent, or with a chosen file', { hasUnsaved: true }],
  ['a page that came from a POST request', { isPosted: true }],
  ['a page with a pending prompt', { hasPrompt: true }]
]) {
  test(name + ' stays', async () => {
    assert.deepEqual(await order(pages(4, { 1: extra }), 4), [2, 3])
  })
}

test('a page opened by window.open and the page that opened it both stay, until one of them is closed', async () => {
  const opened = page(2, { openerId: 1 })
  assert.deepEqual(await order([page(1), opened, page(3), page(4)], 4), [3])
  // 打开它的标签页已经关闭
  assert.deepEqual(await order([opened, page(3), page(4)], 4), [2, 3])
  // 打开它的标签页还没有恢复，网页之间已经没有联系
  assert.deepEqual(await order([page(1, { isLive: false }), opened, page(3), page(4)], 4), [2, 3])
})

test('the limit is exceeded when no page may go', async () => {
  assert.deepEqual(await order(pages(20).map(tab => ({ ...tab, hasUnsaved: true })), 20), [])
})

// ---- 过程 ----
const keeper = async (tabs, { active = tabs.length, limit = 2, ask = async () => true, isOn = () => true } = {}) => {
  const { TabKeeper } = await load()
  const made = { tabs, active, asked: [], gone: [], timers: [] }
  made.keeper = new TabKeeper({
    limit, isOn, tabs: () => made.tabs, active: () => made.active,
    isIdle: id => { made.asked.push(id); return ask(id, made) },
    discard: id => { made.gone.push(id); made.tabs = made.tabs.map(tab => tab.id === id ? { ...tab, isLive: false } : tab) },
    later: (run, ms) => { made.timers.push(ms); const timer = setTimeout(run, ms > 100 ? 20 : 0); return () => clearTimeout(timer) }
  })
  return made
}

test('only as many pages go as needed', async () => {
  const made = await keeper(pages(5))
  await made.keeper.check()
  assert.deepEqual([made.asked, made.gone], [[1, 2, 3], [1, 2, 3]])
  await made.keeper.check()
  assert.deepEqual(made.gone, [1, 2, 3])
})

test('nothing happens while no extension is on', async () => {
  const made = await keeper(pages(5), { isOn: () => false })
  await made.keeper.check()
  assert.deepEqual([made.asked, made.gone], [[], []])
})

test('a page that says no, fails or does not answer stays and the next one goes', async () => {
  const made = await keeper(pages(6), { limit: 5, ask: id => id === 1 ? Promise.resolve(false) : id === 2 ? Promise.reject(new Error()) :
    id === 3 ? new Promise(() => {}) : Promise.resolve(true) })
  await made.keeper.check()
  assert.deepEqual([made.asked, made.gone], [[1, 2, 3, 4], [4]])
})

test('what happens while a page is asked counts', async () => {
  const changes = [
    made => { made.active = 1 },
    made => { made.tabs = made.tabs.filter(tab => tab.id !== 1) },
    made => { made.tabs = made.tabs.map(tab => tab.id === 1 ? { ...tab, hasUnsaved: true } : tab) },
    // 换了网页，回答说的是上一个
    made => { made.tabs = made.tabs.map(tab => tab.id === 1 ? { ...tab, version: 'other' } : tab) }
  ]
  for (const change of changes) {
    const made = await keeper(pages(4), { limit: 3, ask: async (id, state) => { if (id === 1) change(state); return true } })
    await made.keeper.check()
    assert.equal(made.gone.includes(1), false, String(change))
  }
})

test('checks do not run side by side, and one asked for meanwhile runs afterwards', async () => {
  let release
  const made = await keeper(pages(3), { ask: () => new Promise(resolve => { release = resolve }) })
  const first = made.keeper.check()
  made.tabs = [...made.tabs, page(4)]
  made.active = 4
  const second = made.keeper.check()
  assert.deepEqual(made.asked, [1])
  release(true)
  await new Promise(resolve => setTimeout(resolve))
  release(true)
  await Promise.all([first, second])
  assert.deepEqual(made.gone, [1, 2])
})

test('switching quickly asks for one check after a pause', async () => {
  const made = await keeper(pages(4))
  made.keeper.soon()
  made.keeper.soon()
  made.keeper.soon()
  await new Promise(resolve => setTimeout(resolve, 80))
  assert.deepEqual(made.gone, [1, 2])
  assert.deepEqual(made.asked, [1, 2])
})

// ---- 网页里的脚本 ----
const watched = async () => {
  const { INPUT_BRIDGE, INPUT_WATCH } = await load()
  const page = vm.createContext({ calls: [], listeners: [] })
  vm.runInContext(`var window = globalThis; window.${INPUT_BRIDGE} = { edited(...given) { calls.push(given) } }
    window.addEventListener = (name, run, capture) => listeners.push({ name, run, capture });
    ${INPUT_WATCH}`, page)
  return { page, fire: (name, isTrusted = true) => page.listeners.filter(item => item.name === name).forEach(item => item.run({ isTrusted })) }
}

test('the first thing the user types, picks, pastes or drops is reported, once', async () => {
  for (const name of ['input', 'change', 'paste', 'drop']) {
    const { page, fire } = await watched()
    fire(name)
    fire(name)
    fire('input')
    assert.deepEqual(JSON.parse(JSON.stringify(page.calls)), [[]], name)
    assert.ok(page.listeners.every(item => item.capture === true))
  }
})

test('changes made by the page itself are not input', async () => {
  const { page, fire } = await watched()
  fire('input', false)
  assert.equal(page.calls.length, 0)
  fire('input')
  assert.equal(page.calls.length, 1)
})

test('the script does nothing without its bridge', async () => {
  const { INPUT_WATCH } = await load()
  const page = vm.createContext({})
  vm.runInContext('var window = globalThis;' + INPUT_WATCH, page)
})

// ---- 接到界面上 ----
const flat = name => source(name).replace(/\s+/g, ' ')

test('each fact about a page is recorded where it happens', () => {
  const pane = flat('components/WebPane.ets'), browser = flat('components/Browser.ets')
  assert.match(pane, /new InputBridge\(\(\): void => \{ this\.tab\.hasUnsaved = true; \}\)/)
  assert.match(pane, /this\.isPosting = request\.getRequestMethod\(\) === 'POST'/)
  // 只在换了网页时重新开始
  assert.match(pane, /if \(event\.isMainFrame && !event\.isSameDocument\) \{ [^}]*this\.tab\.isPosted = this\.isPosting;[^}]*this\.tab\.hasUnsaved = !this\.javaScriptEnabled \|\| !this\.navigationJavaScript; \}/)
  assert.match(pane, /onAudioStateChanged\([^{]*\{ this\.tab\.isAudible = event\.playing; \}/)
  assert.match(browser, /tab\.pendingWindow = true; tab\.openerId = source\.id;/)
  assert.match(browser, /this\.downloadTabs\.set\(record\.id, tab\.id\); item\.start/)
  assert.match(browser, /if \(record\.status !== 'active'\) \{ this\.downloadTabs\.delete\(record\.id\); \}/)
  assert.match(browser, /onPending: tabId => \{ this\.passwordTab = tabId; \}/)
  assert.match(browser, /finally \{ this\.sitePermissionPending = false; this\.askingTab = 0; \}/)
  // 填入密码、允许录音录像
  assert.match(browser, /tab\.hasUnsaved = true; return tab\.controller\.runJavaScript\(script\)/)
  assert.match(browser, /tab\.hasUnsaved = tab\.hasUnsaved \|\| permitted\.includes\('camera'\) \|\| permitted\.includes\('microphone'\)/)
})

test('a discarded tab keeps its place and never writes its history to a file', () => {
  const browser = source('components/Browser.ets')
  const discard = browser.split('  private discard(id: number): void {')[1].split('\n  }')[0]
  assert.doesNotMatch(discard, /this\.tabs = |closeTab|releaseTabPreview|tab\.(id|address|title|preview) = /)
  assert.match(discard, /tab\.source = '';/)
  assert.match(discard, /tab\.progress = 100;/)
  assert.match(discard, /tab\.controller = new webview\.WebviewController\(\);\s*tab\.rendererVersion\+\+;/)
  for (const name of ['model/TabSession.ets', 'model/BrowserImages.ets']) assert.doesNotMatch(source(name), /savedState/)
})

test('the limit works only with an extension that is on, in debug builds', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /isOn: \(\): boolean => this\.extensionRuntime\?\.isOn\(\) === true/)
  assert.equal(browser.match(/this\.extensionRuntime = /g).length, 1)
  assert.match(browser, /if \(BuildProfile\.DEBUG\) \{[^}]*\{[^}]*\}[^}]*this\.extensionRuntime = extensionRuntime\(/)
  const pane = flat('components/WebPane.ets')
  assert.match(pane, /extensionScripts: ScriptItem\[\] = BuildProfile\.DEBUG \? INPUT_SCRIPTS : \[\]/)
  assert.match(pane, /if \(BuildProfile\.DEBUG\) \{ this\.watchInput\(\); \} this\.restore\(\);/)
})
