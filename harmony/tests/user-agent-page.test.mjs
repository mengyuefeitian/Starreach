import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const compat = () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/BrowserCompatibility.ets'))))

test('a custom UA is edited in place and a clash or junk leaves the list alone', async () => {
  const { editUserAgent } = await compat()
  const list = [{ title: 'A', ua: 'A/1' }, { title: 'B', ua: 'B/1' }]
  assert.deepEqual(editUserAgent(list, 'A/1', '新名', 'A/2'), [{ title: '新名', ua: 'A/2' }, list[1]])
  assert.deepEqual(editUserAgent(list, 'A/1', '  ', 'A/1'), list)
  assert.equal(editUserAgent(list, 'A/1', 'x', 'B/1'), list)
  assert.equal(editUserAgent(list, 'A/1', 'x', '中文'), list)
  assert.equal(editUserAgent(list, 'missing', 'x', 'C/1'), list)
  assert.equal(list[0].ua, 'A/1')
})

test('sites bound to an edited custom UA follow it', async () => {
  const { rebindUserAgent } = await compat()
  const list = [{ host: 'a.com', profile: 'custom', ua: 'A/1' }, { host: 'b.com', profile: 'chrome', ua: '' }]
  assert.deepEqual(rebindUserAgent(list, 'A/1', 'A/2'), [{ host: 'a.com', profile: 'custom', ua: 'A/2' }, list[1]])
  assert.equal(list[0].ua, 'A/1')
})

test('editing a site binding can rename the domain without leaving the old one', async () => {
  const { replaceHostBinding } = await compat()
  const list = [{ host: 'a.com', profile: 'chrome', ua: '' }, { host: 'b.com', profile: 'edge', ua: '' }]
  assert.deepEqual(replaceHostBinding(list, 'a.com', 'c.com', 'edge', ''),
    [{ host: 'c.com', profile: 'edge', ua: '' }, list[1]])
  assert.deepEqual(replaceHostBinding(list, 'a.com', 'b.com', 'system', ''), [{ host: 'b.com', profile: 'system', ua: '' }])
  assert.equal(replaceHostBinding(list, 'a.com', 'bad host', 'edge', ''), list)
})

test('settings opens a second-level page built from the app\'s existing controls', () => {
  const browser = source('components/Browser.ets')
  const row = browser.split("label: '浏览器 UA',")[1].split('}.')[0]
  assert.match(row, /this\.choose\('userAgentSettings'\)/)
  assert.match(browser, /this\.screen === 'userAgentSettings'\) \{\s*this\.userAgentPage\(\)/)
  assert.match(browser, /settingsPopupChoice\('管理 UA'/)
  // 默认 UA 和主题、搜索引擎一样：一行加下拉菜单，不在页面上平铺
  const page = browser.split('  userAgentPage() {')[1].split('  @Builder')[0]
  assert.match(page, /PreferenceChoice\(\{ label: '默认 UA'/)
  assert.match(page, /bindPopup\(this\.settingsPopupVisible\('uaDefault'\), this\.settingsPopupOptions\('uaDefault'\)\)/)
  const lists = source('components/UserAgentManager.ets')
  assert.match(lists, /VaultRow\(\{/)
  assert.doesNotMatch(lists, /默认 UA'/)
  for (const text of ['自定义 UA', '网站 UA', "Button('添加')", 'onEditCustom', 'onRemoveSite']) {
    assert.ok(lists.includes(text), text)
  }
  assert.doesNotMatch(source('components/HostUserAgentEditor.ets'), /Select\(/)
})

test('a failed custom UA edit leaves the default and the site bindings as they were', () => {
  const body = source('components/Browser.ets').split('private saveCustomUa(')[1].split('private removeCustomUa(')[0]
  // 先改绑定，默认 UA 失败时把绑定改回去
  assert.ok(body.indexOf('saveHostUserAgents(bindings)') < body.indexOf("selectUserAgent('custom', ua)"))
  assert.match(body, /selectUserAgent\('custom', ua\)\) \{\s*if \(rebound\) \{\s*this\.saveHostUserAgents\(before\);/)
})

test('UA rows no longer use the keyboard globe', () => {
  const browser = source('components/Browser.ets')
  const page = browser.split('  userAgentPage() {')[1].split('  @Builder')[0]
  const row = browser.split("label: '浏览器 UA',")[1].split('onTap')[0]
  for (const text of [page, row, source('components/UserAgentManager.ets')]) {
    assert.doesNotMatch(text, /globe_and_keyboard/)
    assert.match(text, /sys\.symbol\.code'/)
  }
})

test('a site UA row shows that site icon, kept apart from the history icon cache', () => {
  assert.match(source('model/BrowserImages.ets'), /'icon-host-' \+/)
  const browser = source('components/Browser.ets')
  // 访问到已绑定网站时记下图标，无痕标签不落盘
  const favicon = browser.split('private saveFavicon(')[1].split('private pruneHistoryIcons(')[0]
  assert.match(favicon, /if \(!tab\.privateMode\) \{\s*this\.hostUaList\.filter/)
  // 清历史之前、保存绑定之后都把已有图标留下来；解除绑定时删掉
  const prune = browser.split('private pruneHistoryIcons(')[1].split('private cachedFavicon(')[0]
  assert.match(prune, /this\.adoptHostIcons\(\)/)
  const save = browser.split('private saveHostUserAgents(')[1].split('private bindHost(')[0]
  assert.match(save, /remove\(this\.images\.hostIconName\(/)
  assert.match(save, /this\.adoptHostIcons\(/)
  assert.match(browser, /icons: this\.hostUaList\.map\(item => this\.hostIcon\(item\.host, this\.faviconRevision\)\)/)
  assert.match(source('components/UserAgentManager.ets'), /siteIcon: this\.icons\[index\]/)
  assert.match(source('components/VaultRow.ets'), /Image\(this\.siteIcon\)/)
})

test('a redirect to www or m still gives the added site its icon, and clearing history keeps it', async () => {
  const { sharesSiteIcon } = await import('data:text/javascript,' +
    encodeURIComponent(stripTypeScriptTypes(source('model/BrowserCompatibility.ets'))))
  assert.equal(sharesSiteIcon('example.com', 'example.com'), true)
  assert.equal(sharesSiteIcon('example.com', 'www.example.com'), true)
  assert.equal(sharesSiteIcon('example.com', 'm.example.com'), true)
  assert.equal(sharesSiteIcon('example.com', 'shop.example.com'), false)
  assert.equal(sharesSiteIcon('www.example.com', 'example.com'), false)
  const browser = source('components/Browser.ets')
  const favicon = browser.split('private saveFavicon(')[1].split('private pruneHistoryIcons(')[0]
  assert.match(favicon, /sharesSiteIcon\(item\.host, host\)/)
  // 两处清历史都要在清空之前把图标留下
  assert.equal(browser.match(/this\.adoptHostIcons\(\);\s*this\.history = \[\];/g).length, 2)
})
