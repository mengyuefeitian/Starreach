import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = (path) => readFileSync(new URL(path, root), 'utf8')

test('renders design SVG paths without overriding transparent fills', () => {
  assert.doesNotMatch(source('components/Browser.ets'), /Image\(icons\.get[^\n]*\.fillColor\(/)
})

test('counts only tabs in the currently selected privacy mode', async () => {
  const chrome = await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source('model/BrowserChrome.ets'))))
  const tabs = [{ privateMode: false }, { privateMode: true }, { privateMode: false }]
  assert.equal(chrome.countTabs(tabs, false), 2)
  assert.equal(chrome.countTabs(tabs, true), 1)
  assert.equal(chrome.countTabs(tabs.slice(0, 1), true), 0)
})

test('scroll tracking ignores jitter, hides down, reveals up and resets on navigation', async () => {
  const chrome = await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source('model/BrowserChrome.ets'))))
  const tracker = new chrome.ToolbarScroll()
  assert.equal(tracker.next(10, false), false)
  assert.equal(tracker.next(14, false), false)
  assert.equal(tracker.next(12, false), false)
  assert.equal(tracker.next(45, false), true)
  assert.equal(tracker.next(40, true), true)
  assert.equal(tracker.next(16, true), false)
  assert.equal(tracker.next(60, false), true)
  assert.equal(tracker.next(0, true), false)
  tracker.reset()
  assert.equal(tracker.next(400, false), false)
})
