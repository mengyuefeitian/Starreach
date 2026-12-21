import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')

test('site badges distinguish verified HTTPS, plain HTTP, warnings and unknown HTTPS', async () => {
  const model = source('model/SiteConnection.ets').replace(/export enum (\w+) \{([^}]+)\}/g, (_, name, body) =>
    'export const ' + name + ' = ' + JSON.stringify(Object.fromEntries(body.trim().split(/,\s*/).map(
      (member, index) => [member, index]))));
  const { certificateRejected, siteConnection, ConnectionSignal, ConnectionState } =
    await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(model)))

  assert.equal(siteConnection('https://example.com', ConnectionSignal.Verified), ConnectionState.Encrypted)
  assert.equal(siteConnection('https://example.com', ConnectionSignal.Unconfirmed), ConnectionState.Unconfirmed)
  assert.equal(siteConnection('http://example.com', ConnectionSignal.Verified), ConnectionState.Plaintext)
  assert.equal(siteConnection('https://example.com', ConnectionSignal.Warning), ConnectionState.Warning)
  assert.equal(siteConnection('https://example.com', ConnectionSignal.Rejected), ConnectionState.Rejected)
  assert.equal(siteConnection('http://example.com', ConnectionSignal.Rejected), ConnectionState.Rejected)
  assert.equal(certificateRejected(-202), true)
  assert.equal(certificateRejected(-201), true)
  assert.equal(certificateRejected(-105), false)
  assert.equal(certificateRejected(-219), false)
})

test('address editing opens empty and tab management puts its search control in the header', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /private search\(\): void \{\s*this.query = '';/)
  const tabs = browser.slice(browser.indexOf('  tabsPage()'), browser.indexOf('  profile()'))
  assert.match(tabs, /sys\.symbol\.magnifyingglass/)
  assert.match(browser.split("tabManagerActions() {")[1].split("@Builder")[0], /sys\.symbol\.plus/)
  assert.doesNotMatch(tabs, /filterInput\('搜索标签页'\)/)
})
