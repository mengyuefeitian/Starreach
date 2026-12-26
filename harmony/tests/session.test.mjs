import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const model = new URL('../entry/src/main/ets/model/TabSession.ets', import.meta.url)
const session = async () => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(readFileSync(model, 'utf8'))))
const valid = value => value.startsWith('https://')

test('round trip restores both modes, empty home tabs and the selected tab', async () => {
  const { serializeTabs, restoreTabs } = await session()
  const saved = serializeTabs([
    { id: 1, address: 'https://one.example', title: 'One', privateMode: false },
    { id: 2, address: 'https://private.example', title: 'Private', privateMode: true },
    { id: 3, address: '', title: '新标签页', privateMode: false },
    { id: 4, address: 'https://two.example', title: 'Two', privateMode: false }
  ], 4)
  assert.ok(saved.includes('private.example'))
  const result = restoreTabs(saved, valid)
  assert.equal(result.selected, 4)
  assert.deepEqual(result.tabs.map(tab => [tab.id, tab.address]), [
    [1, 'https://one.example'], [2, 'https://private.example'], [3, ''], [4, 'https://two.example']
  ])
})

test('malformed data and unsafe saved addresses fall back safely', async () => {
  const { restoreTabs } = await session()
  assert.equal(restoreTabs('invalid', valid), undefined)
  assert.equal(restoreTabs('{"version":1}', valid), undefined)
  const result = restoreTabs(JSON.stringify({ version: 1, selected: 2, tabs: [
    { id: 1, address: 'https://safe.example', title: 'Safe' },
    { id: 2, address: 'javascript:alert(1)', title: 'Unsafe' },
    { id: 3, address: 'https://private.example', title: 'Private', privateMode: true },
    { id: 1, address: 'https://duplicate.example', title: 'Duplicate' }
  ] }), valid)
  assert.equal(result.selected, 1)
  assert.deepEqual(result.tabs.map(tab => tab.address), ['https://safe.example'])
})

test('session retains at most 50 tabs independently in each mode and keeps preview metadata', async () => {
  const { serializeTabs, restoreTabs } = await session()
  const tabs = Array.from({length: 108}, (_, i) => ({
    id: i + 1, address: 'https://test.example/' + i, title: String(i),
    privateMode: i % 2 !== 0, preview: 'preview-' + (i + 1) + '-9.jpg'
  }))
  const restored = restoreTabs(serializeTabs(tabs, 108, 107), valid)
  assert.equal(restored.tabs.filter(tab => tab.privateMode).length, 50)
  assert.equal(restored.tabs.filter(tab => !tab.privateMode).length, 50)
  assert.equal(restored.tabs[0].id, 9)
  assert.equal(restored.selected, 108)
  assert.equal(restored.lastOrdinary, 107)
  assert.equal(restored.tabs.at(-1).preview, 'preview-108-9.jpg')
})

test('tab expiry keeps the active tab and gives legacy tabs a migration grace period', async () => {
  const { expiredTabIds, tabExpiryDays, serializeTabs, restoreTabs } = await session()
  const day = 86_400_000
  const now = 100 * day
  const tabs = [
    { id: 1, address: '', title: 'Active', lastUsedAt: now - 8 * day },
    { id: 2, address: '', title: 'Expired', privateMode: true, lastUsedAt: now - 7 * day },
    { id: 3, address: 'https://recent.example', title: 'Recent', lastUsedAt: now - 6 * day },
    { id: 4, address: 'https://legacy.example', title: 'Legacy' }
  ]
  const stored = restoreTabs(serializeTabs(tabs, 1), valid)
  assert.equal(stored.tabs[1].lastUsedAt, now - 7 * day)
  assert.deepEqual(expiredTabIds(stored.tabs, 1, 7, now), [2])
  assert.equal(tabExpiryDays('19'), 19)
  for (const invalid of ['0', '-5', '1.5', '9999999999999999', '1e2', '']) {
    assert.equal(tabExpiryDays(invalid), undefined)
  }
})

