import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const model = async path => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(path))))
const compat = () => model('model/BrowserCompatibility.ets')

test('a pasted address is reduced to its exact host and junk is rejected', async () => {
  const { normalizeHost } = await compat()
  assert.equal(normalizeHost(' https://user@AppGallery.Huawei.com:443/link/x?a=1#b '), 'appgallery.huawei.com')
  assert.equal(normalizeHost('m.example.com.'), 'm.example.com')
  assert.equal(normalizeHost('localhost:8080'), 'localhost')
  assert.equal(normalizeHost('192.168.1.1/a'), '192.168.1.1')
  for (const bad of ['', '   ', 'a b.com', '*.a.com', 'a..com', '-a.com', 'file:///x', 'about:blank', '中文.com']) {
    assert.equal(normalizeHost(bad), '', bad)
  }
})

test('bindings replace per host, unbind, and follow a deleted custom UA without mutation', async () => {
  const { bindHostUserAgent, unbindHost, unbindUserAgent, parseHostUserAgents } = await compat()
  const one = bindHostUserAgent([], 'a.com', 'custom', 'X/1')
  const two = bindHostUserAgent(one, 'https://m.a.com/x', 'chrome', 'ignored')
  assert.deepEqual(two, [{ host: 'a.com', profile: 'custom', ua: 'X/1' }, { host: 'm.a.com', profile: 'chrome', ua: '' }])
  assert.equal(one.length, 1)
  assert.deepEqual(bindHostUserAgent(two, 'a.com', 'system', '')[0], { host: 'a.com', profile: 'system', ua: '' })
  assert.equal(bindHostUserAgent(two, 'bad host', 'edge', ''), two)
  assert.equal(bindHostUserAgent(two, 'b.com', 'custom', ''), two)
  assert.deepEqual(unbindHost(two, 'a.com').map(item => item.host), ['m.a.com'])
  assert.deepEqual(unbindUserAgent(two, 'X/1').map(item => item.host), ['m.a.com'])
  assert.deepEqual(parseHostUserAgents(JSON.stringify(two)), two)
  assert.deepEqual(parseHostUserAgents('[null,{"host":"b.com","profile":"nope","ua":""}]'), [])
  assert.deepEqual(parseHostUserAgents('broken'), [])
})

test('bindings resolve to one host list per UA and stale lists are cleared first', async () => {
  const { bindHostUserAgent, hostUserAgentUpdates } = await compat()
  const native = 'Mozilla/5.0 Chrome/132.0 ArkWeb/6'
  let before = bindHostUserAgent([], 'a.com', 'custom', 'X/1')
  before = bindHostUserAgent(before, 'b.com', 'custom', 'X/1')
  assert.deepEqual(hostUserAgentUpdates([], before, native), [{ ua: 'X/1', hosts: ['a.com', 'b.com'] }])
  const after = bindHostUserAgent(bindHostUserAgent(before, 'a.com', 'system', ''), 'b.com', 'system', '')
  assert.deepEqual(hostUserAgentUpdates(before, after, native),
    [{ ua: 'X/1', hosts: [] }, { ua: native, hosts: ['a.com', 'b.com'] }])
})

test('bindings are applied before the session loads and reachable from the UA popup', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /setUserAgentForHosts\(item\.ua, item\.hosts\)/)
  assert.ok(browser.indexOf('this.restoreHostUserAgents()') < browser.indexOf('this.restoreSession()'))
  assert.match(browser, /screen === 'web'\) \{\s*this\.settingsPopupChoice\('为此网站设置 UA'/)
  assert.match(browser.split('  private removeCustomUa(')[1].slice(0, 800), /unbindUserAgent/)
  assert.match(source('components/HostUserAgentEditor.ets'), /同一域名会覆盖/)
})

