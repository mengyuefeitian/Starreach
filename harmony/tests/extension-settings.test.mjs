import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const load = name => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/extensions/' + name + '.ets'))))

const ID = 'amkbmndfnliijdhojkpoglbnaaahippg'
const OTHER = 'ifoakfbpdcdoeenechcleahebpibofpc'
const at = (path, id = ID) => `starreach-extension://${id}/${path}`
const settle = () => new Promise(resolve => setImmediate(resolve))

test('the settings page comes from options_ui, then options_page', async () => {
  const { optionsPage } = await load('Manifest')
  const of = manifest => optionsPage(JSON.stringify(manifest))
  assert.equal(of({ options_ui: { page: 'options.html', open_in_tab: true } }), 'options.html')
  assert.equal(of({ options_page: '/pages/options.html#general' }), 'pages/options.html#general')
  assert.equal(of({ options_ui: { page: './a.html' }, options_page: 'b.html' }), 'a.html')
  assert.equal(optionsPage('\uFEFF{"options_page":"a.html"}'), 'a.html')
})

test('a settings page outside the package is not one', async () => {
  const { optionsPage } = await load('Manifest')
  for (const page of ['https://evil.example/a.html', 'javascript:alert(1)', 'data:text/html,x', '//evil.example/a.html',
    at('a.html', OTHER), '', '/', 7, null, {}]) {
    assert.equal(optionsPage(JSON.stringify({ options_page: page })), '', String(page))
  }
  for (const text of ['', '{', '[]', '{}', '{"options_ui":"a.html"}']) {
    assert.equal(optionsPage(text), '', text)
  }
})

test('the settings view only ever loads its own extension', async () => {
  const { settingsNavigation } = await load('Resources')
  const address = at('options.html')
  const go = (url, opened = true) => settingsNavigation(url, address, ID, opened)
  assert.equal(go(address, false), 'load')
  assert.equal(go(address + '#advanced'), 'load')
  // 重新加载和本扩展的其他页面要重新声明才能打开
  assert.equal(go(address), 'reopen')
  assert.equal(go(at('about.html')), 'reopen')
  assert.equal(go(at('about.html'), false), 'reopen')
  assert.equal(go('https://immersivetranslate.com/docs'), 'tab')
  assert.equal(go('HTTP://example.com/', false), 'tab')
  for (const url of [at('options.html', OTHER), 'javascript:alert(1)', 'data:text/html,x', 'about:blank', 'file:///etc/hosts',
    'blob:' + at('x'), 'tel:10086', at('a.html?starreach-module=0123456789abcdef'), at('%2e%2e/a.html'), '']) {
    assert.equal(go(url), 'block', url)
  }
})

test('a document of another origin is refused even if the view did not intercept the navigation', async () => {
  const { isForeignDocument } = await load('Resources')
  assert.equal(isForeignDocument('document', 'https://example.com/', ID), true)
  assert.equal(isForeignDocument('document', at('a.html', OTHER), ID), true)
  assert.equal(isForeignDocument('document', at('options.html'), ID), false)
  // 页面里的图片、框架和请求不是跳转
  for (const destination of ['', 'image', 'iframe', 'script']) {
    assert.equal(isForeignDocument(destination, 'https://example.com/', ID), false, destination)
  }
})

async function holder() {
  const { SettingsHost } = await load('SettingsPage')
  const state = { runnable: [ID, OTHER], closed: [], builds: [], built: 0 }
  const host = new SettingsHost({
    isRunnable: id => state.runnable.includes(id),
    build: (id, url) => new Promise((resolve, reject) => state.builds.push({
      url, finish: () => resolve({ webId: 'options:' + ++state.built, id, address: url }), fail: () => reject(new Error('x'))
    })),
    close: webId => state.closed.push(webId)
  })
  let ended = 0
  const listener = () => { ended++ }
  const opened = async (id = ID) => {
    const made = host.open(id, at('options.html', id), listener)
    state.builds.at(-1).finish()
    return made
  }
  return { host, state, listener, opened, ended: () => ended }
}

test('one settings page is open at a time', async () => {
  const { host, state, opened, ended } = await holder()
  const first = await opened()
  assert.equal(host.has(first.webId), true)
  const second = await opened(OTHER)
  assert.deepEqual(state.closed, [first.webId])
  assert.equal(host.has(first.webId), false)
  assert.equal(host.has(second.webId), true)
  assert.equal(ended(), 0)
})

test('disabling, updating or removing the extension destroys its settings page', async () => {
  for (const act of [host => host.stop(ID), (host, state) => { state.runnable = []; host.sync() }, host => host.shutdown()]) {
    const { host, state, opened, ended } = await holder()
    const page = await opened()
    host.stop(OTHER)
    host.sync()
    assert.equal(host.has(page.webId), true)
    act(host, state)
    assert.deepEqual(state.closed, [page.webId])
    assert.equal(host.has(page.webId), false)
    assert.equal(ended(), 1)
  }
})

