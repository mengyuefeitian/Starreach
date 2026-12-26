// 扩展内容占用的内存额度
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import test from 'node:test'

const source = readFileSync(new URL('../entry/src/main/ets/model/extensions/Quota.ets', import.meta.url), 'utf8')
const setup = async () => new (await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source)))).Quota()
const MB = 1024 * 1024

test('the file has no runtime imports', () => {
  assert.doesNotMatch(source, /^import (?!type )/m)
})

test('one owner has a limit of its own, released space can be used again', async () => {
  const quota = await setup()
  const held = []
  for (let charge; (charge = quota.charge('a', 4 * MB)) !== undefined;) held.push(charge)
  assert.equal(held.length, 24)
  assert.equal(quota.charge('a', 1), undefined)
  assert.notEqual(quota.charge('b', 4 * MB), undefined)
  held[0].release()
  held[0].release()
  assert.notEqual(quota.charge('a', 4 * MB), undefined)
  assert.equal(quota.charge('a', 4 * MB), undefined)
})

test('content shared by several queues counts once, until the last one lets go', async () => {
  const quota = await setup()
  const shared = quota.charge('a', 96 * MB)
  shared.hold()
  shared.release()
  assert.equal(quota.charge('a', 1), undefined)
  shared.release()
  assert.equal(quota.used, 0)
})

test('all owners together are limited, but nobody can lock out one that uses little', async () => {
  const quota = await setup()
  for (const owner of ['a', 'b', 'c']) for (let i = 0; i < 24; i++) quota.charge(owner, 4 * MB)
  assert.equal(quota.used, 256 * MB)
  assert.equal(quota.charge('c', 1), undefined)
  assert.notEqual(quota.charge('d', 4 * MB), undefined)
  assert.notEqual(quota.charge('d', 4 * MB), undefined)
  assert.equal(quota.charge('d', 4 * MB), undefined)
})
