import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const read = name => readFileSync(new URL(name, ets), 'utf8')
const load = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(read('model/' + name))))

test('system autofill is only enabled when the user picked the system vault', () => {
  assert.match(read('components/WebPane.ets'), /\.enableAutoFill\(this\.passwordMode === 'system' && !this\.tab\.privateMode\)/)
})

test('page scripts are never injected into private tabs or in system mode', () => {
  assert.match(read('components/WebPane.ets'), /this\.passwordMode !== 'local' \|\| this\.tab\.privateMode/)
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