test('a page that finishes building after it was closed or disabled is thrown away', async () => {
  for (const act of [(host, state, listener) => host.close(listener), host => host.stop(ID),
    (host, state) => { state.runnable = [] }]) {
    const { host, state, listener } = await holder()
    const made = host.open(ID, at('options.html'), listener)
    act(host, state, listener)
    state.builds[0].finish()
    assert.equal(await made, undefined)
    assert.deepEqual(state.closed, ['options:1'])
    assert.equal(host.has('options:1'), false)
  }
})

test('a disabled extension, or a page that cannot be built, opens nothing', async () => {
  const { host, state, listener } = await holder()
  state.runnable = []
  assert.equal(await host.open(ID, at('options.html'), listener), undefined)
  assert.equal(state.builds.length, 0)
  state.runnable = [ID]
  const made = host.open(ID, at('options.html'), listener)
  state.builds[0].fail()
  assert.equal(await made, undefined)
})

test('only the current page can be ended by its web view', async () => {
  const { host, state, listener, opened, ended } = await holder()
  const first = await opened()
  const second = await opened()
  assert.equal(host.end(first.webId), false)
  assert.equal(host.end('background:1'), false)
  // 别的界面的关闭不能关掉这一页
  host.close(() => {})
  assert.equal(host.has(second.webId), true)
  assert.equal(host.end(second.webId), true)
  assert.equal(ended(), 1)
  assert.deepEqual(state.closed, [first.webId, second.webId])
})

test('the runtime closes the settings page with the extension, and builds it like other extension pages', () => {
  const runtime = source('model/extensions/ExtensionRuntimePlatform.ets')
  assert.match(runtime, /hold\(id: string\): void \{[^}]*this\.settings\.stop\(id\)/s)
  assert.match(runtime, /private leave\(\): void \{[^}]*this\.settings\.shutdown\(\)/s)
  assert.match(runtime, /changed\(\): void \{\n    const list[\s\S]*?this\.settings\.sync\(\);[\s\S]*?this\.tabs\.refresh\(\)/)
  assert.match(runtime, /kind === 'options' \? '' : kind/)
  assert.match(runtime, /deleteJavaScriptRegister\(EXTENSION_BRIDGE\)/)
  // 网页和扩展脚本都打不开它
  assert.doesNotMatch(source('model/extensions/TabViewsPlatform.ets'), /openSettings/)
  assert.doesNotMatch(source('model/extensions/NativeHandlers.ets'), /openSettings/)
})

test('the settings view keeps navigation inside the extension and is destroyed with the component', () => {
  const view = source('components/extensions/ExtensionSettings.ets')
  assert.match(view, /\.onLoadIntercept\(/)
  assert.match(view, /settingsNavigation\(/)
  assert.match(view, /isForeignDocument\(/)
  assert.match(view, /\.allowWindowOpenMethod\(false\)/)
  assert.match(view, /\.geolocationAccess\(false\)/)
  assert.match(view, /event\.request\.deny\(\)/)
  assert.match(view, /aboutToDisappear\(\): void \{[^}]*closeSettings\(this\.ended\)/s)
  assert.match(view, /runtime\?\.tabs\.create\(this\.extensionId, url, true\)/)
})

test('the button needs a runnable extension with a settings page, and back closes the page first', () => {
  const detail = source('components/extensions/ExtensionDetail.ets')
  assert.match(detail, /if \(this\.hasSettings\) \{\s*Button\('扩展设置'\)/)
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /canRun\(item\)[\s\S]{0,80}settingsAddress\(/)
  assert.match(center, /aboutToAppear\(\): void \{[^}]*this\.settingsOpen = false/s)
  const browser = source('components/Browser.ets')
  const first = browser.indexOf("this.screen === 'extensions' && this.extensionSettingsOpen")
  assert.ok(first > 0 && first < browser.indexOf("this.screen === 'extensions' && this.extensionDetailOpen"))
})

test('a reopen that overtakes another keeps the newer page and reports nothing', async () => {
  const { host, state, listener, ended } = await holder()
  const first = host.open(ID, at('options.html'), listener)
  const second = host.open(ID, at('options.html'), listener)
  state.builds[0].finish()
  state.builds[1].finish()
  assert.equal(await first, undefined)
  const page = await second
  assert.equal(host.has(page.webId), true)
  assert.equal(ended(), 0)
})

test('the component ignores an overtaken open, and closes a page that arrives after it left', () => {
  const view = source('components/extensions/ExtensionSettings.ets')
  assert.match(view, /const turn = \+\+this\.turn;\s*const page = await runtime\.openSettings/)
  assert.match(view, /if \(this\.runtime !== runtime\) \{\s*runtime\.closeSettings\(this\.ended\);\s*return;/)
  assert.match(view, /if \(turn !== this\.turn\) \{\s*return;\s*\}\s*if \(page === undefined\)/)
})
