import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = name => readFileSync(new URL(`../entry/src/main/ets/model/extensions/${name}.ets`, import.meta.url), 'utf8')
const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(name))))
const MB = 1024 * 1024

// 一个会话的队列。bell 记下响应被怎样使用
async function setup() {
  const { Mailbox, readTaken } = { ...await loadFile('Mailbox'), readTaken: read }
  let count = 0, overflowed = 0
  const box = new Mailbox(() => 'n' + ++count, () => { overflowed++ })
  const bell = ({ fails = false } = {}) => {
    const self = { log: [], fails, open: () => self.log.push('open'), finish: () => self.log.push('finish'), ring: () => {
      if (self.fails) throw new Error('gone')
      self.log.push('ring')
    } }
    self.rings = () => self.log.filter(item => item === 'ring').length
    return self
  }
  return { box, bell, take: () => readTaken(box.take()), overflows: () => overflowed }
}

function read(text) {
  const cut = text.indexOf('\n')
  const head = JSON.parse(text.slice(0, cut))
  let at = cut + 1
  const items = []
  for (let i = 0; i < head.items.length; i += 3) {
    const [ticket, first, second] = head.items.slice(i, i + 3)
    items.push([ticket, text.slice(at, at + first), text.slice(at + first, at + first + second)])
    at += first + second
  }
  assert.equal(at, text.length)
  return { ...head, items }
}

test('the file has no runtime imports', () => {
  assert.doesNotMatch(source('Mailbox'), /^import (?!type )/m)
})

test('items come out in order, whatever characters they contain', async () => {
  const { box, take } = await setup()
  assert.deepEqual(take(), { more: false, reset: false, items: [] })
  box.push(0, '{"a":1}', 'x\ny')
  box.push(12, '头\n', '😀"\\')
  box.push(0, '', '')
  assert.deepEqual(take().items, [[0, '{"a":1}', 'x\ny'], [12, '头\n', '😀"\\'], [0, '', '']])
  assert.deepEqual(take().items, [])
})

test('the bell rings when it is connected, then once each time the empty queue gets something', async () => {
  const { box, bell, take } = await setup()
  box.push(0, 'early', '')
  const door = bell()
  assert.equal(box.connect(box.number, door), true)
  assert.deepEqual(door.log, ['open', 'ring'])
  box.push(0, 'a', '')
  assert.equal(door.rings(), 1)
  take()
  box.push(0, 'b', '')
  box.push(0, 'c', '')
  assert.equal(door.rings(), 2)
  assert.equal(take().items.length, 2)
  take()
  assert.equal(door.rings(), 2)
})

test('something that arrives right after a take rings again', async () => {
  const { box, bell, take } = await setup()
  const door = bell()
  box.connect(box.number, door)
  for (let i = 0; i < 5; i++) {
    take()
    box.push(0, 'x', '')
    assert.equal(door.rings(), i + 2)
  }
})

test('one take is limited, the rest rings again', async () => {
  const { box, bell, take } = await setup()
  const door = bell()
  box.connect(box.number, door)
  take()
  for (let i = 0; i < 5; i++) box.push(i, '', 'x'.repeat(0.3 * MB))
  assert.equal(door.rings(), 2)
  const seen = []
  for (let more = true, rounds = 0; more; rounds++) {
    assert.ok(rounds < 5)
    const taken = take()
    assert.ok(taken.items.reduce((sum, item) => sum + item[2].length, 0) <= MB)
    seen.push(...taken.items.map(item => item[0]))
    more = taken.more
    assert.equal(door.rings(), more ? 3 + rounds : 2 + rounds)
  }
  assert.deepEqual(seen, [0, 1, 2, 3, 4])
})

test('one item larger than the limit still gets through', async () => {
  const { box, take } = await setup()
  box.push(1, '', 'x'.repeat(4 * MB))
  box.push(2, '', 'y')
  assert.deepEqual(take().items.map(item => item[2].length), [4 * MB])
  assert.deepEqual(take().items, [[2, '', 'y']])
})

test('a bell that can no longer ring is dropped and nothing is lost', async () => {
  const { box, bell, take } = await setup()
  const broken = bell()
  box.connect(box.number, broken)
  take()
  broken.fails = true
  assert.doesNotThrow(() => box.push(0, 'a', ''))
  assert.equal(box.isConnected, false)
  const next = bell()
  box.renew()
  assert.equal(box.connect(box.number, next), true)
  assert.equal(next.rings(), 1)
  assert.deepEqual(take().items, [[0, 'a', '']])
})

test('a number works once, a new number ends the bell of the old one', async () => {
  const { box, bell } = await setup()
  const first = bell(), second = bell(), third = bell()
  const number = box.number
  assert.equal(box.connect('', first), false)
  assert.equal(box.connect('other', first), false)
  assert.equal(box.connect(number, first), true)
  assert.equal(box.connect(number, second), false)
  assert.deepEqual(second.log, [])
  const next = box.renew()
  assert.notEqual(next, number)
  assert.deepEqual(first.log, ['open', 'ring', 'finish'])
  assert.equal(box.connect(number, second), false)
  assert.equal(box.connect(next, third), true)
})

test('a request the browser stopped drops only its own bell and does not finish it', async () => {
  const { box, bell } = await setup()
  const first = bell(), second = bell()
  const number = box.number
  box.connect(number, first)
  box.connect(box.renew(), second)
  box.stopped(number)
  assert.equal(box.isConnected, true)
  box.stopped(box.number)
  assert.equal(box.isConnected, false)
  assert.equal(second.log.includes('finish'), false)
})

test('closing finishes the response, empties the queue and accepts nothing more', async () => {
  const { box, bell, take } = await setup()
  const door = bell()
  box.connect(box.number, door)
  box.push(0, 'a', '')
  let drained = false
  for (let i = 0; i < 4; i++) box.push(0, '', 'x'.repeat(MB))
  box.drained().then(() => { drained = true })
  box.close()
  box.close()
  assert.equal(door.log.filter(item => item === 'finish').length, 1)
  assert.equal(box.push(0, 'b', ''), false)
  assert.deepEqual(take().items, [])
  assert.equal(box.renew(), '')
  assert.equal(box.connect('', bell()), false)
  await Promise.resolve()
  assert.equal(drained, true)
})

test('a sender of a lot of data waits until the page has taken most of it', async () => {
  const { box, take } = await setup()
  assert.equal(box.drained(), undefined)
  let drained = 0
  for (let i = 0; i < 4; i++) box.push(0, '', 'x'.repeat(MB))
  box.drained().then(() => { drained++ })
  box.drained().then(() => { drained++ })
  take()
  await Promise.resolve()
  assert.equal(drained, 0)
  while (take().more);
  await Promise.resolve()
  assert.equal(drained, 2)
  assert.equal(box.drained(), undefined)
})

test('a page that never collects loses its queue and is told so once', async () => {
  const { box, bell, take, overflows } = await setup()
  let taken = 0
  while (box.push(0, '', 'x'.repeat(4 * MB))) assert.ok(++taken < 100)
  assert.ok(taken >= 8)
  assert.equal(overflows(), 1)
  assert.equal(box.push(1, 'late', ''), false)
  assert.equal(overflows(), 1)
  const door = bell()
  box.connect(box.number, door)
  assert.equal(door.rings(), 1)
  assert.deepEqual(take(), { more: false, reset: true, items: [] })
  assert.equal(box.push(0, 'again', ''), true)
  assert.deepEqual(take(), { more: false, reset: false, items: [[0, 'again', '']] })
})
