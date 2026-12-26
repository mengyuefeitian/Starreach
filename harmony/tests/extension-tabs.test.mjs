import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = name => readFileSync(new URL(`../entry/src/main/ets/model/extensions/${name}.ets`, import.meta.url), 'utf8')
const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(name))))
const { tabAccess, visibleTabs, tabEvents } = await loadFile('TabEvents')
const { matchesPattern } = await loadFile('MatchPattern')

const tab = (id, extra) => ({ id, active: false, incognito: false, loading: false, url: `https://site${id}.test/`, title: 'T' + id, ...extra })
const manifest = extra => JSON.stringify({ manifest_version: 3, ...extra })
const seen = (states, access) => visibleTabs(states, access, matchesPattern)
const all = tabAccess(manifest({ permissions: ['tabs'] }), true)

test('addresses and titles are only shown to extensions that may see them', () => {
  const states = [tab(1, { active: true }), tab(2)]
  const none = seen(states, tabAccess(manifest(), false))
  assert.deepEqual(none, [
    { id: 1, index: 0, windowId: 1, active: true, incognito: false, status: 'complete' },
    { id: 2, index: 1, windowId: 1, active: false, incognito: false, status: 'complete' }
  ])
  const one = seen(states, tabAccess(manifest({ host_permissions: ['https://site2.test/*'] }), false))
  assert.deepEqual(one.map(item => item.url), [undefined, 'https://site2.test/'])
  assert.deepEqual(seen(states, all).map(item => item.title), ['T1', 'T2'])
  // 页面脚本的匹配范围不是访问权限；可选权限没有给
  const scripts = manifest({ content_scripts: [{ matches: ['<all_urls>'] }], optional_permissions: ['tabs'] })
  assert.deepEqual(seen(states, tabAccess(scripts, false)).map(item => item.url), [undefined, undefined])
  for (const damaged of ['', '{', 'null', '{"permissions":"tabs"}']) {
    assert.deepEqual(tabAccess(damaged, false), { incognito: false, everything: false, hosts: [] })
  }
})

test('incognito tabs are hidden unless the extension is on there', () => {
  const states = [tab(1), tab(2, { incognito: true, active: true })]
  const access = tabAccess(manifest({ permissions: ['tabs'] }), false)
  assert.deepEqual(seen(states, access).map(item => item.id), [1])
  assert.deepEqual(seen(states, all).map(item => item.id), [1, 2])
  // 切到看不到的标签页时不通知
  assert.deepEqual(tabEvents(seen([tab(1, { active: true })], access), seen(states, access)), [])
})

test('changes between two looks become events', () => {
  const before = seen([tab(1, { active: true }), tab(2), tab(3)], all)
  const after = seen([tab(1), tab(2, { active: true, loading: true, url: 'https://new.test/' }), tab(4)], all)
  const events = tabEvents(before, after).map(event => [event.name, JSON.parse(event.data)])
  assert.deepEqual(events, [
    ['tabs.onRemoved', [3, { windowId: 1, isWindowClosing: false }]],
    ['tabs.onActivated', [{ tabId: 2, windowId: 1 }]],
    ['tabs.onUpdated', [2, { status: 'loading', url: 'https://new.test/' }, after[1]]]
  ])
  assert.deepEqual(tabEvents(after, after), [])
})
