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
  const files = new PreparedFiles(() => String(++count).padStart(32, '0'), (run, ms) => { run.ms = ms; timers.add(run); return () => timers.delete(run) })
  return { files, timers }
}
const file = (name = 'a.js') => ({ location: '/f/' + name, path: name, csp: '', toPage: true })
const PAGE = 'https://a.test'
// 系统来取时的请求。取不到时返回 undefined
const take = (files, address, { method = 'GET', origin = PAGE, destination = 'script' } = {}) => files.take({ address, method, origin, destination })
const add = (files, url, one, origin = PAGE) => files.add(url, one, origin, files.version(A))
const body = size => ({ ...file('m.js'), content: new ArrayBuffer(size) })
const share = (files, url, read, origin = PAGE, version = files.version(A)) => files.share(url, origin, version, read)
const BODY = at('m.js?starreach-part=body')
const MB = 1024 * 1024

test('a prepared file is given once, at its own address', async () => {
  const { files, timers } = await setup()
  const one = file(), two = file('b.js')
  const first = add(files, at('a.js'), one), second = add(files, at('b.js?v=1'), two)
  assert.equal(first, at('a.js?starreach-file=' + '1'.padStart(32, '0')))
  // 原来的查询参数脚本可能要用
  assert.equal(second, at('b.js?v=1&starreach-file=' + '2'.padStart(32, '0')))
  assert.equal(take(files, first.replace('/a.js', '/b.js')), undefined)
  assert.equal(take(files, second), two)
  assert.equal(take(files, second), undefined)
  assert.equal(take(files, first), one)
  assert.equal(timers.size, 0)
})

