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

test('settings opens a second-level page that lists, edits and deletes both lists', () => {
  const browser = source('components/Browser.ets')
  const row = browser.split("label: '浏览器 UA',")[1].split('}.')[0]
  assert.match(row, /this\.choose\('userAgentSettings'\)/)
  assert.match(browser, /this\.screen === 'userAgentSettings'\) \{\s*this\.userAgentPage\(\)/)
  assert.match(browser, /settingsPopupChoice\('管理 UA'/)
  assert.match(browser, /@State private hostUaList/)
  const page = source('components/UserAgentManager.ets')
  for (const text of ['默认 UA', '自定义 UA', '网站 UA', '添加自定义 UA', '添加网站', '修改 ', '删除 ']) {
    assert.ok(page.includes(text), text)
  }
  assert.match(page, /edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: true \}\)/)
})

test('a failed custom UA edit leaves the default and the site bindings as they were', () => {
  const body = source('components/Browser.ets').split('private saveCustomUa(')[1].split('private removeCustomUa(')[0]
  // 先改绑定，默认 UA 失败时把绑定改回去
  assert.ok(body.indexOf('saveHostUserAgents(bindings)') < body.indexOf("selectUserAgent('custom', ua)"))
  assert.match(body, /selectUserAgent\('custom', ua\)\) \{\s*if \(rebound\) \{\s*this\.saveHostUserAgents\(before\);/)
})
