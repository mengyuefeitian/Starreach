// 扩展文件的两步应答：检查之后改到一次性地址，再由 onInterceptRequest 给出内容
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import test from 'node:test'

const folder = new URL('../entry/src/main/ets/model/extensions/', import.meta.url)
const load = () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(new URL('PreparedFiles.ets', folder), 'utf8'))))
const A = 'a'.repeat(32)
const at = path => `starreach-extension://${A}/${path}`

async function setup() {
  const { PreparedFiles } = await load()
  const timers = new Set()
  let count = 0
  const files = new PreparedFiles(() => String(++count).padStart(32, '0'), run => { timers.add(run); return () => timers.delete(run) })
  return { files, timers }
}
const file = (name = 'a.js') => ({ location: '/f/' + name, path: name, csp: '', toPage: true })

test('a prepared file is given once, at its own address', async () => {
  const { files, timers } = await setup()
  const one = file(), two = file('b.js')
  const first = files.add(at('a.js'), one), second = files.add(at('b.js?v=1'), two)
  assert.equal(first, at('a.js?starreach-file=' + '1'.padStart(32, '0')))
  // 原来的查询参数脚本可能要用
  assert.equal(second, at('b.js?v=1&starreach-file=' + '2'.padStart(32, '0')))
  assert.equal(files.take(first.replace('/a.js', '/b.js')), undefined)
  assert.equal(files.take(second), two)
  assert.equal(files.take(second), undefined)
  assert.equal(files.take(first), one)
  assert.equal(timers.size, 0)
})

test('the hash is not part of the address', async () => {
  const { files } = await setup()
  const address = files.add(at('a.js#x'), file())
  assert.doesNotMatch(address, /#/)
  assert.notEqual(files.take(address + '#x'), undefined)
})

test('files that are never fetched are dropped after a while, and there are never many', async () => {
  const { files, timers } = await setup()
  const old = files.add(at('a.js'), file())
  ;[...timers][0]()
  assert.equal(files.take(old), undefined)
  const all = Array.from({ length: 200 }, () => files.add(at('a.js'), file()))
  assert.equal(files.take(all[0]), undefined)
  assert.notEqual(files.take(all.at(-1)), undefined)
  assert.ok(files.size <= 128)
})

test('only addresses with a number are looked at', async () => {
  const { isPreparedAddress } = await load()
  const number = 'x'.repeat(32)
  assert.equal(isPreparedAddress(at('a.js?starreach-file=' + number)), true)
  assert.equal(isPreparedAddress(at('a.js?v=1&starreach-file=' + number + '#x')), true)
  for (const other of [at('a.js'), at('a.js?starreach-file='), at('a.js?xstarreach-file=' + number), 'https://a.test/?starreach-file=' + number, '']) {
    assert.equal(isPreparedAddress(other), false, other)
  }
})

test('files with a fixed address are handed out one for each request', async () => {
  const { PreparedFiles } = await load()
  const files = new PreparedFiles(() => 'r'.repeat(20), () => () => {})
  const file = name => ({ location: name, path: 'm.js', csp: '', toPage: true })
  const url = 'starreach-extension://' + 'a'.repeat(32) + '/m.js?starreach-part=body'
  const one = files.add(url, file('1'), true)
  assert.equal(files.add(url, file('2'), true), one)
  assert.deepEqual([files.take(one).location, files.take(one).location, files.take(one)], ['1', '2', undefined])
})