test('the hash is not part of the address', async () => {
  const { files } = await setup()
  const address = add(files, at('a.js#x'), file())
  assert.doesNotMatch(address, /#/)
  assert.notEqual(take(files, address + '#x'), undefined)
})

test('files that are never fetched are dropped after a while, and there are never many', async () => {
  const { files, timers } = await setup()
  const old = add(files, at('a.js'), file())
  ;[...timers][0]()
  assert.equal(take(files, old), undefined)
  const all = Array.from({ length: 200 }, () => add(files, at('a.js'), file()))
  assert.equal(take(files, all[0]), undefined)
  assert.notEqual(take(files, all.at(-1)), undefined)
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

test('a shared file is read once, handed out once for each request, and gone after the last', async () => {
  const { files, timers } = await setup()
  let reads = 0
  const made = body(5 * MB)
  const read = async () => { reads++; return made }
  const addresses = await Promise.all(Array.from({ length: 5 }, () => share(files, BODY, read)))
  assert.equal(new Set(addresses).size, 1)
  assert.equal(addresses[0], BODY + '&starreach-file=sharedmodulebody')
  assert.deepEqual([reads, files.size, files.bytes], [1, 1, 5 * MB])
  for (let i = 0; i < 5; i++) assert.equal(take(files, addresses[0]), made)
  assert.equal(take(files, addresses[0]), undefined)
  assert.deepEqual([files.size, files.bytes, timers.size], [0, 0, 0])
})

test('large files are read one at a time and never fill the memory', async () => {
  const { files } = await setup()
  let running = 0, most = 0
  const read = async () => { most = Math.max(most, ++running); await new Promise(resolve => setImmediate(resolve)); running--; return body(5 * MB) }
  const urls = Array.from({ length: 20 }, (_, i) => at(`m${i}.js?starreach-part=body`))
  const addresses = await Promise.all(urls.map(url => share(files, url, read)))
  assert.equal(most, 1)
  assert.ok(files.bytes <= 32 * MB)
  assert.equal(take(files, addresses[0]), undefined)
  assert.notEqual(take(files, addresses.at(-1)), undefined)
  // 只有一个时，再大也要给出
  const huge = await share(files, BODY, async () => body(33 * MB))
  assert.equal(files.size, 1)
  assert.notEqual(take(files, huge), undefined)
})

test('a read that fails hurts only those who wait for it', async () => {
  const { files } = await setup()
  await assert.rejects(share(files, BODY, async () => { throw new Error('io') }))
  assert.equal(await share(files, BODY, async () => undefined), undefined)
  assert.notEqual(take(files, await share(files, BODY, async () => body(1))), undefined)
})

test('an address the page was never told is taken back', async () => {
  const { files } = await setup()
  const once = add(files, at('a.js'), file())
  files.release(once, PAGE)
  assert.equal(files.size, 0)
  const shared = await share(files, BODY, async () => body(1))
  await share(files, BODY, async () => body(1), 'https://b.test')
  files.release(shared, PAGE)
  assert.equal(take(files, shared), undefined)
  assert.notEqual(take(files, shared, { origin: 'https://b.test' }), undefined)
  assert.equal(files.size, 0)
})

test('a file is given only to the page that was checked, and a shared one only to scripts', async () => {
  const { files } = await setup()
  const once = add(files, at('a.png'), file()), shared = await share(files, BODY, async () => body(1))
  for (const address of [once, shared]) {
    assert.equal(take(files, address, { method: 'POST' }), undefined)
    assert.equal(take(files, address, { origin: 'https://evil.test' }), undefined)
  }
  assert.equal(take(files, shared, { destination: 'empty' }), undefined)
  // 被拒绝的请求不会用掉它；沙盒框架和普通请求没有可以比较的来源
  assert.notEqual(take(files, once, { destination: 'empty', origin: 'null' }), undefined)
  assert.notEqual(take(files, shared, { destination: '', origin: '' }), undefined)
  const unknown = add(files, at('a.js'), file(), '')
  assert.notEqual(take(files, unknown), undefined)
})

test('requests without an origin do not use up what the checked page is waiting for', async () => {
  const { files, timers } = await setup()
  const read = async () => body(1)
  // 沙盒框架先来取，网页自己的那一次还在
  const shared = await share(files, BODY, read)
  await share(files, BODY, read, '')
  assert.notEqual(take(files, shared, { origin: 'null' }), undefined)
  assert.notEqual(take(files, shared), undefined)
  assert.equal(files.size, 0)
  // 没有经过检查就来取的
  await share(files, BODY, read)
  assert.notEqual(take(files, shared, { origin: '' }), undefined)
  assert.equal(take(files, shared, { origin: '' }), undefined)
  assert.equal(take(files, shared, { origin: 'https://evil.test' }), undefined)
  assert.notEqual(take(files, shared), undefined)
  assert.equal(take(files, shared), undefined)
  // 普通脚本从不带来源，不会长时间占着内存
  await share(files, BODY, read)
  take(files, shared, { origin: '' })
  assert.equal(timers.size, 1)
  assert.ok([...timers][0].ms <= 2000)
  ;[...timers][0]()
  assert.deepEqual([files.size, timers.size], [0, 0])
  // 其他文件的地址猜不到，仍然只给一次
  const once = add(files, at('a.js'), file())
  assert.notEqual(take(files, once, { origin: '' }), undefined)
  assert.equal(files.size, 0)
})

test('a page that keeps loading the same script does not make the list of taken files grow', async () => {
  const { files } = await setup()
  let shared
  for (let i = 0; i < 400; i++) {
    shared = await share(files, BODY, async () => body(1))
    assert.notEqual(take(files, shared, { origin: '' }), undefined)
  }
  let left = 0
  while (take(files, shared) !== undefined) left++
  assert.equal(left, 128)
})

test('files of an extension that was switched off or replaced are gone, also those still being read', async () => {
  const { files, timers } = await setup()
  const B = 'b'.repeat(32)
  const other = files.add(`starreach-extension://${B}/a.js`, file(), PAGE, files.version(B))
  const old = add(files, at('a.js'), file())
  let finish
  const reading = share(files, BODY, () => new Promise(resolve => { finish = resolve }))
  await Promise.resolve()
  const version = files.version(A)
  files.clear(A)
  finish(body(1))
  assert.equal(await reading, '')
  assert.equal(files.add(at('a.js'), file(), PAGE, version), '')
  assert.equal(take(files, old), undefined)
  // 新版本的内容，不能是还在读的旧内容
  const fresh = body(2)
  assert.equal(take(files, await share(files, BODY, async () => fresh)), fresh)
  assert.notEqual(take(files, other), undefined)
  add(files, at('a.js'), file())
  files.clear()
  assert.deepEqual([files.size, files.bytes, timers.size], [0, 0, 0])
  assert.equal(files.add(at('a.js'), file(), PAGE, version), '')
})