test('legacy blank tabs are deduplicated by mode without taking webpage capacity', async () => {
  const { restoreTabs, serializeTabs } = await session()
  const pages = Array.from({ length: 100 }, (_, i) => ({
    id: i + 1, address: 'https://site.example/' + i, title: 'Site', privateMode: i % 2 === 1
  }))
  const blanks = [
    { id: 101, address: '', title: '新标签页' },
    { id: 102, address: '', title: '新标签页', privateMode: true },
    { id: 103, address: '', title: '新标签页' },
    { id: 104, address: '', title: '新标签页', privateMode: true }
  ]
  const raw = JSON.stringify({ version: 2, selected: 102, lastOrdinary: 101, tabs: [...pages, ...blanks] })
  const restored = restoreTabs(raw, valid)
  assert.deepEqual(restored.tabs.filter(tab => !tab.address).map(tab => tab.id), [101, 102])
  assert.equal(restored.tabs.filter(tab => tab.address && !tab.privateMode).length, 50)
  assert.equal(restored.tabs.filter(tab => tab.address && tab.privateMode).length, 50)
  assert.equal(restored.selected, 102)
  assert.equal(restored.lastOrdinary, 101)
  assert.equal(JSON.parse(serializeTabs([...pages, ...blanks], 102, 101)).tabs.length, 102)
})

test('reusing an older blank at capacity retains the newly opened webpage', async () => {
  const { retainRecentTabs } = await session()
  const tabs = Array.from({ length: 51 }, (_, i) => ({
    id: i + 1, address: 'https://site.example/' + i, title: 'Site'
  }))
  const retained = retainRecentTabs(tabs, 1)
  assert.equal(retained.length, 50)
  assert.ok(retained.some(tab => tab.id === 1))
  assert.ok(!retained.some(tab => tab.id === 2))
})

test('a tab is only added for an extension when no open page has to go', async () => {
  const { canAddTab } = await session()
  const page = id => ({ id, address: 'https://site.example/' + id, title: 'Site', lastUsedAt: 1000 - id })
  const pages = Array.from({ length: 50 }, (_, i) => page(i + 1))
  const added = { id: 99, address: 'https://new.example/', title: '' }
  assert.equal(canAddTab(pages.slice(1), added), true)
  assert.equal(canAddTab(pages, added), false)
  // 空白标签页和另一种模式的标签页不占这个数
  assert.equal(canAddTab(pages, { ...added, address: '' }), true)
  assert.equal(canAddTab(pages.slice(1).concat([{ ...added, id: 60, address: '' }]), added), true)
  assert.equal(canAddTab(pages.map(tab => ({ ...tab, privateMode: true })), added), true)
  assert.equal(canAddTab(pages, { ...added, privateMode: true }), true)
})

test('the browser asks before it opens a tab for an extension, and a blank one stays behind', () => {
  const browser = readFileSync(new URL('../entry/src/main/ets/components/Browser.ets', import.meta.url), 'utf8')
  const open = browser.split('private openExtensionTab(')[1].split('\n  }\n')[0]
  assert.ok(open.indexOf('canAddTab(this.tabs, tab)') > 0)
  assert.ok(open.indexOf('canAddTab(this.tabs, tab)') < open.indexOf('this.addTab(tab)'))
  assert.match(open, /return -1;/)
  assert.doesNotMatch(open, /createTab\(/)
  assert.match(open, /if \(active\) \{\s*this\.activate\(tab\);/)
})

test('a page opened by an extension ends above the floating toolbar until the user goes elsewhere', () => {
  const read = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8')
  const browser = read('components/Browser.ets')
  assert.match(read('model/BrowserData.ets'), /aboveToolbar: boolean = false;/)
  assert.match(browser.split('private openExtensionTab(')[1].split('\n  }\n')[0], /tab\.aboveToolbar = address !== '';/)
  assert.match(browser, /tab\.address = address;\s*tab\.aboveToolbar = false;/)
  const inset = browser.split('private toolbarInset(tab: BrowserTab): number {')[1].split('\n  }\n')[0]
  assert.match(inset, /tab\.aboveToolbar && this\.floatingToolbar && !this\.wide && !this\.keyboardVisible && this\.fullscreenTab === 0/)
  assert.match(browser, /\.padding\(\{ bottom: this\.toolbarInset\(tab\) \}\)/)
})

test('reopening an old tab moves it to the top and protects it during age-based eviction', async () => {
  const { newestFirst, retainRecentTabs, nextTabActivation } = await session()
  const pages = Array.from({ length: 51 }, (_, i) => ({
    id: i + 1, address: 'https://site.example/' + i, title: 'Site', lastUsedAt: i + 100
  }))
  pages[0].lastUsedAt = nextTabActivation(pages, 150)
  assert.equal(newestFirst(pages)[0].id, 1)
  assert.ok(!retainRecentTabs(pages).some(tab => tab.id === 2))
  assert.equal(pages[1].lastUsedAt, 101)
})
