import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import vm from 'node:vm'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = name => readFileSync(new URL(name, ets), 'utf8')
const load = async () => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source('model/TabDiscard.ets'))))

// 编号越小越久没用
const page = (id, extra = {}) => ({ id, lastUsedAt: id * 10, isLive: true, version: 'v' + id, openerId: 0, hasUnsaved: false, isPosted: false,
  isPlaying: false, isDownloading: false, hasPrompt: false, isBusy: false, canReload: true,
  isWarned: false, hasPlayed: false, ...extra })
const pages = (count, extra = {}) => Array.from({ length: count }, (_, i) => page(i + 1, extra[i + 1]))
const order = async (tabs, active, limit = 2) => (await load()).discardable(tabs, active, limit)

test('nothing is discarded within the limit, and the least recently used pages go first beyond it', async () => {
  assert.deepEqual(await order(pages(10), 10, 10), [])
  assert.deepEqual(await order(pages(4), 4, 4), [])
  assert.deepEqual(await order(pages(6), 6, 5), [1, 2, 3])
  const mixed = [50, 30, 40, 60, 70, 80].map((lastUsedAt, i) => page(i + 1, { lastUsedAt }))
  assert.deepEqual(await order(mixed, 6), [2, 3, 1])
})

test('the three most recently used pages stay, however many others cannot go', async () => {
  assert.deepEqual(await order(pages(4), 4, 2), [1])
  const kept = Object.fromEntries([1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map(id => [id, { hasUnsaved: true }]))
  assert.deepEqual(await order(pages(13, kept), 13, 10), [])
  assert.deepEqual(await order(pages(14, kept), 14, 10), [11])
})

test('tabs without a page of their own do not count', async () => {
  assert.deepEqual(await order([page(1, { isLive: false }), page(2, { isLive: false }), page(3), page(4)], 4), [])
})

test('the current tab stays, even when it was used before the others', async () => {
  assert.deepEqual(await order(pages(6), 1), [2, 3])
})

for (const [name, extra] of [
  ['a page that is playing', { isPlaying: true }],
  ['a page that is downloading', { isDownloading: true }],
  ['a page with input that was not sent, or with a chosen file', { hasUnsaved: true }],
  ['a page that came from a POST request', { isPosted: true }],
  ['a page with a pending prompt', { hasPrompt: true }],
  ['a page that is still loading or sending a form', { isBusy: true }],
  ['a page whose address cannot be opened again', { canReload: false }]
]) {
  test(name + ' stays', async () => {
    assert.deepEqual(await order(pages(6, { 1: extra }), 6), [2, 3])
  })
}

// 只因为登记了 beforeunload 又被点过而保留的，和播放到一半的，都有数量上限：TED、必应的每个网页都会是前一种
const each = (ids, extra) => Object.fromEntries(ids.map(id => [id, extra]))
const upTo = count => Array.from({ length: count }, (_, i) => i + 1)
test('only the three most recently used pages that ask to be warned stay, the older ones go like any other', async () => {
  assert.deepEqual(await order(pages(6, { 1: { isWarned: true } }), 6), [2, 3])
  assert.deepEqual(await order(pages(9, each(upTo(9), { isWarned: true })), 9), [1, 2, 3, 4, 5, 6], 'the current and the latest pages count too')
  assert.deepEqual(await order(pages(9, each([1, 2, 3, 5], { isWarned: true })), 9), [1, 4, 6])
  // 按最近使用，不按编号
  const mixed = [50, 30, 40, 60, 70, 80, 90].map((lastUsedAt, i) => page(i + 1, { lastUsedAt, isWarned: true }))
  assert.deepEqual(await order(mixed, 7), [2, 3, 1, 4])
})

test('only the two most recently used pages with media played partway stay', async () => {
  assert.deepEqual(await order(pages(6, { 1: { hasPlayed: true } }), 6), [2, 3])
  assert.deepEqual(await order(pages(8, each(upTo(8), { hasPlayed: true })), 8), [1, 2, 3, 4, 5])
  assert.deepEqual(await order(pages(8, each([1, 2, 7], { hasPlayed: true })), 8), [1, 3, 4, 5])
  // 正在播放的也占位置
  assert.deepEqual(await order(pages(8, { ...each([1, 2], { hasPlayed: true }), 7: { hasPlayed: true, isPlaying: true } }), 8), [1, 3, 4, 5])
})

test('pages kept for another reason do not use up those places', async () => {
  const both = { isWarned: true, hasPlayed: true }
  assert.deepEqual(await order(pages(8, { 1: { isWarned: true }, ...each([2, 3, 4], { isWarned: true, hasUnsaved: true }), 5: { isWarned: true } }), 8), [])
  // 两种都有的，有一种留得下就留下
  assert.deepEqual(await order(pages(9, each(upTo(9), both)), 9), [1, 2, 3, 4, 5, 6])
  assert.deepEqual(await order(pages(9, { ...each(upTo(6), { isWarned: true }), 1: both, 2: both }), 9), [3])
})

test('input and other strong reasons have no cap', async () => {
  for (const name of ['hasUnsaved', 'isPosted', 'isPlaying', 'isDownloading', 'hasPrompt']) {
    assert.deepEqual(await order(pages(20, each(upTo(20), { [name]: true, isWarned: true, hasPlayed: true })), 20, 10), [], name)
  }
})

test('a page opened by window.open and the page that opened it both stay, until one of them is closed', async () => {
  const opened = page(2, { openerId: 1 })
  const rest = [page(3), page(4), page(5), page(6)]
  assert.deepEqual(await order([page(1), opened, ...rest], 6), [3])
  // 打开它的标签页已经关闭
  assert.deepEqual(await order([opened, ...rest], 6), [2, 3])
  // 打开它的标签页还没有恢复，网页之间已经没有联系
  assert.deepEqual(await order([page(1, { isLive: false }), opened, ...rest], 6), [2, 3])
})

test('the limit is exceeded when no page may go', async () => {
  assert.deepEqual(await order(pages(20).map(tab => ({ ...tab, hasUnsaved: true })), 20), [])
})

// ---- 过程 ----
const keeper = async (tabs, { active = tabs.length, limit = 2, ask = async () => true, isOn = () => true } = {}) => {
  const { TabKeeper } = await load()
  const made = { tabs, active, asked: [], gone: [], timers: [] }
  made.keeper = new TabKeeper({
    asking: () => made.onAsking?.(),
    limit: typeof limit === 'function' ? limit : () => limit, isOn, tabs: () => made.tabs, active: () => made.active,
    isIdle: id => { made.asked.push(id); return ask(id, made) },
    discard: id => { made.gone.push(id); made.tabs = made.tabs.map(tab => tab.id === id ? { ...tab, isLive: false } : tab) },
    later: (run, ms) => { made.timers.push(ms); const timer = setTimeout(run, ms > 100 ? 20 : 0); return () => clearTimeout(timer) }
  })
  return made
}

test('only as many pages go as needed', async () => {
  const made = await keeper(pages(6), { limit: 3 })
  await made.keeper.check()
  assert.deepEqual([made.asked, made.gone], [[1, 2, 3], [1, 2, 3]])
  await made.keeper.check()
  assert.deepEqual(made.gone, [1, 2, 3])
})

test('nothing happens while no extension is on', async () => {
  const made = await keeper(pages(8), { isOn: () => false })
  await made.keeper.check()
  assert.deepEqual([made.asked, made.gone], [[], []])
})

test('a page that says no, fails or does not answer stays and the next one goes', async () => {
  const made = await keeper(pages(8), { limit: 7, ask: id => id === 1 ? Promise.resolve(false) : id === 2 ? Promise.reject(new Error()) :
    id === 3 ? new Promise(() => {}) : Promise.resolve(true) })
  await made.keeper.check()
  assert.deepEqual([made.asked, made.gone], [[1, 2, 3, 4], [4]])
})

test('what happens while a page is asked counts', async () => {
  const changes = [
    made => { made.active = 1 },
    made => { made.tabs = made.tabs.filter(tab => tab.id !== 1) },
    made => { made.tabs = made.tabs.map(tab => tab.id === 1 ? { ...tab, hasUnsaved: true } : tab) },
    // 换了网页，回答说的是上一个
    made => { made.tabs = made.tabs.map(tab => tab.id === 1 ? { ...tab, version: 'other' } : tab) }
  ]
  for (const change of changes) {
    const made = await keeper(pages(5), { limit: 4, ask: async (id, state) => { if (id === 1) change(state); return true } })
    await made.keeper.check()
    assert.equal(made.gone.includes(1), false, String(change))
  }
})

test('a page found to ask to be warned stays while there is room for it, and goes once there is not', async () => {
  const mark = (id, state) => { state.tabs = state.tabs.map(tab => tab.id === id ? { ...tab, isWarned: true } : tab); return Promise.resolve(true) }
  const room = await keeper(pages(5), { limit: 4, ask: (id, state) => id === 1 ? mark(id, state) : Promise.resolve(true) })
  await room.keeper.check()
  assert.deepEqual(room.gone, [2])
  const full = await keeper(pages(7, each([2, 3, 4], { isWarned: true })), { limit: 6, ask: mark })
  await full.keeper.check()
  assert.deepEqual(full.gone, [1])
})

// 空白框架里的编辑器问了才知道。占着位置的网页平时不会被问，所以要先问它们
const strong = (id, state) => { state.tabs = state.tabs.map(tab => tab.id === id ? { ...tab, hasUnsaved: true } : tab); return Promise.resolve(false) }
test('a page found to hold an editor does not take a place of an older page', async () => {
  for (const extra of [{ isWarned: true }, { hasPlayed: true }]) {
    const count = extra.isWarned ? 3 : 2
    const editors = upTo(count).map(id => id + 1)
    const made = await keeper(pages(8, each([1, ...editors], extra)), { limit: 7, ask: (id, state) => editors.includes(id) ? strong(id, state) : Promise.resolve(true) })
    await made.keeper.check()
    assert.equal(made.gone.includes(1), false, JSON.stringify(extra))
    assert.deepEqual(made.gone, [count + 2])
  }
})

test('a page only found to ask to be warned when it is asked gets the same chance', async () => {
  const made = await keeper(pages(8, each([2, 3, 4], { isWarned: true })), { limit: 7, ask: (id, state) => {
    if (id !== 1) return id < 5 ? strong(id, state) : Promise.resolve(true)
    state.tabs = state.tabs.map(tab => tab.id === 1 ? { ...tab, isWarned: true } : tab)
    return Promise.resolve(true)
  } })
  await made.keeper.check()
  assert.deepEqual(made.gone, [5])
})

test('the pages in those places are asked once, and only when a page would go for want of one', async () => {
  const plain = await keeper(pages(8, each([5, 6], { isWarned: true })), { limit: 7 })
  await plain.keeper.check()
  assert.deepEqual([plain.asked, plain.gone], [[1], [1]])
  const full = await keeper(pages(9, each(upTo(5), { isWarned: true })), { limit: 7 })
  await full.keeper.check()
  assert.deepEqual([full.asked, full.gone], [[3, 4, 5, 1, 2], [1, 2]])
  // 没有回答时照旧占着位置
  const silent = await keeper(pages(8, each(upTo(4), { isWarned: true })), { limit: 7, ask: id => id === 1 ? Promise.resolve(true) : new Promise(() => {}) })
  await silent.keeper.check()
  assert.deepEqual(silent.gone, [1])
})

test('ten pages stay open while memory is plentiful, five while it is short or not known', async () => {
  const { tabLimit } = await load()
  const GB = 1024 * 1024
  assert.deepEqual([4 * GB, 2.1 * GB, 1.8 * GB, 0.6 * GB, 0, NaN].map(tabLimit), [10, 10, 5, 5, 5, 5])
})

test('pages go only until there is enough memory again', async () => {
  let limit = 5
  const made = await keeper(pages(12), { limit: () => limit, ask: async id => { if (id === 4) limit = 10; return true } })
  await made.keeper.check()
  assert.deepEqual(made.gone, [1, 2, 3])
})

test('pages that only might hold something stay within the caps even when memory is short', async () => {
  const tabs = pages(50).map(tab => ({ ...tab, isWarned: tab.id % 2 === 0, hasPlayed: tab.id % 3 === 0 }))
  const made = await keeper(tabs, { limit: 5 })
  await made.keeper.check()
  // 最近的 3 个 48 49 50，等待提醒的 46 48 50，播放过的 45 48
  assert.deepEqual(made.tabs.filter(tab => tab.isLive).map(tab => tab.id), [45, 46, 48, 49, 50])
})

test('a page that no longer holds an editor is asked again at the next check', async () => {
  const holding = new Set()
  let hasEditor = true
  const made = await keeper(pages(5), { limit: 4, ask: async id => {
    if (id === 1 && hasEditor) { holding.add(1); made.tabs = made.tabs.map(tab => tab.id === 1 ? { ...tab, hasUnsaved: true } : tab); return false }
    return true
  } })
  made.onAsking = () => { if (holding.delete(1)) made.tabs = made.tabs.map(tab => tab.id === 1 ? { ...tab, hasUnsaved: false } : tab) }
  await made.keeper.check()
  assert.deepEqual(made.gone, [2])
  hasEditor = false
  made.tabs = made.tabs.concat([page(6)])
  made.active = 6
  await made.keeper.check()
  assert.deepEqual(made.gone, [2, 1])
})

test('checks do not run side by side, and one asked for meanwhile runs afterwards', async () => {
  let release
  const made = await keeper(pages(4), { limit: 3, ask: () => new Promise(resolve => { release = resolve }) })
  const first = made.keeper.check()
  made.tabs = [...made.tabs, page(5)]
  made.active = 5
  const second = made.keeper.check()
  assert.deepEqual(made.asked, [1])
  release(true)
  await new Promise(resolve => setTimeout(resolve))
  release(true)
  await Promise.all([first, second])
  assert.deepEqual(made.gone, [1, 2])
})

test('switching quickly asks for one check after a pause', async () => {
  const made = await keeper(pages(5), { limit: 3 })
  made.keeper.soon()
  made.keeper.soon()
  made.keeper.soon()
  await new Promise(resolve => setTimeout(resolve, 80))
  assert.deepEqual(made.gone, [1, 2])
  assert.deepEqual(made.asked, [1, 2])
})

// 网页能不停地报告。每次都重新计时的话，所有标签页都不再检查
test('a page that keeps reporting does not put the check off, switching tabs does', async () => {
  const { TabKeeper } = await load()
  const timers = []
  const asks = []
  const made = new TabKeeper({ asking() {}, limit: () => 2, isOn: () => true, tabs: () => { asks.push(1); return [] }, active: () => 1,
    isIdle: async () => true, discard() {}, later: run => { const timer = { run, isOff: false }; timers.push(timer); return () => { timer.isOff = true } } })
  made.marked()
  made.marked()
  assert.deepEqual(timers.map(item => item.isOff), [false])
  made.soon()
  made.marked()
  assert.deepEqual(timers.map(item => item.isOff), [true, false])
  timers[1].run()
  assert.equal(asks.length, 1)
  // 检查过之后，新的报告又会安排一次
  made.marked()
  assert.equal(timers.length, 3)
  made.stop()
  assert.equal(timers[2].isOff, true)
  made.marked()
  assert.equal(timers.length, 4)
})

// ---- 网页里有什么会丢失 ----
const work = async () => {
  const { PageWork } = await load()
  const clock = { now: 1e12 }
  return { clock, page: new PageWork(() => clock.now) }
}
const NEW = 'new', OLD = 'returning', AGAIN = 'reloaded'

test('input marks a page until another page is opened', async () => {
  const { page } = await work()
  assert.equal(page.hasUnsaved, false)
  page.edited()
  assert.equal(page.hasUnsaved, true)
  page.committed(NEW, true)
  assert.equal(page.hasUnsaved, false)
})

test('going back to pages after input marks them again, for as long as the web view lives', async () => {
  const { page } = await work()
  page.edited()
  page.committed(NEW, true)
  page.committed(NEW, true)
  page.committed(OLD, true)
  assert.equal(page.hasUnsaved, true)
  page.committed(OLD, true)
  assert.equal(page.hasUnsaved, true)
  page.committed(NEW, true)
  assert.equal(page.hasUnsaved, false)
  const clean = (await work()).page
  clean.committed(NEW, true)
  clean.committed(OLD, true)
  assert.equal(clean.hasUnsaved, false)
})

test('asking to be warned is a mark of its own, and comes back when going back', async () => {
  const { page } = await work()
  page.warned()
  assert.deepEqual([page.isWarned, page.hasUnsaved], [true, false])
  page.committed(NEW, true)
  assert.equal(page.isWarned, false)
  page.committed(OLD, true)
  assert.deepEqual([page.isWarned, page.hasUnsaved], [true, false])
})

test('media played partway in any frame counts until every frame says otherwise or another page is opened', async () => {
  const { page } = await work()
  assert.equal(page.hasPlayed(), false)
  page.played('a', true)
  page.played('b', true)
  page.played('a', false)
  assert.equal(page.hasPlayed(), true)
  page.played('b', false)
  assert.equal(page.hasPlayed(), false)
  page.played('a', true)
  page.committed(NEW, true)
  assert.equal(page.hasPlayed(), false)
  // 网页也能调用，不能让它占用很多内存
  for (let i = 0; i < 1000; i++) page.played('x' + i, true)
  assert.ok(page.frames.size <= 32)
})

test('the result of a POST request is known, also after going back to it', async () => {
  const { page } = await work()
  page.starting(true)
  page.committed(NEW, true)
  assert.equal(page.isPosted, true)
  page.starting(false)
  page.committed(NEW, true)
  assert.equal(page.isPosted, false)
  // 系统不一定报告后退的请求
  page.committed(OLD, true)
  assert.equal(page.isPosted, true)
  // POST 之后跳转到普通网页
  const other = (await work()).page
  other.starting(true)
  other.starting(false)
  other.committed(NEW, true)
  assert.equal(other.isPosted, false)
  // 上一次跳转的方式不能算到没有报告的下一次
  other.starting(true)
  other.committed(NEW, true)
  other.committed(NEW, true)
  assert.equal(other.isPosted, false)
})

test('a page that cannot be watched counts as changed, on every page after that too', async () => {
  const { page } = await work()
  page.unwatched()
  assert.equal(page.hasUnsaved, true)
  page.committed(NEW, true)
  assert.equal(page.hasUnsaved, true)
  // 网页脚本关闭
  const other = (await work()).page
  other.committed(NEW, false)
  assert.equal(other.hasUnsaved, true)
})

test('a page opened while nothing was watching stays until the next one, and counts again when going back to it', async () => {
  const { page } = await work()
  page.committed(NEW, false)
  page.committed(NEW, true)
  assert.equal(page.hasUnsaved, false)
  page.committed(OLD, true)
  assert.equal(page.hasUnsaved, true)
})

test('refreshing releases a page, whatever it held before', async () => {
  // 没有启用扩展时打开，启用时又标记了一次
  const { page } = await work()
  page.committed(NEW, false)
  page.edited()
  page.committed(AGAIN, true)
  assert.equal(page.hasUnsaved, false)
  page.warned()
  page.committed(AGAIN, true)
  assert.equal(page.isWarned, false)
  // 仍没有启用
  page.committed(AGAIN, false)
  assert.equal(page.hasUnsaved, true)
})

test('refreshing one page does not release the unwatched one behind it', async () => {
  const { page } = await work()
  page.committed(NEW, false)
  page.committed(NEW, false)
  page.committed(AGAIN, true)
  assert.equal(page.hasUnsaved, false)
  page.committed(OLD, true)
  assert.equal(page.hasUnsaved, true)
})

test('a refreshed page with no other in its history is not marked again when going back to it', async () => {
  const { page } = await work()
  page.committed(NEW, false, true)
  page.edited()
  page.warned()
  page.committed(AGAIN, true, true)
  page.committed(NEW, true)
  page.committed(OLD, true)
  assert.deepEqual([page.hasUnsaved, page.isWarned], [false, false])
})

test('refreshing the result of a POST request does not make it an ordinary page', async () => {
  const { page } = await work()
  page.starting(true)
  page.committed(NEW, true)
  page.starting(false)
  page.committed(AGAIN, true, true)
  assert.equal(page.isPosted, true)
})

test('what a page answers counts only until it is asked again', async () => {
  const { page } = await work()
  page.held()
  assert.equal(page.isHolding, true)
  assert.equal(page.hasUnsaved, false)
  page.asking()
  assert.equal(page.isHolding, false)
  page.held()
  page.committed(OLD, true)
  assert.deepEqual([page.isHolding, page.hasUnsaved], [false, false])
})

test('a page that loads or sends a form is busy, but not for ever', async () => {
  const { page, clock } = await work()
  assert.equal(page.isBusy(100), false)
  page.starting(false)
  assert.equal(page.isBusy(30), true)
  assert.equal(page.isBusy(100), false)
  clock.now += 61000
  assert.equal(page.isBusy(30), false)
  page.starting(true)
  assert.equal(page.isBusy(100), true)
  clock.now += 61000
  assert.equal(page.isBusy(100), true)
  clock.now += 300000
  assert.equal(page.isBusy(100), false)
  page.starting(true)
  page.committed(NEW, true)
  assert.equal(page.isBusy(100), false)
})

test('a page still counts as playing for a minute after its last sound', async () => {
  const { page, clock } = await work()
  assert.equal(page.isPlaying(false), false)
  page.sound(true)
  clock.now += 600000
  assert.equal(page.isPlaying(false), true)
  page.sound(false)
  clock.now += 59000
  assert.equal(page.isPlaying(false), true)
  clock.now += 2000
  assert.equal(page.isPlaying(false), false)
  // 没有声音，但媒体在播放
  assert.equal(page.isPlaying(true), true)
  clock.now += 59000
  assert.equal(page.isPlaying(false), true)
})

// ---- 网页里的脚本 ----
const watched = async () => {
  const { INPUT_BRIDGE, INPUT_WATCH } = await load()
  const page = vm.createContext({ calls: [], listeners: [] })
  vm.runInContext(`var window = globalThis; window.${INPUT_BRIDGE} = { edited(...given) { calls.push(given) } }
    window.addEventListener = (name, run, capture) => listeners.push({ name, run, capture });
    ${INPUT_WATCH}`, page)
  return { page, fire: (name, isTrusted = true, extra = {}) => page.listeners.filter(item => item.name === name).forEach(item => item.run({ type: name, isTrusted, composedPath: () => [], ...extra })) }
}

test('the first thing the user types, picks, pastes or drops is reported, once', async () => {
  for (const name of ['input', 'change', 'paste', 'drop', 'beforeinput', 'compositionstart']) {
    const { page, fire } = await watched()
    fire(name)
    fire(name)
    fire('input')
    assert.deepEqual(JSON.parse(JSON.stringify(page.calls)), [[]], name)
    assert.ok(page.listeners.every(item => item.capture === true))
  }
})

test('changes made by the page itself are not input', async () => {
  const { page, fire } = await watched()
  fire('input', false)
  assert.equal(page.calls.length, 0)
  fire('input')
  assert.equal(page.calls.length, 1)
})

test('a key that types a character is input, a shortcut or a movement key is not', async () => {
  for (const [event, expected] of [
    [{ key: 'a' }, 1], [{ key: '字' }, 1], [{ key: 'A', shiftKey: true }, 1], [{ key: '@', ctrlKey: true, altKey: true }, 1],
    [{ key: 'Unidentified' }, 1], [{ key: 'Process' }, 1], [{ key: 'Backspace' }, 1], [{ key: 'Enter' }, 1],
    [{ key: 'c', ctrlKey: true }, 0], [{ key: 'r', metaKey: true }, 0], [{ key: 'ArrowDown' }, 0], [{ key: 'Shift' }, 0], [{ key: 'Escape' }, 0]
  ]) {
    const { page, fire } = await watched()
    fire('keydown', true, event)
    assert.equal(page.calls.length, expected, JSON.stringify(event))
    fire('keydown', false, { key: 'a' })
    assert.equal(page.calls.length, expected)
  }
})

test('drawing on a canvas is input, moving over it or scrolling elsewhere is not', async () => {
  const on = tagName => ({ composedPath: () => [{ tagName }] })
  for (const [isTrusted, event, expected] of [
    [true, { buttons: 1, ...on('CANVAS') }, 1], [true, { buttons: 1, ...on('canvas') }, 1],
    [true, { buttons: 0, ...on('CANVAS') }, 0], [true, { buttons: 1, ...on('DIV') }, 0], [false, { buttons: 1, ...on('CANVAS') }, 0]
  ]) {
    const { page, fire } = await watched()
    fire('pointermove', isTrusted, event)
    assert.equal(page.calls.length, expected, JSON.stringify([isTrusted, event]))
  }
})

// TED、必应等在每个网页都登记，只为统计。与浏览器自己的规则相同：用户没有操作过的网页不算
const unloading = async hasBeenActive => {
  const { INPUT_BRIDGE, UNLOAD_WATCH } = await load()
  const page = vm.createContext({ calls: [], edits: [], added: [], navigator: hasBeenActive === undefined ? {} : { userActivation: { hasBeenActive } } })
  vm.runInContext(`var window = globalThis; window.${INPUT_BRIDGE} = { edited() { edits.push(1) }, warned() { calls.push(1) } };
    class EventTarget { addEventListener(...given) { added.push([this, ...given]); return 'made' } }
    globalThis.EventTarget = EventTarget; var target = new EventTarget(); var native = EventTarget.prototype.addEventListener;
    window.addEventListener = native; ${UNLOAD_WATCH}`, page)
  const run = text => vm.runInContext(text, page)
  return { page, run, warn: () => run("target.addEventListener('beforeunload', 1)"),
    fire: (type, isTrusted = true) => page.added.filter(([, name]) => name === type).forEach(([, , listen]) => listen({ type, isTrusted })) }
}

test('a page that asks to be warned before it closes is kept once the user has used it', async () => {
  for (const type of ['click', 'keydown']) {
    const { page, warn, fire } = await unloading(false)
    fire(type)
    assert.equal(page.calls.length, 0)
    page.navigator.userActivation.hasBeenActive = false
    warn()
    assert.equal(page.calls.length, 0, 'nobody has touched it')
    fire(type, false)
    assert.equal(page.calls.length, 0)
    fire(type)
    fire(type)
    assert.deepEqual([page.calls.length, page.edits.length], [1, 0], 'not input')
  }
  // 操作之后才登记；不知道有没有操作过
  for (const active of [true, undefined]) {
    const { page, warn } = await unloading(active)
    warn()
    warn()
    assert.equal(page.calls.length, 1)
  }
})

// 拖动、网页拦下的触摸没有 click，所以丢弃前还要再看一次用户有没有操作过
test('a page that asks to be warned says so, without showing up in lists', async () => {
  const { run, warn } = await unloading(false)
  assert.equal(run('window.starreachWarns'), undefined)
  run("native.call(target, 'beforeunload', 1)")
  assert.equal(run('window.starreachWarns'), undefined, 'an extension listens with the original')
  warn()
  warn()
  assert.equal(run('window.starreachWarns === true && !Object.keys(window).includes("starreachWarns")'), true)
})

test('watching for the warning does not change how listeners are added', async () => {
  const { page, run } = await unloading(true)
  const before = page.added.length
  assert.equal(run("target.addEventListener('scroll', 1, true)"), 'made')
  assert.deepEqual([page.added.length, page.calls.length], [before + 1, 0])
  assert.equal(run('(([self, ...rest]) => self === target && rest.join() === "scroll,1,true")(added.at(-1))'), true)
  assert.equal(run('EventTarget.prototype.addEventListener.name === native.name && EventTarget.prototype.addEventListener.length === native.length'), true)
  const plain = vm.createContext({})
  vm.runInContext('var window = globalThis; class T { addEventListener() {} } globalThis.EventTarget = T; var native = T.prototype.addEventListener;' + (await load()).UNLOAD_WATCH, plain)
  assert.equal(vm.runInContext('T.prototype.addEventListener === native', plain), true)
})

test('a page is asked before it goes, and so are its frames', async () => {
  const { IDLE_CHECK } = await load()
  const ask = setup => vm.runInContext(IDLE_CHECK, vm.createContext(Object.assign(vm.createContext({}), setup)))
  const frame = (extra = {}, frames = []) => ({ onbeforeunload: null, length: frames.length, ...frames, ...extra })
  const main = (extra, frames = []) => { const made = frame({ starreachWatched: true, ...extra }, frames); made.window = made; return made }
  assert.equal(ask(main()), 1)
  // 打开时还没有启用扩展，不知道有没有输入
  assert.equal(ask(main({ starreachWatched: undefined })), 0)
  // 0 不能丢弃，1 可以，2 用户操作过而且登记了 beforeunload
  assert.equal(ask(main({ onbeforeunload: () => {} })), 2)
  const used = hasBeenActive => ({ onbeforeunload: () => {}, navigator: { userActivation: { hasBeenActive } } })
  assert.deepEqual([ask(main(used(true))), ask(main(used(false)))], [2, 1])
  // 用 addEventListener 登记的，由 UNLOAD_WATCH 记在网页上
  const warned = hasBeenActive => ({ starreachWarns: true, navigator: { userActivation: { hasBeenActive } } })
  assert.deepEqual([ask(main(warned(true))), ask(main(warned(false)))], [2, 1])
  assert.equal(ask(main({}, [frame(), frame({}, [frame({ onbeforeunload: () => {} })])])), 2)
  // 空白框架里不运行监听输入的脚本，里面有能编辑的内容就当作改过
  const doc = (designMode, found) => ({ designMode, querySelector: () => found ? {} : null })
  assert.equal(ask(main({}, [frame({ document: doc('on', false) })])), 0)
  assert.equal(ask(main(used(true), [frame({ document: doc('on', false) })])), 0, 'the stronger reason')
  assert.equal(ask(main({}, [frame({}, [frame({ document: doc('off', true) })])])), 0)
  assert.equal(ask(main({}, [frame({ document: doc('off', false) })])), 1)
  assert.equal(ask(main({}, [frame({ document: doc('on', true), starreachWatched: true })])), 1)
  // 别的网站的框架读不到，由框架自己的脚本报告
  const foreign = new Proxy({}, { get: () => { throw new Error('cross-origin') } })
  assert.equal(ask(main({}, [foreign, frame()])), 1)
  assert.equal(ask(main({}, [foreign, frame({ onbeforeunload: () => {} })])), 2)
})

// ---- 播放到一半的媒体 ----
const playing = async (extra = {}, hasBeenActive = true) => {
  const { INPUT_BRIDGE, MEDIA_WATCH } = await load()
  const page = vm.createContext({ told: [], navigator: { userActivation: { hasBeenActive } } })
  vm.runInContext(`var window = globalThis;
    class EventTarget {
      constructor() { this.heard = [] }
      addEventListener(name, run, capture) { this.heard.push({ name, run, capture }) }
      emit(name) { for (const item of [...this.heard]) if (item.name === name) item.run({ type: name, target: this }) }
    }
    class HTMLMediaElement extends EventTarget {
      constructor(set) { super(); Object.assign(this, { currentTime: 0, ended: false, loop: false, muted: false, isConnected: true, played: { length: 1 } }, set) }
      play() { return 'promise' }
    }
    globalThis.EventTarget = EventTarget; globalThis.HTMLMediaElement = HTMLMediaElement;
    var root = new EventTarget(); window.addEventListener = (...given) => root.addEventListener(...given);
    var native = HTMLMediaElement.prototype.play;
    var make = set => new HTMLMediaElement(set);
    // 事件先经过窗口，再到元素；不在网页里的元素只有后一步
    var emit = (media, name) => { if (media.isConnected) for (const item of [...root.heard]) if (item.name === name && item.capture) item.run({ type: name, target: media }); media.emit(name) };
    window.${INPUT_BRIDGE} = { played: (frame, isPartway) => told.push([frame, isPartway]) };
    ${MEDIA_WATCH}`, page)
  const media = page.make(extra)
  return { page, media, told: () => page.told.map(([, isPartway]) => isPartway),
    at: (time, name = 'timeupdate', on = media) => { on.currentTime = time; page.emit(on, name) } }
}

test('media played past a few seconds is reported once, and not any more when it ends or is replaced', async () => {
  for (const end of [run => { run.media.ended = true; run.at(90, 'ended') }, run => run.at(0, 'emptied'), run => run.at(0, 'seeked')]) {
    const run = await playing()
    run.at(0, 'playing')
    run.at(2.9)
    assert.deepEqual(run.told(), [])
    run.at(3.5)
    run.at(4)
    run.at(4, 'pause')
    assert.deepEqual(run.told(), [true])
    end(run)
    assert.deepEqual(run.told(), [true, false])
    assert.equal(new Set(run.page.told.map(([frame]) => frame)).size, 1)
  }
})

test('a silent loop, and media the page only moved to a position, do not count', async () => {
  for (const extra of [{ loop: true, muted: true }, { played: { length: 0 } }]) {
    const run = await playing(extra)
    run.at(0, 'playing')
    run.at(8)
    assert.deepEqual(run.told(), [])
  }
  for (const extra of [{ loop: true }, { muted: true }]) {
    const run = await playing(extra)
    run.at(0, 'playing')
    run.at(8)
    assert.deepEqual(run.told(), [true])
  }
})

// 自动播放的无声视频，多半是广告
test('silent media counts only once the user has used its frame', async () => {
  const run = await playing({ muted: true }, false)
  run.at(0, 'playing')
  run.at(8)
  assert.deepEqual(run.told(), [])
  run.page.navigator.userActivation.hasBeenActive = true
  run.at(9)
  assert.deepEqual(run.told(), [true])
  const heard = await playing({}, false)
  heard.at(8, 'playing')
  assert.deepEqual(heard.told(), [true])
  // 不知道有没有操作过
  const unknown = await playing({ muted: true }, undefined)
  unknown.at(8, 'playing')
  assert.deepEqual(unknown.told(), [true])
})

test('media that was never put into the page is seen when it is played', async () => {
  const run = await playing({ isConnected: false })
  assert.equal(run.media.play(), 'promise')
  run.at(5)
  assert.deepEqual(run.told(), [true])
  assert.equal(vm.runInContext('HTMLMediaElement.prototype.play.name === native.name', run.page), true)
})

test('media taken out of the page does not count, others in it still do', async () => {
  const run = await playing()
  run.at(0, 'playing')
  run.at(5)
  const other = run.page.make({})
  run.at(5, 'playing', other)
  run.media.isConnected = false
  run.at(5, 'pause')
  assert.deepEqual(run.told(), [true])
  other.isConnected = false
  run.at(5, 'pause', other)
  run.at(5, 'timeupdate', other)
  assert.deepEqual(run.told(), [true, false])
})

test('a frame that goes away takes its media with it, and brings it back when shown again', async () => {
  const run = await playing()
  run.at(5, 'playing')
  run.page.root.emit('pagehide')
  assert.deepEqual(run.told(), [true, false])
  run.page.root.emit('pageshow')
  assert.deepEqual(run.told(), [true, false, true])
})

test('a frame that is watched says so, without showing up in lists', async () => {
  const { page } = await watched()
  assert.equal(vm.runInContext('window.starreachWatched === true && !Object.keys(window).includes("starreachWatched")', page), true)
})

test('a page left open when the bridge is taken away goes on working', async () => {
  const gone = () => { throw new Error('removed') }
  const input = await watched()
  input.page.starreachInput.edited = gone
  input.fire('input')
  const { page, run } = await unloading(true)
  page.starreachInput.warned = gone
  assert.equal(run("target.addEventListener('beforeunload', 1)"), 'made')
  const media = await playing()
  media.page.starreachInput.played = gone
  media.at(8, 'playing')
})

test('the scripts do nothing without their bridge', async () => {
  const { INPUT_WATCH, MEDIA_WATCH } = await load()
  for (const script of [INPUT_WATCH, MEDIA_WATCH]) vm.runInContext('var window = globalThis;' + script, vm.createContext({}))
})

// ---- 接到界面上 ----
const flat = name => source(name).replace(/\s+/g, ' ')
const cut = (text, start) => {
  const open = text.indexOf('{', start)
  let depth = 0
  for (let i = open; i < text.length; i++) {
    if (text[i] === '{') depth++
    if (text[i] === '}' && --depth === 0) return text.slice(0, i + 1)
  }
}
// 取出组件里的一个方法或事件处理，用假的组件运行
const method = (file, name, globals = {}) => {
  const text = source(file)
  const at = text.search(new RegExp('^  private (async )?' + name + '\\(', 'm'))
  assert.ok(at >= 0, name)
  const body = cut(text.slice(at), text.slice(at).search(/\)(: [^\n]*)? \{\n/))
  const made = stripTypeScriptTypes('class Made {' + body + '}')
  return new Function(...Object.keys(globals), made + `;return Made.prototype.${name}`)(...Object.values(globals))
}
const inPane = (name, self, globals) => {
  const text = source('components/WebPane.ets')
  const at = text.indexOf('      .' + name + '(')
  assert.ok(at >= 0, name)
  const from = at + name.length + 8
  const body = stripTypeScriptTypes('const made = ' + cut(text.slice(from), text.slice(from).indexOf('=>')))
  return new Function(...Object.keys(globals), 'return function () {' + body + '; return made }')(...Object.values(globals)).call(self)
}
class WebviewController {}
const webview = { WebviewController, MediaPlaybackState: { PLAYING: 2 } }
const ENUMS = { WebNavigationType: { UNKNOWN: 0, MAIN_FRAME_NEW_ENTRY: 1, MAIN_FRAME_EXISTING_ENTRY: 2 },
  ConnectionSignal: { Unconfirmed: 0 }, isWebAddress: address => /^https?:/.test(address) }
const SITE = 'https://site.test/a'
const tabOf = async (extra = {}) => {
  const { PageWork } = await load()
  const tab = { id: 1, address: SITE, source: SITE, attached: true, progress: 100, rendererVersion: 0, navigationVersion: 0, openerId: 0,
    lastUsedAt: 1, error: '', blockedThreatUrl: '', rendererExited: false, canBack: true, canForward: true, work: new PageWork(),
    controller: { getUrl: () => tab.address, serializeWebState: () => new Uint8Array(100), runJavaScript: async () => '1',
      getMediaPlaybackState: () => 0 }, ...extra }
  return tab
}
const browserOf = tab => ({ tabs: [tab], active: 9, screen: 'web', askingTab: 0, passwordTab: 0, downloadTabs: new Map(),
  setPasswordField() {}, changed() {}, secureOrigin: () => '', defaultSiteDecision: () => 'allow', siteDecision: () => 'allow', sitePermissions: [] })

test('what the page reports reaches the tab, unless its web view was replaced', async () => {
  const text = source('components/WebPane.ets')
  const InputBridge = new Function(stripTypeScriptTypes(cut(text, text.indexOf('class InputBridge')).slice(text.indexOf('class InputBridge'))) + ';const FRAME_NAME_LENGTH = 20;return InputBridge')()
  for (const isStale of [false, true]) {
    const tab = await tabOf()
    let bridge, names, checks = 0
    tab.controller.registerJavaScriptProxy = (made, name, methods) => { bridge = made; names = methods }
    method('components/WebPane.ets', 'watchInput', { InputBridge, INPUT_BRIDGE: 'x' }).call({ tab, isStale: () => isStale, onMarked: () => { checks++ } })
    assert.deepEqual(names, ['edited', 'warned', 'played'])
    bridge.warned()
    bridge.played('a', true)
    bridge.played('b', false)
    // 超出数量的旧网页现在就丢弃，不等到下次打开网页、内存最紧张的时候
    assert.equal(checks, isStale ? 0 : 2)
    assert.deepEqual([tab.work.isWarned, tab.work.hasPlayed(), tab.work.hasUnsaved], [!isStale, !isStale, false])
    const shown = await live(tab)
    assert.deepEqual([shown.isWarned, shown.hasPlayed], [!isStale, !isStale])
    bridge.edited()
    assert.equal(tab.work.hasUnsaved, !isStale)
  }
})

const watchingPane = async (extra = {}) => {
  const calls = []
  const tab = await tabOf(extra)
  tab.controller.registerJavaScriptProxy = (made, name) => { calls.push('add ' + name) }
  tab.controller.deleteJavaScriptRegister = name => { calls.push('remove ' + name) }
  const names = { INPUT_SCRIPT: 'input', UNLOAD_SCRIPT: 'unload', MEDIA_SCRIPT: 'media', INPUT_BRIDGE: 'x', InputBridge: class {} }
  const pane = { tab, documentScripts: [], hasExtensionScripts: false, isWatching: false, isStale: () => false, onMarked() {} }
  for (const name of ['watchInput', 'unwatchInput', 'showScripts']) pane[name] = method('components/WebPane.ets', name, names)
  return { tab, pane, calls }
}
test('nothing is put into pages until an extension is enabled, and nothing stays after it is not', async () => {
  const { tab, pane, calls } = await watchingPane()
  pane.showScripts([], false)
  assert.deepEqual([pane.documentScripts, calls, tab.work.hasUnsaved], [[], [], false])
  pane.showScripts([], true)
  assert.deepEqual([pane.documentScripts, calls], [['input', 'unload', 'media'], ['add x']])
  // 登记监听的脚本在扩展之后：扩展用的是改写之前的
  pane.showScripts(['own'], true)
  assert.deepEqual([pane.documentScripts, pane.hasExtensionScripts, calls], [['input', 'own', 'unload', 'media'], true, ['add x']])
  pane.showScripts([], false)
  assert.deepEqual([pane.documentScripts, pane.hasExtensionScripts, calls], [[], false, ['add x', 'remove x']])
  assert.match(flat('components/WebPane.ets'), /@State private documentScripts: ScriptItem\[\] = \[\];/)
})

test('a page open while watching starts or stops is kept until another page is opened', async () => {
  for (const isWatched of [true, false]) {
    const { tab, pane } = await watchingPane()
    pane.isWatching = !isWatched
    pane.showScripts([], isWatched)
    assert.equal(tab.work.hasUnsaved, true)
    tab.work.committed(NEW, true)
    assert.equal(tab.work.hasUnsaved, false)
  }
  // 还没有网页的组件，由 onControllerAttached 注册
  const { tab, pane, calls } = await watchingPane({ attached: false })
  pane.showScripts([], true)
  assert.deepEqual([calls, tab.work.hasUnsaved, pane.isWatching], [[], false, true])
  // 标签页换了组件
  const old = await watchingPane()
  old.pane.isStale = () => true
  old.pane.showScripts([], true)
  assert.deepEqual([old.calls, old.tab.work.hasUnsaved], [[], false])
})

test('a tab opened again announces its page before restoring it', async () => {
  const calls = []
  const tab = await tabOf({ savedState: new Uint8Array(1), isRestoring: true })
  tab.work.starting = isPost => { calls.push('work ' + isPost) }
  tab.controller.restoreWebState = () => { calls.push('restore') }
  tab.controller.loadUrl = url => { calls.push('load ' + url) }
  let late
  const pane = { tab, hasNavigated: false, isStale: () => false, extensions: { starting: url => { calls.push('starting ' + url) } } }
  method('components/WebPane.ets', 'restore', { RESTORE_TIMEOUT_MS: 1, setTimeout: run => { late = run } }).call(pane)
  assert.deepEqual(calls, ['starting ' + SITE, 'work false', 'restore'])
  // 没有恢复成时仍要直接打开
  late()
  assert.equal(calls.at(-1), 'load ' + SITE)
})

test('the ad count is ready also when the page changed its address while loading', async () => {
  const START = SITE, MOVED = 'https://site.test/moved'
  for (const [ended, now, isReady] of [[START, START, true], [START, MOVED, true], [MOVED, MOVED, true], ['https://site.test/older', MOVED, false]]) {
    const tab = await tabOf({ adReportReady: true })
    tab.controller.getUrl = () => now
    tab.controller.getTitle = () => 'title'
    const loaded = [], redrawn = []
    const pane = { tab, isStale: () => false, isCurrentPage: url => url === now, clearPendingError() {}, onPasswordField() {}, onNavigating() {}, updateNavigation() {}, onChanged() { redrawn.push(tab.adReportReady) },
      updateConnection() {}, onLoaded() { loaded.push(tab.address) }, injectPasswordScript() {}, forgetEngineCertificates() {}, adBlocking: false }
    inPane('onPageBegin', pane, ENUMS)({ url: START })
    assert.equal(tab.adReportReady, false)
    inPane('onPageEnd', pane, ENUMS)({ url: ended })
    assert.equal(tab.adReportReady, isReady, ended + ' ' + now)
    // 标题和地址只跟着现在的网页
    assert.equal(loaded.length, ended === now ? 1 : 0)
    if (isReady && ended !== now) assert.deepEqual(redrawn, [true])
  }
})

test('the toolbar can reload a page whose renderer is gone, like the button on the page', async () => {
  const went = []
  const navigate = method('components/Browser.ets', 'navigate', ENUMS)
  const run = (tab, command) => navigate.call({ inlineSearch: () => false, selected: () => tab, go: url => { went.push(url) }, returnTabToHome() {} }, command)
  const gone = await tabOf({ attached: false, rendererExited: true, error: '网页暂不可用' })
  assert.equal(run(gone, 'refresh'), true)
  assert.deepEqual(went, [SITE])
  assert.equal(run(gone, 'forward'), false)
  // 首页和还没打开的标签页没有可以刷新的
  assert.equal(run(await tabOf({ attached: false }), 'refresh'), false)
  assert.deepEqual(went, [SITE])
  // 按钮在没有网页时是禁用的
  const buttons = source('components/Browser.ets').match(/LoadAction\(\{[^}]*\}/g)
  assert.equal(buttons.length, 2)
  for (const button of buttons) assert.match(button, /attached: this\.selected\(\)\.attached \|\| this\.selected\(\)\.rendererExited,/)
})

test('opening the file picker counts as input, even when the page never shows its file field', async () => {
  const tab = await tabOf()
  const pick = method('components/Browser.ets', 'handleFileSelector', ENUMS)
  const event = { result: { handleFileList() {} } }
  // 没有打开选择文件的界面
  assert.equal(pick.call({ ...browserOf(tab), active: 5 }, tab, event), true)
  assert.equal(tab.work.hasUnsaved, false)
  assert.equal(pick.call({ ...browserOf(tab), active: 1 }, tab, event), false)
  assert.equal(tab.work.hasUnsaved, true)
})

const live = async (tab, globals = {}) => method('components/Browser.ets', 'liveTab', { ...ENUMS, webview, ...globals }).call(browserOf(tab), tab)
test('a page without an address, that loads, sends or plays is described as such', async () => {
  const plain = await live(await tabOf())
  assert.deepEqual([plain.canReload, plain.isBusy, plain.isPlaying, plain.hasUnsaved, plain.isPosted, plain.isLive], [true, false, false, false, false, true])
  for (const address of ['', 'about:blank', 'blob:https://site.test/1', 'data:text/html,x']) assert.equal((await live(await tabOf({ address }))).canReload, false, address)
  const loading = await tabOf({ progress: 40 })
  loading.work.starting(false)
  assert.equal((await live(loading)).isBusy, true)
  const sending = await tabOf()
  sending.work.starting(true)
  assert.equal((await live(sending)).isBusy, true)
  const quiet = await tabOf()
  quiet.work.sound(true)
  quiet.work.sound(false)
  assert.equal((await live(quiet)).isPlaying, true)
})

const idle = async tab => method('components/Browser.ets', 'isIdle', await load()).call(browserOf(tab), 1)
test('a page that shows another address than its tab, or does not agree, stays', async () => {
  assert.equal(await idle(await tabOf()), true)
  const tab = await tabOf()
  tab.controller.getUrl = () => 'https://site.test/previous'
  assert.equal(await idle(tab), false)
  const warned = await tabOf()
  warned.controller.runJavaScript = async () => '0'
  assert.deepEqual([await idle(warned), warned.work.isWarned], [false, false])
  warned.work.committed(NEW, true)
  // 可以丢弃，但要记下来，由数量上限决定
  warned.controller.runJavaScript = async () => '2'
  assert.deepEqual([await idle(warned), warned.work.isWarned], [true, true])
  assert.equal(await idle(await tabOf({ attached: false, rendererExited: true })), true)
})

test('a page that says no is remembered until it changes, and so is one that asks to be warned', async () => {
  for (const [answer, before] of [['0', [true, false]], ['2', [false, true]]]) {
    const tab = await tabOf()
    tab.controller.runJavaScript = async () => answer
    await idle(tab)
    assert.deepEqual([tab.work.isHolding, tab.work.isWarned], before)
    tab.work.committed(NEW, true)
    assert.deepEqual([tab.work.isHolding, tab.work.hasUnsaved, tab.work.isWarned], [false, false, false])
    // 回答说的是上一个网页
    tab.controller.runJavaScript = async () => { tab.navigationVersion++; return answer }
    await idle(tab)
    assert.deepEqual([tab.work.isHolding, tab.work.hasUnsaved, tab.work.isWarned], [false, false, false])
  }
  const silent = await tabOf()
  silent.controller.runJavaScript = async () => ''
  assert.deepEqual([await idle(silent), silent.work.hasUnsaved], [false, false])
})

test('the limit follows the memory the system has left', async () => {
  const globals = await load()
  const limitWith = getSystemMemInfo => method('components/Browser.ets', 'liveLimit', { ...globals, hidebug: { getSystemMemInfo } }).call({})
  assert.equal(limitWith(() => ({ availableMem: 3000000n })), 10)
  assert.equal(limitWith(() => ({ availableMem: 1000000n })), 5)
  assert.equal(limitWith(() => { throw new Error() }), 5)
  assert.match(source('components/Browser.ets'), /limit: \(\): number => this\.liveLimit\(\),/)
})

const discard = async tab => { method('components/Browser.ets', 'discard', { webview, ...await load() }).call(browserOf(tab), 1) }
test('a discarded page is remembered up to 512 KB, a larger one is opened by its address', async () => {
  for (const [size, isKept] of [[1, true], [512 * 1024, true], [512 * 1024 + 1, false], [0, false]]) {
    const tab = await tabOf()
    tab.controller.serializeWebState = () => new Uint8Array(size)
    const { controller, work } = tab
    work.edited()
    await discard(tab)
    assert.deepEqual([tab.isRestoring, tab.savedState?.length, tab.canBack], [isKept, isKept ? size : undefined, isKept], String(size))
    assert.deepEqual([tab.id, tab.address, tab.source, tab.rendererVersion], [1, SITE, '', 1])
    assert.notEqual(tab.controller, controller)
    assert.equal(tab.work.hasUnsaved, false)
  }
})

const restoring = async (extra = {}, restoreWebState = () => {}) => {
  const timers = [], loaded = []
  const tab = await tabOf({ isRestoring: true, savedState: new Uint8Array(3), ...extra })
  tab.controller.restoreWebState = restoreWebState
  tab.controller.loadUrl = url => loaded.push(url)
  const pane = { tab, hasNavigated: false, restoreTimer: -1, isStale: () => false }
  method('components/WebPane.ets', 'restore', { setTimeout: (run, ms) => { timers.push([run, ms]); return 1 }, clearTimeout() {}, RESTORE_TIMEOUT_MS: 3000 }).call(pane)
  return { tab, pane, loaded, fire: () => timers.forEach(([run]) => run()) }
}
test('a page that does not come back from its saved state is opened by its address', async () => {
  const dead = await restoring()
  assert.deepEqual(dead.loaded, [])
  dead.fire()
  assert.deepEqual(dead.loaded, [SITE])
  const fine = await restoring()
  fine.pane.hasNavigated = true
  fine.fire()
  assert.deepEqual(fine.loaded, [])
  // 等的时候又被丢弃
  const gone = await restoring()
  gone.pane.isStale = () => true
  gone.fire()
  assert.deepEqual(gone.loaded, [])
  const failed = await restoring({}, () => { throw new Error('too large') })
  assert.deepEqual(failed.loaded, [SITE])
  failed.fire()
  assert.deepEqual(failed.loaded, [SITE])
  assert.deepEqual((await restoring({ isRestoring: false, savedState: undefined })).loaded, [])
})

test('going back is told apart from opening a new page, and hash changes are neither', async () => {
  const tab = await tabOf()
  const pane = { tab, isStale: () => false, javaScriptEnabled: true, navigationJavaScript: true, isWatching: true, entryIndex: -1, updateNavigation() {}, clearPendingError() {}, isCurrentPage: () => false }
  const history = { currentIndex: 0, size: 1 }
  tab.controller.getBackForwardEntries = () => history
  pane.arrivedBy = method('components/WebPane.ets', 'arrivedBy', ENUMS)
  const commit = (navigationType, extra = {}) => inPane('onNavigationEntryCommitted', pane, ENUMS)({ isMainFrame: true, isSameDocument: false, url: SITE, navigationType, ...extra })
  tab.work.edited()
  commit(1, { isSameDocument: true })
  commit(4, { isMainFrame: false })
  assert.equal(tab.work.hasUnsaved, true)
  commit(1)
  assert.equal(tab.work.hasUnsaved, false)
  assert.equal(pane.hasNavigated, true)
  history.currentIndex = 1
  commit(2)
  assert.equal(tab.work.hasUnsaved, true)
  commit(1)
  // 不知道是哪一种
  commit(0)
  assert.equal(tab.work.hasUnsaved, true)
  // 没有启用扩展时打开的网页
  commit(1)
  pane.isWatching = false
  commit(1)
  assert.equal(tab.work.hasUnsaved, true)
})

// 模拟器上确认过：刷新和后退都报告为 2（已有的一项），只有刷新时在历史里的位置不变，而且刷新后没有之前输入的内容
test('refreshing is told apart from going back by the place in the history', async () => {
  const tab = await tabOf()
  const pane = { tab, isStale: () => false, javaScriptEnabled: true, navigationJavaScript: true, isWatching: false, entryIndex: -1, updateNavigation() {}, clearPendingError() {}, isCurrentPage: () => false }
  pane.arrivedBy = method('components/WebPane.ets', 'arrivedBy', ENUMS)
  let entries
  tab.controller.getBackForwardEntries = () => { if (!entries) throw new Error('gone'); return entries }
  const commit = (navigationType, currentIndex, size, extra = {}) => {
    entries = currentIndex < 0 ? undefined : { currentIndex, size }
    inPane('onNavigationEntryCommitted', pane, ENUMS)({ isMainFrame: true, isSameDocument: false, url: SITE, navigationType, ...extra })
    return tab.work.hasUnsaved
  }
  assert.equal(commit(1, 0, 1), true)
  assert.equal(commit(1, 1, 2), true)
  pane.isWatching = true
  assert.equal(commit(2, 1, 2), false)
  assert.equal(commit(2, 0, 2), true, 'back to a page that was never watched')
  assert.equal(commit(2, 0, 2), false)
  // pushState 和子框架也会增加历史
  commit(1, 1, 2, { isSameDocument: true })
  commit(4, 2, 3, { isMainFrame: false })
  tab.work.edited()
  assert.equal(commit(2, 2, 3), false)
  assert.equal(commit(2, 0, 3), true)
  // 不知道位置时当作后退
  assert.equal(commit(2, -1), true)
  assert.equal(commit(2, 0, 3), true)
})

test('late events of a web view that was replaced do not touch the tab', async () => {
  const stale = method('components/WebPane.ets', 'isStale')
  const nothing = new Proxy({}, { get: () => () => {} })
  for (const [name, event] of [['onRenderExited', undefined], ['onPageBegin', { url: 'https://late.test/' }], ['onProgressChange', { newProgress: 10 }],
    ['onPageEnd', { url: SITE }], ['onLoadFinished', { url: SITE }], ['onTitleReceive', { title: 'late' }], ['onAudioStateChanged', { playing: true }],
    ['onNavigationEntryCommitted', { isMainFrame: true, isSameDocument: false, url: SITE, navigationType: 1 }], ['onControllerAttached', undefined],
    ['onSslErrorEvent', { isMainFrame: true, handler: nothing }], ['onPageVisible', undefined], ['onRefreshAccessedHistory', undefined]]) {
    const old = {}
    const tab = await tabOf()
    const before = JSON.stringify(tab)
    const told = []
    const pane = new Proxy({ tab, ownController: old, isStale: stale }, { get: (target, key) => key in target ? target[key] : (...given) => { told.push(key) } })
    inPane(name, pane, { ...ENUMS, mergeLoadProgress: (a, b) => b })(event)
    assert.equal(JSON.stringify(tab), before, name)
    assert.deepEqual(told, [], name)
  }
  assert.equal(stale.call({ tab: { controller: 1 }, ownController: 1 }), false)
})

test('each fact about a page is recorded where it happens', () => {
  const pane = flat('components/WebPane.ets'), browser = flat('components/Browser.ets')
  assert.match(pane, /this\.tab\.work\.starting\(request\.getRequestMethod\(\) === 'POST'\)/)
  assert.match(pane, /catch \{[^}]*this\.tab\.work\.unwatched\(\); \}/)
  assert.match(pane, /aboutToAppear\(\): void \{ this\.ownController = this\.tab\.controller;/)
  assert.match(browser, /onMarked: \(\): void => this\.keeper\.marked\(\),/)
  assert.match(browser, /tab\.pendingWindow = true; tab\.openerId = source\.id;/)
  assert.match(browser, /this\.downloadTabs\.set\(record\.id, tab\.id\); item\.start/)
  assert.match(browser, /if \(record\.status !== 'active'\) \{ this\.downloadTabs\.delete\(record\.id\); \}/)
  assert.match(browser, /onPending: tabId => \{ this\.passwordTab = tabId; \}/)
  assert.match(browser, /finally \{ this\.sitePermissionPending = false; this\.askingTab = 0; \}/)
  // 填入密码、允许录音录像
  assert.match(browser, /tab\.work\.edited\(\); return tab\.controller\.runJavaScript\(script\)/)
  assert.match(browser, /if \(permitted\.includes\('camera'\) \|\| permitted\.includes\('microphone'\)\) \{ tab\.work\.edited\(\); \}/)
})

test('a discarded tab keeps its place and never writes its history to a file', () => {
  const browser = source('components/Browser.ets')
  const discard = browser.split('  private discard(id: number): void {')[1].split('\n  }')[0]
  assert.doesNotMatch(discard, /this\.tabs = |closeTab|releaseTabPreview|tab\.(id|address|title|preview) = /)
  assert.match(discard, /tab\.source = '';/)
  assert.match(discard, /tab\.progress = 100;/)
  assert.match(discard, /tab\.controller = new webview\.WebviewController\(\);\s*tab\.rendererVersion\+\+;/)
  for (const name of ['model/TabSession.ets', 'model/BrowserImages.ets']) assert.doesNotMatch(source(name), /savedState/)
})

test('the limit works only with an extension that is on, in debug builds', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /isOn: \(\): boolean => this\.extensionRuntime\?\.isOn\(\) === true/)
  assert.equal(browser.match(/this\.extensionRuntime = /g).length, 1)
  assert.match(browser, /if \(BuildProfile\.DEBUG\) \{[^}]*\{[^}]*\}[^}]*this\.extensionRuntime = extensionRuntime\(/)
  assert.match(browser, /this\.extensionRuntime\.onRunnable = \(\): void => \{\s*this\.keeper\.soon\(\);/)
  const pane = flat('components/WebPane.ets')
  // 正式版没有扩展，也就没有监听
  assert.match(pane, /if \(BuildProfile\.DEBUG\) \{[^}]*extensionRuntime\(context\)\.openTab\([^{]*\{ this\.showScripts\(scripts, isWatched\); \}/)
  assert.equal(pane.match(/this\.showScripts\(/g).length, 1)
  assert.match(pane, /if \(this\.isWatching\) \{ this\.watchInput\(\); \} this\.restore\(\);/)
})

// 系统对每个请求都会同步调用它，正式版没有扩展，不能白白付出这个代价
test('release builds do not look at every request', () => {
  const pane = flat('components/WebPane.ets')
  assert.match(pane, /\.onInterceptRequest\(\(BuildProfile\.DEBUG \? \(event: OnInterceptRequestEvent\): WebResourceResponse \| null => this\.extensions\?\.intercept\(event\.request\) \?\? null : undefined\) as /)
  assert.equal(pane.match(/onInterceptRequest\(/g).length, 1)
})
