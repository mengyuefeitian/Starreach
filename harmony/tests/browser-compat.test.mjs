import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const model = async path => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(path))))

test('mobile UA profiles use ArkWeb Chromium major and validate custom header input', async () => {
  const { userAgentFor, cleanUserAgent } = await model('model/BrowserCompatibility.ets')
  const native = 'Mozilla/5.0 Chrome/132.0.93.0 HuaweiBrowser/1'
  assert.match(userAgentFor('chrome', '', native), /Chrome\/132\.0\.0\.0 Mobile Safari/)
  assert.match(userAgentFor('edge', '', native), /EdgA\/132\.0\.0\.0$/)
  const withoutChrome = 'Mozilla/5.0 ArkWeb/7.0.0.117'
  assert.equal(userAgentFor('chrome', '', withoutChrome), withoutChrome)
  assert.equal(userAgentFor('edge', '', withoutChrome), withoutChrome)
  assert.match(userAgentFor('chrome', '', 'Mozilla/5.0 Chrome/144.0.0.0 ArkWeb/7.0'), /Chrome\/144\.0\.0\.0 Mobile Safari/)
  assert.equal(userAgentFor('system', '', native), native)
  assert.equal(userAgentFor('custom', 'CustomBrowser/2.0', native), 'CustomBrowser/2.0')
  assert.equal(cleanUserAgent('Agent\r\nX-Header: value'), '')
  assert.equal(cleanUserAgent('a'.repeat(513)), '')
})

test('newest tabs first without mutating session order', async () => {
  const { newestFirst } = await model('model/TabSession.ets')
  const tabs = [{ id: 2 }, { id: 1 }, { id: 3 }]
  assert.deepEqual(newestFirst(tabs).map(tab => tab.id), [3, 2, 1])
  assert.deepEqual(tabs.map(tab => tab.id), [2, 1, 3])
})

test('web context menu uses checked link URLs and chrome reserves the web header', () => {
  assert.match(source('components/WebPane.ets'), /onContextMenuShow/)
  assert.match(source('components/WebPane.ets'), /event.param.getLinkUrl\(\)/)
  assert.match(source('components/Browser.ets'), /webTopInset\(/)
  assert.match(source('entryability/EntryAbility.ets'), /TYPE_KEYBOARD/)
})

test('cold launch initializes ArkWeb before loading the saved user agent and restoring the page', () => {
  const browser = source('components/Browser.ets')
  const apply = browser.split('  private applyUserAgent(')[1].split('  private selectUserAgent(')[0]
  assert.match(apply, /initializeWebEngine\(\)[\s\S]*getDefaultUserAgent\(\)[\s\S]*setAppCustomUserAgent/)
  assert.match(browser, /this\.restoreUserAgent\(\);\s*if \(!this\.applyUserAgent\(this\.uaProfile, this\.customUa\)/)
  assert.ok(browser.indexOf('this.applyUserAgent(this.uaProfile, this.customUa)') < browser.indexOf('this.restoreSession()'))
})

test('prefetched document HTTP errors cannot replace the current page', async () => {
  const { shouldDisplayHttpError } = await model('model/BrowserCompatibility.ets')
  assert.equal(shouldDisplayHttpError(true, 'https://ippure.com/IP-leak-Detect', 'https://ippure.com/'), false)
  assert.equal(shouldDisplayHttpError(false, 'https://ippure.com/', 'https://ippure.com/'), false)
  assert.equal(shouldDisplayHttpError(true, 'https://ippure.com/', 'https://ippure.com/#results'), true)
  assert.equal(shouldDisplayHttpError(true, 'https://ippure.com/?b=2', 'https://ippure.com/?b=1'), false)
  assert.equal(shouldDisplayHttpError(true, 'https://ippure.com/', 'https://ippure.com/', [
    { headerKey: 'Sec-Purpose', headerValue: 'prefetch;prerender' }
  ]), false)
  assert.equal(shouldDisplayHttpError(true, 'https://ippure.com/', 'https://ippure.com/', [
    { headerKey: 'Purpose', headerValue: 'prefetch' }
  ]), false)
  assert.match(source('components/WebPane.ets'), /shouldDisplayHttpError\(true, event\.request\.getRequestUrl\(\), this\.tab\.address,\s*event\.request\.getRequestHeader\(\)\)/)
})

test('speculative requests are told from real navigations', async () => {
  const { isSpeculative } = await model('model/BrowserCompatibility.ets')
  assert.equal(isSpeculative([{ headerKey: 'Sec-Purpose', headerValue: 'prefetch;prerender' }]), true)
  assert.equal(isSpeculative([{ headerKey: 'purpose', headerValue: 'prefetch' }]), true)
  assert.equal(isSpeculative([{ headerKey: 'Accept', headerValue: 'prefetch' }]), false)
  assert.equal(isSpeculative([]), false)
})
