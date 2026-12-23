import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/model/', import.meta.url)
const load = async name => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(new URL(name, root), 'utf8'))))

// 只实现脚本用到的那部分 DOM
function page(fields, origin = 'https://e.com') {
  const events = [], listeners = {}, sent = [], fieldsSeen = []
  class HTMLInputElement {
    constructor(type, value) { this.type = type; this._value = value; this.form = null; this.visible = true }
    get value() { return this._value }
    set value(next) { this._value = next }
    getClientRects() { return this.visible ? [1] : [] }
    getBoundingClientRect() { return { left: 20, top: 100 + 50 * inputs.indexOf(this), width: 200, height: 40 } }
    dispatchEvent(event) { events.push(`${this.type}:${event.type}`) }
  }
  const inputs = fields.map(([type, value = '']) => new HTMLInputElement(type, value))
  const document = {
    documentElement: {},
    querySelectorAll: () => inputs,
    addEventListener: (type, handler) => { listeners[type] = handler }
  }
  const window = {
    bridge: { submit: raw => sent.push(raw), field: (token, ...rect) => fieldsSeen.push(rect) },
    innerWidth: 400, addEventListener: (type, handler) => { listeners['window:' + type] = handler },
    dispatchEvent: event => listeners['window:' + event.type]?.(event)
  }
  const context = {
    window, document, HTMLInputElement, location: { origin },
    Event: class { constructor(type) { this.type = type } },
    MutationObserver: class { observe() {} },
    setTimeout: run => run()
  }
  return { context, document, inputs, events, listeners, sent, fieldsSeen, run: script => runInNewContext(script, context) }
}

test('fill refuses a different origin and leaves the fields alone', async () => {
  const { fillScript } = await load('PasswordScripts.ets')
  const p = page([['text'], ['password']], 'https://evil.test')
  assert.equal(p.run(fillScript('https://e.com', 'u', 'p')), 'origin_mismatch')
  assert.deepEqual(p.inputs.map(i => i.value), ['', ''])
})

test('fill writes hostile values literally and fires input and change', async () => {
  const { fillScript } = await load('PasswordScripts.ets')
  const value = `"'\\</script>🔑\u2028`
  const p = page([['email'], ['password']])
  assert.equal(p.run(fillScript('https://e.com', value, value)), 'filled')
  assert.deepEqual(p.inputs.map(i => i.value), [value, value])
  assert.deepEqual(p.events, ['email:input', 'email:change', 'password:input', 'password:change'])
})

test('fill skips hidden password fields and reports when there is none', async () => {
  const { fillScript } = await load('PasswordScripts.ets')
  const p = page([['text'], ['password']])
  p.inputs[1].visible = false
  assert.equal(p.run(fillScript('https://e.com', 'u', 'p')), 'no_field')
})

test('a submit produces a message the native side accepts', async () => {
  const { detectionScript } = await load('PasswordScripts.ets')
  const { parseBridgeMessage } = await load('PasswordPrompt.ets')
  const p = page([['search', 'q'], ['text', 'me'], ['password', 's3cret']])
  p.run(detectionScript('bridge', 'tok', 'https://e.com'))
  p.run(detectionScript('bridge', 'tok', 'https://e.com'))
  p.listeners.submit({ target: null })
  assert.equal(p.sent.length, 1)
  assert.deepEqual(parseBridgeMessage(p.sent[0], 'tok'), { username: 'me', password: 's3cret' })
})

test('enter in a password field reports, other keys and empty fields do not', async () => {
  const { detectionScript } = await load('PasswordScripts.ets')
  const p = page([['text', 'me'], ['password', '']])
  p.run(detectionScript('bridge', 'tok', 'https://e.com'))
  p.listeners.keydown({ key: 'Enter', target: p.inputs[1] })
  assert.equal(p.sent.length, 0)
  p.inputs[1].value = 'x'
  p.listeners.keydown({ key: 'a', target: p.inputs[1] })
  assert.equal(p.sent.length, 0)
  p.listeners.keydown({ key: 'Enter', target: p.inputs[1] })
  assert.equal(p.sent.length, 1)
})

