import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const model = async path => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(path))))

test('a previously saved single custom UA becomes the first entry', async () => {
  const { parseUserAgentList } = await model('model/BrowserCompatibility.ets')
  assert.deepEqual(parseUserAgentList('', 'Huawei/1'), [{ title: '自定义 UA 1', ua: 'Huawei/1' }])
  assert.deepEqual(parseUserAgentList('', ''), [])
  assert.deepEqual(parseUserAgentList('[]', 'Huawei/1'), [])
  assert.deepEqual(parseUserAgentList('not json', ''), [])
  assert.deepEqual(parseUserAgentList('not json', 'Huawei/1'), [{ title: '自定义 UA 1', ua: 'Huawei/1' }])
  assert.deepEqual(parseUserAgentList('[null,{"title":"好的","ua":"X/1"}]', ''), [{ title: '好的', ua: 'X/1' }])
  assert.deepEqual(parseUserAgentList('[{"title":"坏的","ua":"a\\r\\nb"},{"title":"好的","ua":"X/1"}]', ''),
    [{ title: '好的', ua: 'X/1' }])
})

test('several custom UAs can be added with titles, renamed and removed without mutation', async () => {
  const { addUserAgent, removeUserAgent } = await model('model/BrowserCompatibility.ets')
  const first = addUserAgent([], '  华为浏览器  ', 'Huawei/1')
  const second = addUserAgent(first, '', 'Other/2')
  assert.deepEqual(first, [{ title: '华为浏览器', ua: 'Huawei/1' }])
  assert.deepEqual(second.map(item => item.title), ['华为浏览器', '自定义 UA 1'])
  assert.deepEqual(addUserAgent(second, '改名', 'Huawei/1').map(item => item.title), ['改名', '自定义 UA 1'])
  assert.deepEqual(removeUserAgent(second, 'Huawei/1').map(item => item.ua), ['Other/2'])
  assert.equal(second.length, 2)
  let full = []
  for (let i = 0; i < 20; i++) full = addUserAgent(full, '', 'UA/' + i)
  assert.equal(addUserAgent(full, 'x', 'UA/new'), full)
})

test('the UA popup lists every custom entry and custom UA is only the way to add one', () => {
  const browser = source('components/Browser.ets')
  const popup = browser.split("} else if (this.panel === 'userAgent') {")[1].split("} else if (this.panel === 'cookiePolicy')")[0]
  assert.match(popup, /this\.customUaChoices\(\)/)
  assert.match(popup, /settingsPopupChoice\('添加自定义 UA', false/)
  assert.match(browser, /ForEach\(this\.uaList/)
  assert.match(browser, /removeCustomUa\(item\.ua\)/)
  assert.match(browser, /accessibilityText\('UA 名称'\)/)
  assert.match(browser, /save\('user_agent_list'/)
})