test('on a web page only that site is set; saving closes; typing a domain is only offered from settings', () => {
  const editor = source('components/HostUserAgentEditor.ets')
  assert.match(editor, /Button\('保存'\)/)
  assert.doesNotMatch(editor, /保存绑定/)
  assert.match(editor, /if \(this\.siteHost\) \{[\s\S]*\} else \{[\s\S]*TextInput\(/)
  assert.match(editor, /if \(this\.bound\) \{\s*Button\('解除绑定'\)/)
  assert.equal(editor.match(/TextInput\(/g).length, 1)
  const bind = editor.split('  private bind(): void {')[1].split('  build() {')[0]
  assert.match(bind, /this\.onClose\(\)/)
  assert.match(source('components/Browser.ets'), /siteHost: this\.screen === 'web' \? normalizeHost\(this\.selected\(\)\.address\) : ''/)
})

test('a web page whose host cannot be bound never opens the all-domains editor', () => {
  const open = source('components/Browser.ets').split('private openUaDialog(')[1].split('private inUaEditor')[0]
  assert.match(open, /byHost && this\.screen === 'web' && !normalizeHost\(this\.selected\(\)\.address\)/)
  assert.match(open, /此网站暂不支持单独设置 UA[\s\S]*return;/)
})

test('a failed save names the real reason', async () => {
  const { hostBindingProblem, bindHostUserAgent } = await compat()
  let full = []
  for (let i = 0; i < 200; i++) full = bindHostUserAgent(full, `h${i}.com`, 'chrome', '')
  assert.match(hostBindingProblem([], 'bad host'), /请输入一个域名/)
  assert.match(hostBindingProblem(full, 'new.com'), /最多绑定 200 个域名/)
  assert.equal(hostBindingProblem(full, 'h0.com'), '当前无法保存')
  assert.equal(hostBindingProblem([], 'a.com'), '当前无法保存')
  assert.match(source('components/HostUserAgentEditor.ets'), /hostBindingProblem\(this\.bindings, this\.siteHost \|\| this\.host\)/)
})

test('one malformed stored entry does not discard the other bindings', async () => {
  const { parseHostUserAgents } = await compat()
  const good = { host: 'a.com', profile: 'chrome', ua: '' }
  const raw = JSON.stringify([good, { host: 5, profile: 'chrome', ua: '' }, { host: 'b.com', profile: 'custom', ua: 7 }, null])
  assert.deepEqual(parseHostUserAgents(raw), [good])
})

const STORE = 'microsoftedge.microsoft.com'
const NATIVE = 'Mozilla/5.0 (Phone; OpenHarmony 6.0) ArkWeb/6.0 Chrome/132.0.0.0 Mobile'

test('the store host is added with the default UA unless the user bound it', async () => {
  const { withDefaultHost, bindHostUserAgent } = await compat()
  assert.deepEqual(withDefaultHost([], STORE), [{ host: STORE, profile: 'system', ua: '' }])
  const own = bindHostUserAgent([], STORE, 'chrome', '')
  assert.equal(withDefaultHost(own, STORE), own)
  const full = Array.from({ length: 200 }, (_, index) => ({ host: `h${index}.example.com`, profile: 'edge', ua: '' }))
  assert.equal(withDefaultHost(full, STORE).length, 201)
  assert.equal(full.length, 200)
})

test('other default-UA bindings keep the store host when added or removed', async () => {
  const { withDefaultHost, bindHostUserAgent, hostUserAgentUpdates } = await compat()
  const one = bindHostUserAgent([], 'bank.example.com', 'system', '')
  for (const [previous, next] of [[[], one], [one, []]]) {
    const updates = hostUserAgentUpdates(withDefaultHost(previous, STORE), withDefaultHost(next, STORE), NATIVE)
    assert.ok(updates.find(update => update.ua === NATIVE).hosts.includes(STORE))
  }
})

test('debug builds pin the store to the default UA without saving it as a binding', () => {
  const browser = source('components/Browser.ets')
  const apply = browser.split('private applyHostUserAgents(')[1].split('\n  }')[0]
  assert.match(apply, /BuildProfile\.DEBUG \? withDefaultHost\(previous, STORE_HOST\) : previous/)
  assert.match(apply, /BuildProfile\.DEBUG \? withDefaultHost\(next, STORE_HOST\) : next/)
  assert.equal(browser.match(/withDefaultHost\(/g).length, 2)
  // 用户一个网站都没绑定时也要下发
  const restore = browser.split('private restoreHostUserAgents(')[1].split('\n  }')[0]
  assert.match(restore, /if \(!this\.applyHostUserAgents\(\[\], list\) && list\.length > 0\)/)
  assert.match(source('model/extensions/StoreSource.ets'), /export const STORE_HOST: string = 'microsoftedge\.microsoft\.com'/)
})
