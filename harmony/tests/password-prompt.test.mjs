import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/model/', import.meta.url)
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(new URL('PasswordPrompt.ets', root), 'utf8'))))
const msg = (passwords, username = 'a', token = 't') => JSON.stringify({ token, username, passwords })

test('picks the password the user just chose', async () => {
  const { parseBridgeMessage } = await load()
  assert.deepEqual(parseBridgeMessage(msg(['x'], ' me '), 't'), { username: 'me', password: 'x' })
  assert.equal(parseBridgeMessage(msg(['new', 'new']), 't').password, 'new')
  assert.equal(parseBridgeMessage(msg(['old', 'new']), 't').password, 'new')
  assert.equal(parseBridgeMessage(msg(['old', 'new', 'new']), 't').password, 'new')
  assert.equal(parseBridgeMessage(msg(['x'], ''), 't').username, '')
})

test('rejects ambiguous, oversized, forged and malformed messages', async () => {
  const { parseBridgeMessage } = await load()
  for (const bad of [msg(['a', 'b', 'c']), msg(['']), msg([]), msg(['x'.repeat(2000)]), msg(['密'.repeat(400)]),
    msg([1]), msg(['x'], 2), msg(['\ud800']), '{', 'null', '[]'])
    assert.equal(parseBridgeMessage(bad, 't'), null, bad.slice(0, 40))
  assert.equal(parseBridgeMessage(msg(['x']), 'other'), null)
  assert.equal(parseBridgeMessage(msg(['x'], 'a', ''), ''), null)
})

test('offers save, update or nothing', async () => {
  const { decidePrompt } = await load()
  const origin = 'https://e.com'
  const sub = { username: 'a', password: '2' }
  assert.equal(decidePrompt('local', false, origin, sub, [], []), 'save')
  assert.equal(decidePrompt('local', false, origin, sub, [{ username: 'a', password: '1' }], []), 'update')
  assert.equal(decidePrompt('local', false, origin, sub, [sub], []), 'none')
  assert.equal(decidePrompt('system', false, origin, sub, [], []), 'none')
  assert.equal(decidePrompt('local', true, origin, sub, [], []), 'none')
  assert.equal(decidePrompt('local', false, '', sub, [], []), 'none')
  assert.equal(decidePrompt('local', false, origin, sub, [], [origin]), 'none')
})
