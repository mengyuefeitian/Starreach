import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const read = name => readFileSync(new URL(name, ets), 'utf8')
const load = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(read('model/' + name))))

test('system autofill is only enabled when the user picked the system vault', () => {
  assert.match(read('components/WebPane.ets'), /\.enableAutoFill\(this\.passwordMode === 'system' && !this\.tab\.privateMode &&\s*!this\.tab\.certificateExcepted && !certificateExceptions\.covers\(this\.tab\.privateMode, this\.tab\.address\)\)/)
})

test('page scripts are never injected into private tabs or in system mode', () => {
  assert.match(read('components/WebPane.ets'), /this\.passwordMode === 'system' \|\| this\.tab\.privateMode/)
})

test('only upgrading users who never chose see the storage notice', async () => {
  const { needsModeNotice } = await load('PasswordPolicy.ets')
  assert.equal(needsModeNotice('', '', true), true)
  assert.equal(needsModeNotice('', '', false), false)
  assert.equal(needsModeNotice('', 'shown', true), false)
  assert.equal(needsModeNotice('system', '', true), false)
})

test('manual entries are held to the same size limit', async () => {
  const { fitsSecret } = await load('PasswordPrompt.ets')
  assert.equal(fitsSecret({ username: 'a', password: 'b' }), true)
  assert.equal(fitsSecret({ username: 'a', password: '密'.repeat(400) }), false)
  assert.equal(fitsSecret({ username: '', password: 'b' }), false)
  assert.equal(fitsSecret({ username: 'a', password: '' }), false)
  assert.equal(fitsSecret({ username: 'a', password: '\ud800' }), false)
})

test('taps on the save card and fill button do not fall through to the page', () => {
  const layer = read('components/PasswordLayer.ets')
  assert.doesNotMatch(layer, /\.hitTestBehavior\(HitTestMode\.Transparent\)/)
  assert.match(layer, /\.hitTestBehavior\(HitTestMode\.None\)/)
  // Block 会让卡片里的按钮收不到点击
  assert.doesNotMatch(layer, /HitTestMode\.Block/)
})

test('every copy of the legal text describes the local password store and drops the messaging permission', () => {
  const root = new URL('../../', import.meta.url)
  for (const file of ['harmony/entry/src/main/resources/rawfile/privacy-policy.md', 'docs/privacy-policy.md', 'docs/privacy-policy.html']) {
    const text = readFileSync(new URL(file, root), 'utf8')
    assert.doesNotMatch(text, /本应用没有单独的网站密码库/, file)
    assert.match(text, /加密保存在本机/, file)
    assert.match(text, /ACCESS_BIOMETRIC/, file)
    assert.doesNotMatch(text, /WEB_NATIVE_MESSAGING|本地通信/, file)
  }
  for (const file of ['harmony/entry/src/main/resources/rawfile/user-agreement.md', 'docs/user-agreement.md', 'docs/user-agreement.html']) {
    const text = readFileSync(new URL(file, root), 'utf8')
    assert.match(text, /加密保存在本机/, file)
    assert.doesNotMatch(text, /WEB_NATIVE_MESSAGING|本地通信/, file)
  }
})

test('the app does not request the web native messaging permission', () => {
  const module = readFileSync(new URL('../entry/src/main/module.json5', import.meta.url), 'utf8')
  assert.doesNotMatch(module, /WEB_NATIVE_MESSAGING/)
})

