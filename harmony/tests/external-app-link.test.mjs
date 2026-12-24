import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const model = async path => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(path))))

test('links that belong to other apps are recognised and local or script schemes are not', async () => {
  const { externalAppName } = await model('model/BrowserCompatibility.ets')
  assert.equal(externalAppName('store://appgallery.huawei.com/app/test?taskId=1'), '应用市场')
  assert.equal(externalAppName('TEL:10086'), '电话')
  assert.equal(externalAppName('mailto:a@b.c'), '邮件')
  assert.equal(externalAppName('alipays://platformapi/startapp'), '其他应用')
  for (const blocked of ['https://a.com', 'http://a.com', 'javascript:alert(1)', 'data:text/html,x', 'file:///x',
    'blob:https://a.com/1', 'about:blank', 'resource://rawfile/x', 'intent://scan/#Intent;end', 'not a url', '']) {
    assert.equal(externalAppName(blocked), '', blocked)
  }
})

test('a tapped app link asks first and only opens from the prompt', () => {
  const pane = source('components/WebPane.ets')
  const intercept = pane.split('  private interceptNavigation(')[1].split('  private denySiteNavigation(')[0]
  assert.match(intercept, /isRequestGesture\(\) && externalAppName\(destination\)[\s\S]*onExternalApp\(this\.tab, destination\)/)
  const browser = source('components/Browser.ets')
  const popup = browser.split('  private openSiteWindow(')[1].split('  private enterWebFullscreen(')[0]
  assert.match(popup, /event\.isUserTrigger && externalAppName\(target\)/)
  assert.match(browser, /此网站请求打开 App/)
  assert.equal(browser.match(/\.openLink\(/g)?.length, 1)
  assert.match(browser.split('  private openExternalLink(')[1].slice(0, 700), /\.openLink\(/)
  assert.match(browser, /onNavigating: item => \{\s*if \(this\.externalLink\?\.tabId === item\.id\)/)
})

test('the prompt follows the newest request, names its source and drops out once the page changes', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /externalAppPrompt\(\) \{/)
  const prompt = browser.split('  externalAppPrompt() {')[1].split('  floatingNavigation() {')[0]
  assert.match(prompt, /openExternalLink\(this\.externalLink\?\.address/)
  assert.match(prompt, /this\.externalLinkDetail\(\)/)
  const visible = browser.split('  private externalLinkVisible(')[1].slice(0, 500)
  for (const condition of [/tabId === this\.active/, /page === tab\.address/, /!tab\.error/, /!tab\.blockedThreatUrl/]) {
    assert.match(visible, condition)
  }
  const detail = browser.split('  private externalLinkDetail(')[1].slice(0, 600)
  assert.match(detail, /originOf\(/)
  assert.match(detail, /无痕/)
  assert.match(browser.split('  private activate(')[1].slice(0, 400), /this\.externalLink = undefined/)
})