test('the detection script does nothing if the page changed origin before it ran', async () => {
  const { detectionScript } = await load('PasswordScripts.ets')
  const p = page([['text', 'me'], ['password', 'x']], 'https://evil.test')
  p.run(detectionScript('bridge', 'tok', 'https://e.com'))
  assert.equal(p.listeners.submit, undefined)
  assert.deepEqual(p.fieldsSeen, [])
})

const button = (label, type = 'button') => ({
  target: { closest: () => ({ type, textContent: label, value: '', form: null, getAttribute: () => null }) }
})

test('only login-like buttons count as a submission, not a show-password toggle', async () => {
  const { detectionScript } = await load('PasswordScripts.ets')
  const p = page([['text', 'me'], ['password', 'part']])
  p.run(detectionScript('bridge', 'tok', 'https://e.com'))
  for (const label of ['显示密码', 'Show', '', '获取验证码']) p.listeners.click(button(label))
  assert.equal(p.sent.length, 0)
  for (const label of ['登录', ' Log in ', 'Sign Up', '下一步']) p.listeners.click(button(label))
  assert.equal(p.sent.length, 4)
})

const shown = p => p.fieldsSeen.at(-1)
const detect = async p => {
  const { detectionScript } = await load('PasswordScripts.ets')
  p.run(detectionScript('bridge', 'tok', 'https://e.com'))
}

test('focusing the login fields reports where they are, in viewport widths', async () => {
  const p = page([['search'], ['text'], ['password']])
  await detect(p)
  assert.equal(p.fieldsSeen.length, 0)
  p.listeners.focusin({ target: p.inputs[1] })
  assert.deepEqual(shown(p), [0.05, 0.375, 0.5, 0.1])
  p.listeners.focusin({ target: p.inputs[2] })
  assert.deepEqual(shown(p), [0.05, 0.5, 0.5, 0.1])
})

test('other inputs, including a confirm-password box, get no button', async () => {
  const p = page([['search'], ['text'], ['password'], ['password']])
  await detect(p)
  p.listeners.focusin({ target: p.inputs[0] })
  p.listeners.focusin({ target: p.inputs[3] })
  assert.equal(p.fieldsSeen.length, 0)
})

test('leaving the field hides the button and clicking it again brings it back', async () => {
  const p = page([['text'], ['password']])
  await detect(p)
  p.listeners.focusin({ target: p.inputs[0] })
  p.document.activeElement = null
  p.listeners.focusout({ target: p.inputs[0] })
  assert.deepEqual(shown(p), [0, 0, 0, 0])
  p.listeners.click({ target: p.inputs[0] })
  assert.equal(shown(p)[3], 0.1)
})

test('the position follows the zoomed and panned viewport', async () => {
  const p = page([['text'], ['password']])
  p.context.window.visualViewport = { width: 200, offsetLeft: 10, offsetTop: 40, addEventListener: () => {} }
  await detect(p)
  p.listeners.focusin({ target: p.inputs[0] })
  assert.deepEqual(shown(p), [0.05, 0.3, 1, 0.2])
})

// 填充时网页没有原生焦点，blur() 不会派发 focusout
test('the button goes away after filling even though no focusout fires', async () => {
  const { fillScript } = await load('PasswordScripts.ets')
  const p = page([['text'], ['password']])
  await detect(p)
  p.listeners.focusin({ target: p.inputs[1] })
  p.document.activeElement = { blur: () => { p.document.activeElement = null } }
  p.run(fillScript('https://e.com', 'u', 'p'))
  assert.equal(p.document.activeElement, null)
  assert.deepEqual(shown(p), [0, 0, 0, 0])
})