test('a fill is only valid on the page it was requested from', async () => {
  const { samePage } = await load('PasswordPolicy.ets')
  const at = { tabId: 1, origin: 'https://bank.com', version: 3 }
  assert.equal(samePage(at, { ...at }), true)
  assert.equal(samePage(at, { ...at, origin: 'https://evil.com' }), false)
  assert.equal(samePage(at, { ...at, version: 4 }), false)
  assert.equal(samePage(at, { ...at, tabId: 2 }), false)
  const layer = read('components/PasswordLayer.ets')
  assert.match(layer, /fillScript\(target\.origin,/)
  assert.doesNotMatch(layer, /const origin = this\.pageOrigin/)
})

test('a password-only step does not offer to save a password already stored', async () => {
  const { decidePrompt } = await load('PasswordPrompt.ets')
  const known = [{ username: 'me', password: 's3' }]
  const ask = password => decidePrompt('local', false, 'https://e.com', { username: '', password }, known, [])
  assert.equal(ask('s3'), 'none')
  assert.equal(ask('other'), 'save')
})

test('the save card belongs to its tab and entries can be deleted without viewing them', () => {
  const layer = read('components/PasswordLayer.ets')
  const browser = read('components/Browser.ets')
  assert.match(layer, /this\.prompt && this\.prompt\.tabId === this\.visibleTab/)
  assert.match(layer, /\.type\(secret \? InputType\.Password : InputType\.Normal\)/)
  assert.match(layer, /onApplicationBackground/)
  assert.match(layer, /this\.confirmDelete\(item\.id\)/)
  assert.match(browser, /passwordField\?\.tabId === this\.active/)
})

test('legal text does not promise that clearing app data removes passwords', () => {
  const root = new URL('../../', import.meta.url)
  for (const file of ['harmony/entry/src/main/resources/rawfile/user-agreement.md', 'docs/user-agreement.md', 'docs/user-agreement.html']) {
    assert.doesNotMatch(readFileSync(new URL(file, root), 'utf8'), /清除应用数据后无法找回/, file)
  }
})

test('a device without usable biometrics falls back to the lock password, a cancel does not', async () => {
  const { authNext } = await load('PasswordPolicy.ets')
  assert.equal(authNext(12500000), 'ok')
  for (const code of [12500005, 12500006, 12500010]) assert.equal(authNext(code), 'pin', String(code))
  for (const code of [12500003, 12500011]) assert.equal(authNext(code), 'canceled', String(code))
  assert.equal(authNext(12500001), 'failed')
  assert.match(read('model/PasswordAuth.ets'), /authNext\(/)
})

test('the upgrade notice runs after startup and is only marked once answered', () => {
  const browser = read('components/Browser.ets')
  assert.match(browser, /setTimeout\(\(\) => this\.showModeNotice\(\)/)
  const notice = browser.slice(browser.indexOf('private showModeNotice'), browser.indexOf('private setPasswordMode'))
  assert.match(notice, /try \{/)
  assert.equal(notice.match(/answer\(/g).length, 3)
})

test('background keeps a half-typed new entry and a mode switch drops the pending prompt', () => {
  const layer = read('components/PasswordLayer.ets')
  assert.match(layer, /if \(this\.editor\?\.id\)/)
  assert.match(layer, /@Prop @Watch\('modeChanged'\) mode/)
})

test('the privacy policy says clearing app data is not how to remove saved passwords', () => {
  const root = new URL('../../', import.meta.url)
  for (const file of ['harmony/entry/src/main/resources/rawfile/privacy-policy.md', 'docs/privacy-policy.md', 'docs/privacy-policy.html']) {
    assert.match(readFileSync(new URL(file, root), 'utf8'), /本机保存的密码请在设置中删除/, file)
  }
})

test('the fill button sits above the field, or below when there is no room', async () => {
  const policy = await import('data:text/javascript,' + encodeURIComponent(
    stripTypeScriptTypes(read('model/PasswordPolicy.ets'))))
  const area = { x: 0, y: 100, width: 400, height: 600 }
  const button = { width: 100, height: 36 }
  const field = policy.parseField(0.05, 0.5, 0.9, 0.1)
  assert.deepEqual(policy.anchorButton(field, area, button), { x: 280, y: 260 })
  assert.deepEqual(policy.anchorButton(policy.parseField(0.05, 0.02, 0.9, 0.1), area, button), { x: 280, y: 152 })
  assert.equal(policy.anchorButton(policy.parseField(0.05, 2, 0.9, 0.1), area, button), undefined)
  assert.equal(policy.parseField(0, 0, 0, 0), undefined)
  assert.equal(policy.parseField(NaN, 0, 1, 1), undefined)
})

test('the bottom button is gone and the anchored one does not take focus from the page', () => {
  const layer = read('components/PasswordLayer.ets')
  assert.doesNotMatch(layer, /填充密码/)
  assert.match(layer, /Button\('自动填充'\)[\s\S]{0,300}\.focusable\(false\)/)
})

test('legal texts say auto-collection is optional and off by default', () => {
  const root = new URL('../../', import.meta.url)
  for (const file of ['harmony/entry/src/main/resources/rawfile/', 'docs/'].flatMap(dir =>
    [dir + 'privacy-policy.md', dir + 'user-agreement.md'])
    .concat('docs/privacy-policy.html', 'docs/user-agreement.html')) {
    assert.match(readFileSync(new URL(file, root), 'utf8'), /自动收录”（默认关闭）/, file)
  }
})

test('a background tab cannot take the fill button away from the visible one', () => {
  assert.match(read('components/Browser.ets'), /if \(field && tabId !== this\.active\) return;/)
})

test('a page cannot push the fill button outside the web area', async () => {
  const policy = await import('data:text/javascript,' + encodeURIComponent(
    stripTypeScriptTypes(read('model/PasswordPolicy.ets'))))
  const area = { x: 0, y: 100, width: 400, height: 600 }
  const huge = policy.parseField(0, 0, 1, 50)
  assert.deepEqual(policy.anchorButton(huge, area, { width: 100, height: 36 }), { x: 300, y: 664 })
})

test('the fill button is hidden on error pages and ignores reports from other origins', () => {
  const browser = read('components/Browser.ets')
  const pane = read('components/WebPane.ets')
  assert.match(browser, /anchor:[\s\S]{0,200}!this\.selected\(\)\.error && !this\.selected\(\)\.blockedThreatUrl/)
  assert.match(pane, /this\.passwordTokens\.get\(token\) === originOf\(this\.tab\.address\)/)
  assert.match(pane, /onRenderExited[\s\S]{0,200}onPasswordField\(this\.tab\.id, undefined\)/)
  assert.match(read('components/PasswordLayer.ets'), /web\.size\.width <= 0/)
})
