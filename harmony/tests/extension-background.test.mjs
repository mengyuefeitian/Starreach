import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'
import vm from 'node:vm'

const main = new URL('../entry/src/main/', import.meta.url)
const source = name => readFileSync(new URL(`ets/${name}.ets`, main), 'utf8')
const loadFile = async name =>
  import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source('model/extensions/' + name))))
const WORKER = readFileSync(new URL('resources/rawfile/extension/worker.js', main), 'utf8')

const A = 'a'.repeat(32)
const B = 'bp'.repeat(16)
const at = (path, id = A) => `starreach-extension://${id}/${path}`
const info = version => ({ version, name: 'x', permissions: [], hosts: [] })
const item = (id = A, version = '1.0', enabled = true) => ({ id, info: info(version), enabled, incognito: false })
const settle = () => new Promise(resolve => setImmediate(resolve))

// 可以推进的时钟
function clock() {
  const timers = new Set()
  const made = {
    now: 1_000_000, timers,
    later: (run, ms) => {
      const timer = { run, at: made.now + ms }
      timers.add(timer)
      return () => timers.delete(timer)
    },
    advance: async ms => {
      const end = made.now + ms
      for (;;) {
        const next = [...timers].filter(timer => timer.at <= end).sort((a, b) => a.at - b.at)[0]
        if (next === undefined) break
        timers.delete(next)
        made.now = Math.max(made.now, next.at)
        next.run()
        await settle()
      }
      made.now = end
      await settle()
    }
  }
  return made
}

async function fixture(work = {}) {
  const { PageHost } = await loadFile('Lifecycle')
  const time = clock()
  const log = []
  const seen = new Map()
  const state = { pages: [], control: '', alive: async () => {} }
  let count = 0
  const page = (id, kind, address) => ({ webId: kind[0] + ++count, id, kind, address, preface: '', files: new Map() })
  const host = new PageHost({
    background: async id => page(id, 'background', at('_background.html', id)),
    offscreen: async (id, url) => page(id, 'offscreen', url),
    show: (pages, control) => { state.pages = pages; state.control = control },
    closeWeb: webId => { log.push('closeWeb ' + webId); state.onClose?.(webId) },
    closeExtension: id => log.push('closeExtension ' + id[0]),
    ended: id => log.push('ended ' + id[0]),
    alive: webId => state.alive(webId),
    seen: id => seen.get(id) ?? '',
    remember: (id, version) => { log.push('remember ' + version); seen.set(id, version) },
    emit: (id, event, data) => log.push(event + ' ' + data),
    changed: () => log.push('changed'), started: () => {},
    now: () => time.now, later: time.later,
    ...work
  })
  const started = async (list = [item()]) => {
    host.sync(list)
    await settle()
    for (const one of state.pages) host.ready(one.webId, 'token-' + one.webId)
    await settle()
    return state.pages[0]
  }
  return { host, time, log, seen, state, started }
}

test('pure files have no runtime imports', () => {
  for (const name of ['Lifecycle', 'BackgroundPage', 'Alarms']) {
    assert.doesNotMatch(source('model/extensions/' + name), /^import (?!type )/m)
  }
})

test('enabled extensions are started, disabled and removed ones stopped', async () => {
  const { plan } = await loadFile('Lifecycle')
  assert.deepEqual(plan([item(A), item(B, '1.0', false)], []), { start: [A], stop: [] })
  assert.deepEqual(plan([item(A), item(B, '1.0', false)], [A, B]), { start: [], stop: [B] })
  assert.deepEqual(plan([], [A]), { start: [], stop: [A] })
  assert.deepEqual(plan([], []), { start: [], stop: [] })
})

test('install, update and ordinary start fire different events', async () => {
  const { startupEvents, eventData } = await loadFile('Lifecycle')
  assert.deepEqual(startupEvents('', '1.0'), ['runtime.onInstalled'])
  assert.deepEqual(startupEvents('1.0', '1.1'), ['runtime.onInstalled'])
  assert.deepEqual(startupEvents('1.0', '1.0'), ['runtime.onStartup'])
  assert.equal(eventData('runtime.onInstalled', ''), '[{"reason":"install"}]')
  assert.equal(eventData('runtime.onInstalled', '1.0'), '[{"reason":"update","previousVersion":"1.0"}]')
  assert.equal(eventData('runtime.onStartup', '1.0'), '[]')
})

test('nothing is shown and no timer runs without an enabled extension', async () => {
  const { host, state, time, log } = await fixture()
  host.sync([item(A, '1.0', false)])
  host.check()
  await settle()
  assert.deepEqual(state.pages, [])
  assert.equal(time.timers.size, 0)
  assert.deepEqual(log, [])
})

test('messages wait until the listeners are registered, startup events come first', async () => {
  const { host, state, log } = await fixture()
  host.sync([item()])
  const woken = []
  host.wake(A).then(() => { woken.push(1); log.push('woken') })
  host.wake(A).then(() => woken.push(2))
  await settle()
  assert.equal(state.pages.length, 1)
  assert.deepEqual(woken, [])
  host.ready(state.pages[0].webId, 't')
  await settle()
  assert.deepEqual(woken, [1, 2])
  assert.deepEqual(log, ['runtime.onInstalled [{"reason":"install"}]', 'remember 1.0', 'woken'])
  await host.wake(A)
  await host.wake(B)
  // 重复的通知不会再触发一次
  host.ready(state.pages[0].webId, 't')
  assert.equal(log.length, 3)
})

test('an extension without a background never keeps anyone waiting', async () => {
  const { host, state, time } = await fixture({ background: async () => undefined })
  host.sync([item()])
  await host.wake(A)
  assert.deepEqual(state.pages, [])
  assert.equal(time.timers.size, 0)
})

test('a crash rebuilds the page under a new number and keeps session data', async () => {
  const { host, state, log, started } = await fixture()
  const first = await started()
  log.length = 0
  host.failed(first.webId)
  let woken = false
  host.wake(A).then(() => { woken = true })
  await settle()
  assert.equal(woken, false)
  assert.equal(state.pages.length, 1)
  assert.notEqual(state.pages[0].webId, first.webId)
  assert.deepEqual(log, ['closeWeb ' + first.webId])
  // 旧组件迟到的通知不影响新页面
  host.failed(first.webId)
  host.ready(first.webId, 'old')
  await settle()
  assert.equal(woken, false)
  host.ready(state.pages[0].webId, 'new')
  await settle()
  assert.equal(woken, true)
  assert.deepEqual(log.slice(1), ['runtime.onStartup []', 'remember 1.0'])
})

test('three crashes stop the background until it is switched off and on', async () => {
  const { host, state, log, started } = await fixture()
  await started()
  for (let i = 0; i < 3; i++) {
    host.failed(state.pages[0].webId)
    await settle()
    if (i < 2) host.ready(state.pages[0].webId, 't' + i)
  }
  assert.deepEqual(state.pages, [])
  assert.equal(host.isStopped(A), true)
  assert.equal(log.at(-1), 'changed')
  await host.wake(A)
  host.sync([item()])
  await settle()
  assert.deepEqual(state.pages, [])
  host.sync([item(A, '1.0', false)])
  assert.equal(host.isStopped(A), false)
  host.sync([item()])
  await settle()
  assert.equal(state.pages.length, 1)
})

test('a background that never gets ready is given up after three attempts', async () => {
  const { host, state, time } = await fixture()
  host.sync([item()])
  let woken = false
  host.wake(A).then(() => { woken = true })
  await settle()
  await time.advance(26_000)
  assert.equal(woken, true)
  assert.equal(state.pages.length, 1)
  await time.advance(120_000)
  assert.equal(host.isStopped(A), true)
  assert.deepEqual(state.pages, [])
  assert.equal(time.timers.size, 0)
})

test('an unreadable package counts as a failed start', async () => {
  const { host, state } = await fixture({ background: async () => { throw new Error('io') } })
  host.sync([item()])
  await host.wake(A)
  for (let i = 0; i < 5; i++) await settle()
  assert.equal(host.isStopped(A), true)
  assert.deepEqual(state.pages, [])
})

test('disabling ends the sessions, the pages and the session data', async () => {
  const { host, state, log, time, started } = await fixture()
  const page = await started()
  await host.create(A, at('off.html')).catch(() => {}, time.advance(0).then(() => host.ready(state.pages[1].webId, 'o')))
  const off = state.pages[1]
  log.length = 0
  host.sync([item(A, '1.0', false)])
  assert.deepEqual(state.pages, [])
  assert.deepEqual(log, ['closeExtension a', 'closeWeb ' + page.webId, 'closeWeb ' + off.webId, 'ended a'])
  assert.equal(time.timers.size, 0)
})

test('stopping while the package is still being read opens nothing', async () => {
  let finish
  const { host, state, log } = await fixture({
    background: () => new Promise(resolve => { finish = () => resolve({ webId: 'late', id: A, kind: 'background' }) })
  })
  host.sync([item()])
  const woken = host.wake(A)
  host.sync([])
  await woken
  finish()
  await settle()
  assert.deepEqual(state.pages, [])
  // 已经登记的组件也要清掉
  assert.equal(log.at(-1), 'closeWeb late')
})

test('an update stops the old version before its files are replaced and reports the old version', async () => {
  const { host, state, log, started } = await fixture()
  const old = await started()
  log.length = 0
  host.stop(A)
  assert.deepEqual(state.pages, [])
  assert.deepEqual(log, ['closeExtension a', 'closeWeb ' + old.webId, 'ended a'])
  // 替换期间其他变化不会把它启动起来
  host.sync([item()], [A])
  await settle()
  assert.deepEqual(state.pages, [])
  host.sync([item(A, '1.1')])
  await settle()
  host.ready(state.pages[0].webId, 't')
  assert.ok(log.includes('runtime.onInstalled [{"reason":"update","previousVersion":"1.0"}]'))
})

test('data of an extension that is not running is ended before removal too', async () => {
  const { host, log } = await fixture()
  host.stop(A)
  assert.deepEqual(log, ['closeExtension a', 'ended a'])
})

test('a hung background is rebuilt after two unanswered checks, one is forgiven', async () => {
  const { host, state, time, started } = await fixture()
  const page = await started()
  let hang = 1
  state.alive = () => hang-- > 0 ? new Promise(() => {}) : Promise.resolve()
  await time.advance(120_000)
  assert.equal(state.pages[0].webId, page.webId)
  state.alive = webId => webId === page.webId ? new Promise(() => {}) : Promise.resolve()
  await time.advance(60_000)
  assert.notEqual(state.pages[0].webId, page.webId)
})

test('coming to the foreground checks at once and rebuilds a dead background', async () => {
  const { host, state, started } = await fixture()
  const page = await started()
  let asked = 0
  state.alive = async webId => { if (webId === page.webId) { asked++; throw new Error('gone') } }
  host.check()
  await settle()
  assert.equal(asked, 2)
  assert.notEqual(state.pages[0].webId, page.webId)
})

test('an answer to an earlier check does not count for a later one', async () => {
  const { host, state, time, started } = await fixture()
  const page = await started()
  const answers = []
  state.alive = webId => webId === state.control ? Promise.resolve() : new Promise(resolve => answers.push(resolve))
  host.check()
  host.check()
  answers[0]()
  await time.advance(21_000)
  assert.equal(answers.length, 3)
  assert.notEqual(state.pages[0].webId, page.webId)
})

test('losing the session of the background page rebuilds it, closing it on purpose does not', async () => {
  const { host, state, time, started } = await fixture()
  const page = await started()
  state.onClose = webId => host.sessionEnded('token-' + webId)
  host.sessionEnded('some page')
  assert.equal(state.pages[0].webId, page.webId)
  host.sessionEnded('token-' + page.webId)
  await time.advance(1000)
  assert.equal(state.pages.length, 1)
  assert.notEqual(state.pages[0].webId, page.webId)
  host.ready(state.pages[0].webId, 'token-' + state.pages[0].webId)
  host.sync([])
  await settle()
  assert.deepEqual(state.pages, [])
})

test('an offscreen document resolves when loaded, survives a background crash and closes once', async () => {
  const { host, state, log, started } = await fixture()
  const background = await started()
  let made = false
  const creating = host.create(A, at('off.html')).then(() => { made = true })
  assert.equal(host.has(A), true)
  await assert.rejects(host.create(A, at('other.html')), /single offscreen/)
  await settle()
  assert.equal(made, false)
  assert.equal(state.pages[1].kind, 'offscreen')
  host.ready(state.pages[1].webId, 'o')
  await creating
  assert.equal(log.filter(line => line.startsWith('runtime.')).length, 1)
  host.failed(background.webId)
  await settle()
  assert.equal(host.has(A), true)
  assert.equal(await host.close(A), true)
  assert.equal(await host.close(A), false)
  assert.equal(host.has(A), false)
  assert.equal(state.pages.length, 1)
})

test('an offscreen document that fails, hangs or is closed early rejects and can be made again', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  const crashed = assert.rejects(host.create(A, at('off.html')))
  await settle()
  host.failed(state.pages[1].webId)
  await crashed
  const slow = assert.rejects(host.create(A, at('off.html')))
  await time.advance(26_000)
  await slow
  const closed = assert.rejects(host.create(A, at('off.html')))
  await host.close(A)
  await closed
  await settle()
  assert.equal(state.pages.length, 1)
  await assert.rejects(host.create(B, at('off.html', B)))
  // 之后退出的只是关闭，不计入后台的崩溃
  assert.equal(host.isStopped(A), false)
})

test('closing the window drops the pages without ending the session data', async () => {
  const { host, state, log, time, started } = await fixture()
  const page = await started()
  log.length = 0
  host.shutdown()
  assert.deepEqual(state.pages, [])
  assert.deepEqual(log, ['closeWeb ' + page.webId])
  assert.equal(time.timers.size, 0)
  assert.equal((await started()).kind, 'background')
})

// ---- 共用的渲染进程 ----
test('one exit of the shared process is counted once however many backgrounds it ends', async () => {
  const { host, state, time, started } = await fixture()
  const both = [item(A), item(B)]
  await started(both)
  for (let i = 0; i < 2; i++) {
    const before = state.pages.map(page => page.webId), control = state.control
    before.forEach(webId => host.exited(webId, true))
    host.exited(control, true)
    await time.advance(1000)
    assert.equal(state.pages.length, 2)
    assert.notEqual(state.control, control)
    assert.ok(state.pages.every(page => !before.includes(page.webId)))
    for (const page of state.pages) host.ready(page.webId, 't' + page.webId)
  }
  // 正常运行一段时间之后重新数
  await time.advance(125_000)
  for (const webId of [...state.pages.map(page => page.webId), state.control]) host.exited(webId, true)
  await time.advance(1000)
  assert.equal(host.isStopped(A) || host.isStopped(B), false)
})

// 对照网页和全部后台一起退出
const exitAll = (host, state, isCrash) => {
  for (const webId of [...state.pages.map(page => page.webId), state.control]) host.exited(webId, isCrash)
}
const readyAll = (host, state) => { for (const page of state.pages) host.ready(page.webId, 't' + page.webId) }

test('repeated exits caused by the system wait longer each time and then stop', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  for (const wait of [0, 30_000, 60_000, 120_000, 240_000]) {
    exitAll(host, state, false)
    await time.advance(1000)
    if (wait > 0) {
      // 等待期间一个网页组件都没有，包括对照网页，否则它会一直被系统结束又重建
      assert.deepEqual([state.pages, state.control], [[], ''], String(wait))
      host.check()
      await time.advance(wait - 1)
      assert.deepEqual(state.pages, [], String(wait))
      await time.advance(1)
    }
    assert.equal(state.pages.length, 1, String(wait))
    readyAll(host, state)
  }
  exitAll(host, state, false)
  await time.advance(1000)
  assert.equal(host.isStopped(A), true)
  assert.deepEqual([state.pages, state.control], [[], ''])
  assert.equal(time.timers.size, 0)
})

test('a background that stayed up starts again at once after the system ends it', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  for (let i = 0; i < 12; i++) {
    exitAll(host, state, false)
    await time.advance(1000)
    assert.equal(state.pages.length, 1, String(i))
    readyAll(host, state)
    await time.advance(125_000)
  }
  assert.equal(host.isStopped(A), false)
})

test('becoming ready or being checked by the foreground is not staying up', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  for (let i = 0; i < 3; i++) {
    for (let j = 0; j < 10; j++) { host.check(); await settle() }
    await time.advance(50_000)
    exitAll(host, state, true)
    await time.advance(1000)
    readyAll(host, state)
  }
  assert.equal(host.isStopped(A), true)
})

test('a shared process that crashes during every start is given up', async () => {
  const { host, state, time } = await fixture()
  // 整个进程先卡住再崩溃，所以每次启动都超过启动时限
  state.alive = () => new Promise(() => {})
  host.sync([item(A), item(B)])
  await settle()
  for (let i = 0; i < 3; i++) {
    assert.equal(state.pages.length, 2, String(i))
    await time.advance(40_000)
    exitAll(host, state, true)
    await time.advance(1000)
  }
  assert.deepEqual([host.isStopped(A), host.isStopped(B)], [true, true])
  assert.deepEqual(state.pages, [])
})

test('retries in the foreground wait longer after each stop until the background stays up', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  const stop = async () => {
    for (let i = 0; i < 3; i++) { host.failed(state.pages[0].webId); await settle() }
    assert.equal(host.isStopped(A), true)
  }
  const retry = async minutes => {
    await time.advance(minutes * 60_000 - 1)
    host.check()
    await settle()
    assert.equal(host.isStopped(A), true, minutes + ' min')
    await time.advance(1)
    host.check()
    await settle()
    assert.equal(host.isStopped(A), false, minutes + ' min')
  }
  for (const minutes of [5, 10, 20, 40, 60, 60]) {
    await stop()
    await retry(minutes)
  }
  readyAll(host, state)
  await time.advance(125_000)
  await stop()
  await retry(5)
})

test('a background with its own process is judged alone', async () => {
  const { host, state, time, started } = await fixture()
  await started([item(A), item(B)])
  for (let i = 0; i < 3; i++) {
    host.exited(state.pages.find(page => page.id === A).webId, true)
    await time.advance(1000)
    const again = state.pages.find(page => page.id === A)
    if (again) host.ready(again.webId, 't' + i)
  }
  assert.equal(host.isStopped(A), true)
  assert.equal(host.isStopped(B), false)
})

test('a session lost just before the process exit is reported counts as that exit', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  // 算作崩溃的话第三次就停止了
  for (const [i, wait] of [1_000, 31_000, 61_000].entries()) {
    host.sessionEnded(i === 0 ? 'token-' + state.pages[0].webId : 't' + i)
    host.exited(state.control, false)
    await time.advance(wait)
    host.ready(state.pages[0].webId, 't' + (i + 1))
  }
  assert.equal(host.isStopped(A), false)
})

test('messages wait while a lost background is being rebuilt, stopping in between opens nothing', async () => {
  const { host, state, time, started } = await fixture()
  await started()
  host.exited(state.pages[0].webId, true)
  assert.deepEqual(state.pages, [])
  let woken = false
  host.wake(A).then(() => { woken = true })
  await settle()
  assert.equal(woken, false)
  host.sync([])
  await time.advance(60_000)
  assert.equal(woken, true)
  assert.deepEqual(state.pages, [])
  assert.equal(state.control, '')
  assert.equal(time.timers.size, 0)
})

test('while everything in the shared process is stuck nothing is rebuilt or counted', async () => {
  const { host, state, time, started } = await fixture()
  const before = (await started([item(A), item(B)]), state.pages.map(page => page.webId))
  // 标签页的 alert() 一直没有关
  state.alive = () => new Promise(() => {})
  await time.advance(600_000)
  assert.deepEqual(state.pages.map(page => page.webId), before)
  state.alive = async () => {}
  await time.advance(120_000)
  assert.deepEqual(state.pages.map(page => page.webId), before)
  assert.equal(host.isStopped(A), false)
})

test('a start that is held up by the shared process is not a failed start', async () => {
  const { host, state, time } = await fixture()
  state.alive = () => new Promise(() => {})
  host.sync([item()])
  await settle()
  const webId = state.pages[0].webId
  await time.advance(300_000)
  assert.equal(state.pages[0].webId, webId)
  host.ready(webId, 't')
  await host.wake(A)
  assert.equal(host.isStopped(A), false)
})

test('time spent suspended does not use up the time to start', async () => {
  const { host, state, time, started } = await fixture()
  host.sync([item()])
  await settle()
  const webId = state.pages[0].webId
  for (let i = 0; i < 3; i++) {
    // 挂起：时间过去了，到期的计时器在恢复时才触发一次
    time.now += 3_600_000
    await time.advance(100)
  }
  assert.equal(state.pages[0].webId, webId)
  host.ready(webId, 't')
  const creating = host.create(A, at('off.html'))
  await settle()
  time.now += 3_600_000
  await time.advance(100)
  host.ready(state.pages[1].webId, 'o')
  await creating
})

test('a stopped background is tried again after a cool-down when the app returns', async () => {
  const { host, state, log, time, started } = await fixture()
  await started()
  for (let i = 0; i < 3; i++) { host.failed(state.pages[0].webId); await settle() }
  assert.equal(host.isStopped(A), true)
  await time.advance(60_000)
  host.check()
  await settle()
  assert.equal(host.isStopped(A), true)
  await time.advance(300_000)
  assert.deepEqual(state.pages, [])
  log.length = 0
  host.check()
  await settle()
  assert.equal(host.isStopped(A), false)
  assert.equal(state.pages.length, 1)
  assert.deepEqual(log, ['changed'])
  host.failed(state.pages[0].webId)
  await settle()
  assert.equal(host.isStopped(A), false)
})

test('stopping a background also closes its offscreen document', async () => {
  const { host, state, started } = await fixture()
  await started()
  const creating = host.create(A, at('off.html'))
  await settle()
  host.ready(state.pages[1].webId, 'o')
  await creating
  for (let i = 0; i < 3; i++) { host.failed(state.pages.find(page => page.kind === 'background').webId); await settle() }
  assert.equal(host.isStopped(A), true)
  assert.equal(host.has(A), false)
  assert.deepEqual(state.pages, [])
  await assert.rejects(host.create(A, at('off.html')))
})

test('the control view exists only while a background is shown', async () => {
  const { host, state, started } = await fixture()
  assert.equal(state.control, '')
  await started()
  assert.notEqual(state.control, '')
  host.sync([])
  assert.equal(state.control, '')
  const none = await fixture({ background: async () => undefined })
  none.host.sync([item()])
  await none.host.wake(A)
  assert.equal(none.state.control, '')
})

// ---- 平台部分，只有系统接口是假的 ----
const cache = {}
// 交给资源服务的设置
const served = []
// ArkUI 的 WebResourceResponse
class FakeResponse {
  setResponseCode(code) { this.code = code } setReasonMessage() {} setResponseMimeType(type) { this.mimeType = type }
  setResponseEncoding() {} setResponseHeader(headers) { this.headers = headers } setResponseData(data) { this.data = data } setResponseIsReady() {}
}
function platform(name, deps) {
  const code = stripTypeScriptTypes(source('model/extensions/' + name)).replace(/^@Concurrent$/gm, '')
    .replace(/^import \{([^}]*)\} from '([^']+)';?$/gm, (all, names, from) => `const {${names}} = deps[${JSON.stringify(from)}];`)
  const names = [...code.matchAll(/^export (?:async )?(?:class|function|const) (\w+)/gm)].map(found => found[1])
  return new Function('deps', 'setTimeout', 'WebResourceResponse', code.replace(/^export /gm, '') + `\nreturn { ${names.join(', ')} }`)(deps, (run, ms) => setTimeout(run, ms).unref(), FakeResponse)
}

// 已安装扩展的文件：绝对路径 → 内容。目录由文件路径得出
const diskOf = files => {
  const isDirectory = path => Object.keys(files).some(name => name.startsWith(path + '/'))
  return { fileIo: {
    lstatSync: path => {
      if (files[path] === undefined && !isDirectory(path)) throw new Error('missing ' + path)
      return { isDirectory: () => files[path] === undefined, isFile: () => files[path] !== undefined, size: files[path]?.length ?? 0 }
    },
    readTextSync: path => files[path],
    listFileSync: path => [...new Set(Object.keys(files).filter(name => name.startsWith(path + '/')).map(name => name.slice(path.length + 1).split('/')[0]))]
  } }
}
const PAGE_MANIFEST = { manifest_version: 3, name: 'x', version: '1.0', background: { service_worker: 'bg.js' }, permissions: ['tabs'],
  content_scripts: [{ matches: ['<all_urls>'], js: ['page.js'] }],
  web_accessible_resources: [{ resources: ['m.js', 'plain.js'], matches: ['<all_urls>'] }] }
const packaged = (id = A, manifest = PAGE_MANIFEST) => ({
  [`/f/extensions/${id}/manifest.json`]: JSON.stringify(manifest), [`/f/extensions/${id}/page.js`]: 'PAGE ' + id,
  [`/f/extensions/${id}/m.js`]: 'export const a = 1', [`/f/extensions/${id}/plain.js`]: 'var a = 1'
})

const loadPolicy = async () => {
  const code = stripTypeScriptTypes(source('model/BrowserPolicy')).replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return new Function('url', code + '\nreturn { isWebAddress }')({ URL: { parseURL: text => new URL(text) } })
}
const policy = await loadPolicy()
async function app(list = [item()], files = {}) {
  const pure = { '../BrowserPolicy': policy }
  for (const name of ['Alarms', 'BackgroundPage', 'Bridge', 'Injection', 'Lifecycle', 'Mailbox', 'Manifest', 'Messaging', 'NativeHandlers', 'PreparedFiles', 'Quota', 'Resources',
    'Registry', 'ShimData', 'InstallFlow', 'InstallQueue', 'MatchPattern', 'TabEvents', 'SettingsPage']) pure['./' + name] = await (cache[name] ??= loadFile(name))
  const state = { now: 1e6, scans: 0, list, saved: new Map(), step: undefined, ended: [], closed: [], forgotten: [] }
  const shared = platform('SharedQueuePlatform', {
    ...pure, '@kit.AbilityKit': {},
    './ExtensionInstaller': { ExtensionInstaller: class { cleanUp = async () => {}; hasBuiltin = () => true; remove = () => state.step() } },
    './ExtensionStore': { ExtensionStore: class {
      readable = () => state.list; read = () => state.list; has = id => state.list.some(one => one.id === id)
      write = next => { state.list = next; return true }
    } },
    './InstallFlow': { BUILTIN_TRANSLATOR_ID: pure['./InstallFlow'].BUILTIN_TRANSLATOR_ID, finishInstall: () => state.step(), prepareInstall: async id => ({ id, stage: 'ready', folder: 'f', info: info('2.0'), problem: '' }) }
  })
  const kept = { getSync: (key, none) => state.saved.get(key) ?? none, putSync: (key, value) => state.saved.set(key, value),
    deleteSync: key => state.saved.delete(key), flush: async () => {} }
  let count = 0
  const manifest = JSON.stringify({ manifest_version: 3, name: 'x', version: '1.0', background: { service_worker: 'bg.js' } })
  const util = { generateRandomUUID: () => String(++count).padStart(32, '0'), TextDecoder: { create: () => ({ decodeToString: () => '(key => 0)' }) } }
  const i18n = { System: { getPreferredLanguageList: () => ['zh-Hans-CN'] } }
  const schemes = { createModuleUrls: () => new pure['./Resources'].ModuleUrls(util.generateRandomUUID), serveExtension: (controller, given) => served.push(given), createPreparedFiles: () => new pure['./PreparedFiles'].PreparedFiles(util.generateRandomUUID, () => () => {}), interceptExtension: (request, work) => { work.request = request; return work },
    readManifestText: async () => manifest, readPackaged: async () => '' }
  const packages = platform('PagePackagePlatform', { ...pure, '@kit.CoreFileKit': diskOf(files) })
  const views = platform('TabViewsPlatform', {
    ...pure, '@kit.AbilityKit': {}, '@kit.ArkWeb': {}, '@kit.LocalizationKit': { i18n },
    '@kit.ArkTS': { util, taskpool: { execute: async (run, folder) => { state.scans++; await state.scan; return run(folder) } } },
    './PackagePlatform': { logFailure: () => {} }, './SchemePlatform': schemes, './PagePackagePlatform': packages,
    './PackageTasksPlatform': { moduleScriptsTask: packages.moduleScripts }
  })
  const { ExtensionRuntime } = platform('ExtensionRuntimePlatform', {
    ...pure, './TabViewsPlatform': views, './SharedQueuePlatform': shared, '@kit.AbilityKit': {},
    '@kit.ArkTS': { util },
    '@kit.ArkWeb': {}, '@kit.ArkData': { preferences: { getPreferencesSync: () => kept } },
    '@kit.LocalizationKit': { i18n },
    './ExtensionStoragePlatform': { connectStorageEvents: emit => { state.storageChanged = emit }, extensionStorage: () => ({ endSession: id => state.ended.push(id), handle: async () => {} }) },
    './PackagePlatform': { logFailure: () => {} },
    './FetchPlatform': { ExtensionNetwork: class { proxy = { closed: token => state.closed.push(token) }; forget = id => state.forgotten.push(id) } },
    './SchemePlatform': schemes, './PagePackagePlatform': packages
  })
  const context = { filesDir: '/f', resourceManager: { getRawFileContentSync: () => new Uint8Array() } }
  const queue = shared.sharedExtensions(context).queue
  const runtime = new ExtensionRuntime(context)
  const view = () => { const made = { pages: [], show: pages => { made.pages = pages } }; return made }
  return { runtime, queue, state, view }
}
const calm = async () => { for (let i = 0; i < 10; i++) await settle() }

test('a new view that appears before the old one is gone shows the backgrounds, with new pages', async () => {
  const { runtime, view } = await app()
  const first = view(), second = view()
  await runtime.begin(first.show)
  await calm()
  const old = first.pages[0]
  assert.equal(old.kind, 'background')
  await runtime.begin(second.show)
  await calm()
  assert.deepEqual(first.pages, [])
  assert.equal(second.pages.length, 1)
  assert.notEqual(second.pages[0].webId, old.webId)
  runtime.end(first.show)
  assert.equal(second.pages.length, 1)
  runtime.end(second.show)
  assert.deepEqual(second.pages, [])
})

test('a window that goes away and comes back during an update waits for it and then starts', async () => {
  const { runtime, queue, state, view } = await app()
  const first = view(), second = view()
  await runtime.begin(first.show)
  await calm()
  let finish
  state.step = () => new Promise(resolve => { finish = resolve })
  const updating = queue.start(A)
  await calm()
  assert.deepEqual(first.pages, [])
  runtime.end(first.show)
  await runtime.begin(second.show)
  await calm()
  assert.deepEqual(second.pages, [])
  state.list = [item(A, '2.0')]
  finish(true)
  await updating
  await calm()
  assert.equal(second.pages.length, 1)
  runtime.end(second.show)
})

test('an update that ends without a window does not keep the extension stopped', async () => {
  const { runtime, queue, state, view } = await app()
  const first = view(), second = view()
  await runtime.begin(first.show)
  await calm()
  let finish
  state.step = () => new Promise(resolve => { finish = resolve })
  const updating = queue.start(A)
  await calm()
  runtime.end(first.show)
  finish(false)
  await updating
  await calm()
  assert.deepEqual(first.pages, [])
  await runtime.begin(second.show)
  await calm()
  assert.equal(second.pages.length, 1)
  runtime.end(second.show)
})

test('an update without a window still ends the session data of the old version', async () => {
  const { queue, state } = await app()
  state.step = async () => true
  await queue.start(A)
  assert.deepEqual(state.ended, [A])
})

test('alarms are dropped by a deletion or a finished update, kept by switching off or a failed update', async () => {
  const kept = JSON.stringify([{ id: A, name: 'x', scheduledTime: 9e12 }])
  const run = async work => {
    const made = await app(), one = made.view()
    made.state.saved.set('alarms', kept)
    const again = new made.runtime.constructor({ filesDir: '/f', resourceManager: { getRawFileContentSync: () => new Uint8Array() } })
    await again.begin(one.show)
    await calm()
    await work(made)
    await calm()
    again.end(one.show)
    return JSON.parse(made.state.saved.get('alarms')).length
  }
  assert.equal(await run(({ queue }) => queue.setSwitch(A, 'enabled', false)), 1)
  assert.equal(await run(({ queue, state }) => { state.step = async () => false; return queue.start(A) }), 1)
  assert.equal(await run(({ queue, state }) => { state.step = async () => { throw new Error('io') }; return queue.start(A) }), 1)
  assert.equal(await run(({ queue, state }) => { state.step = async () => true; return queue.start(A) }), 0)
  assert.equal(await run(({ queue, state }) => { state.step = async () => { state.list = []; return true }; return queue.remove(A) }), 0)
})

// 真正的 SchemePlatform，只有系统接口是假的。ask 发出一个请求，得到状态码和内容
async function serving(id) {
  const pure = await loadFile('Resources')
  const registry = await loadFile('Registry')
  const prepared = await loadFile('PreparedFiles')
  let started, stopped
  // 打开着的文件：fd → 内容和读到哪里
  const opened = new Map()
  const openFile = path => {
    const fd = opened.size + 100
    opened.set(fd, { path, at: 0, bytes: new TextEncoder().encode(path.endsWith('manifest.json') ? state.manifest : 'FILE ' + path) })
    return { fd }
  }
  const state = { manifest: '{}', bells: [], accepts: true, stopped: [], refused: [], free: true, missing: false, list: [item(A), item(B)], held: [], gone: false }
  const scheme = platform('SchemePlatform', {
    './Resources': pure, './Registry': registry, './Mailbox': {}, './PreparedFiles': prepared, './Injection': await loadFile('Injection'), '@kit.AbilityKit': {}, '@kit.BasicServicesKit': {}, './PackagePlatform': { CHUNK_BYTES: 1024, logFailure: (what, error) => { throw error } },
    './SharedQueuePlatform': { sharedExtensions: () => ({ recovered: async () => {}, held: state.held, store: { read: () => state.list } }) },
    '@kit.ArkTS': { util: { TextDecoder: { create: () => ({ decodeToString: bytes => new TextDecoder().decode(bytes) }) },
      // 与系统相同：空文本得到 undefined
      TextEncoder: class { encodeInto(text) { return text === '' ? undefined : new TextEncoder().encode(text) } } } },
    '@kit.ArkWeb': { WebNetErrorList: {}, webview: {
      WebSchemeHandler: class { onRequestStart(run) { started = run } onRequestStop(run) { stopped = run } },
      WebSchemeHandlerResponse: class {
        setNetErrorCode() {} setStatus(status) { this.status = status } setStatusText() {} setMimeType() {} setEncoding() {} headers = {}; setHeaderByName(name, value) { this.headers[name.toLowerCase()] = value }
      }
    } },
    '@kit.CoreFileKit': { fileIo: { OpenMode: {}, lstat: async path => ({ isDirectory: () => !/\.\w+$/.test(path), isFile: () => /\.\w+$/.test(path) && !path.includes('none') }),
      open: async path => openFile(path), stat: async fd => ({ size: opened.get(fd).bytes.length }), close: async file => { opened.delete(file.fd) }, closeSync: file => { opened.delete(file.fd) },
      read: async (fd, buffer) => {
        const file = opened.get(fd), part = file.bytes.subarray(file.at, file.at + buffer.byteLength)
        new Uint8Array(buffer).set(part)
        file.at += part.length
        return part.length
      },
      openSync: path => { if (state.missing) throw new Error('gone'); return openFile(path) } } }
  })
  const pages = new pure.ExpectedPage()
  let number = 0
  const random = () => String(++number).padStart(32, '0')
  served.scheme = { modules: new pure.ModuleUrls(random) }
  const files = new prepared.PreparedFiles(random, () => () => {})
  const serving = { context: { filesDir: '/f' }, prepared: files, modules: served.scheme.modules, incognito: false,
    isModule: (id, path) => path.startsWith('chunk'), manifest: () => id === undefined ? state.manifest : undefined, bells: { connect: (...given) => { state.bells.push(given); return state.accepts }, stopped: number => { state.stopped.push(number) }, refused: number => { state.refused.push(number) }, isFree: () => state.free } }
  scheme.serveExtension({ isIncognitoMode: () => false, setWebSchemeHandler() {} }, {
    ...serving, pages, id, files: id === undefined ? undefined : new Map([['_starreach/shim.js', 'KEY']])
  })
  // 只问一次，不跟随到第二步
  const first = (url, { type = 3, frame = '', site = 'same-origin', gone = false } = {}) => new Promise((resolve, reject) => {
    const got = { status: 0, text: '', headers: {} }
    started({
      getRequestUrl: () => url, getRequestResourceType: () => type, getRequestMethod: () => 'GET', getFrameUrl: () => frame,
      getHeader: () => [{ headerKey: 'Accept', headerValue: '*/*' }].concat([site].flat().map(value => ({ headerKey: 'Sec-Fetch-Site', headerValue: value })))
    }, {
      didReceiveResponse: response => { if (gone) { resolve(got); throw Object.assign(new Error('gone'), { code: 17100021 }) } got.status = response.status; got.headers = response.headers }, didReceiveResponseBody: body => { got.text += new TextDecoder().decode(body) },
      didFinish: () => resolve(got), didFail: () => reject(new Error('failed'))
    })
  })
  // 第二步，系统先问网页组件的 onInterceptRequest
  const second = (url, { method = 'GET', headers = {} } = {}) => {
    const given = { 'Sec-Fetch-Dest': 'script', ...headers }
    const found = scheme.interceptExtension({ getRequestUrl: () => url, getRequestMethod: () => method,
      getRequestHeader: () => Object.entries(given).map(([headerKey, headerValue]) => ({ headerKey, headerValue })) }, serving)
    if (found === null) return undefined
    const answered = Object.fromEntries((found.headers ?? []).map(one => [one.headerKey.toLowerCase(), one.headerValue]))
    const file = typeof found.data === 'number' ? opened.get(found.data) : undefined
    return { status: found.code, text: new TextDecoder().decode(file?.bytes ?? found.data), headers: answered, type: found.mimeType, isFile: file !== undefined }
  }
  const ask = async (url, how) => {
    const one = await first(url, how)
    return one.status === 307 ? second(one.headers.location) : one
  }
  // 门铃请求：不等它结束
  const knock = (url, { type = 13, frame = '', method = 'GET' } = {}) => {
    const got = { status: 0, sizes: [], ended: 0 }
    const request = { getRequestUrl: () => url, getRequestResourceType: () => type, getRequestMethod: () => method, getFrameUrl: () => frame, getHeader: () => [] }
    started(request, {
      didReceiveResponse: response => { got.status = response.status; got.headers = response.headers }, didReceiveResponseBody: body => { got.sizes.push(body.byteLength) },
      didFinish: () => { got.ended++ }, didFail: () => { got.ended++ }
    })
    got.stop = () => stopped(request)
    return got
  }
  return { state, serving, pages, files, first, second, ask, knock, opened, open: async () => { pages.expect(at('off.html')); return (await ask(at('off.html'), { type: 0, site: 'none' })).status } }
}

test('a packaged file is checked first and then handed over as an open file', async () => {
  const { state, first, second, opened } = await serving(undefined)
  state.manifest = JSON.stringify(PAGE_MANIFEST)
  const one = await first(at('m.js?v=1'), { frame: PAGE, type: 13 })
  assert.deepEqual([one.status, one.text], [307, ''])
  assert.equal(one.headers['access-control-allow-origin'], '*')
  assert.equal(one.headers['cache-control'], 'no-store')
  // 检查用的都已关闭，第二步才打开
  assert.equal(opened.size, 0)
  const two = second(one.headers.location)
  assert.deepEqual([two.status, two.text, two.type, two.isFile], [200, `FILE /f/extensions/${A}/m.js`, 'text/javascript', true])
  for (const [name, value] of [['cache-control', 'no-store'], ['access-control-allow-origin', '*'], ['cross-origin-resource-policy', 'cross-origin'],
    ['x-content-type-options', 'nosniff'], ['content-type', 'text/javascript; charset=utf-8']]) assert.equal(two.headers[name], value)
  assert.match(two.headers['content-security-policy'], /script-src/)
  // 只能用一次；网页自己拼的地址也不行
  assert.equal(second(one.headers.location).status, 403)
  assert.equal((await first(one.headers.location, { frame: PAGE })).status, 403)
  assert.equal(second(at('m.js')), undefined)
  assert.equal(second('https://a.test/'), undefined)
})

test('a file an extension page asks for is not opened to websites', async () => {
  const { first, second } = await serving(A)
  const one = await first(at('a.js'), { frame: at('off.html') })
  const two = second(one.headers.location)
  assert.equal(two.status, 200)
  for (const { headers } of [one, two]) {
    assert.equal(headers['access-control-allow-origin'], undefined)
    assert.equal(headers['cross-origin-resource-policy'], undefined)
  }
})

test('refused and missing files are answered in the first step', async () => {
  const { first, state, opened } = await serving(undefined)
  state.manifest = JSON.stringify({ ...PAGE_MANIFEST, web_accessible_resources: [{ resources: ['m.js', 'none.js'], matches: ['<all_urls>'] }] })
  assert.equal((await first(at('bg.js'), { frame: PAGE })).status, 403)
  assert.equal((await first(at('none.js'), { frame: PAGE })).status, 404)
  assert.equal(opened.size, 0)
})

test('a file that disappears between the steps is reported as missing', async () => {
  const { first, second, state } = await serving(A)
  const one = await first(at('a.js'), { frame: at('off.html') })
  state.missing = true
  assert.equal(second(one.headers.location).status, 404)
})

test('documents keep their address', async () => {
  const { first, state, open } = await serving(undefined)
  state.manifest = JSON.stringify({ ...PAGE_MANIFEST, web_accessible_resources: [{ resources: ['panel.html'], matches: ['<all_urls>'] }] })
  const frame = await first(at('panel.html'), { type: 1, frame: PAGE })
  assert.deepEqual([frame.status, frame.text], [200, `FILE /f/extensions/${A}/panel.html`])
  assert.equal(await open(), 200)
})

test('both web components hand over prepared files, and other requests go on as usual', async () => {
  const { runtime, tab, view } = await browsing([risky()], packaged())
  const pane = tab(), shown = view()
  pane.view.attached(pane.controller)
  const inTab = served.at(-1).prepared
  await runtime.begin(shown.show)
  await calm()
  runtime.attach(shown.pages[0], { registerJavaScriptProxy() {}, loadUrl() {} })
  const hosted = served.at(-1).prepared
  assert.notEqual(inTab, hosted)
  const [asked, other] = [pane.view.intercept('u'), runtime.intercept(shown.pages[0].webId, 'v')]
  assert.deepEqual([asked.prepared === inTab, asked.request, asked.incognito], [true, 'u', false])
  assert.deepEqual([other.prepared === hosted, other.request, other.manifest(A)], [true, 'v', undefined])
  assert.equal(JSON.parse(asked.manifest(A)).name, PAGE_MANIFEST.name)
  assert.equal(runtime.intercept('gone', 'v'), null)
  runtime.end(shown.show)
  assert.match(source('components/WebPane'), /this\.extensions\?\.intercept\(/)
  assert.match(source('components/extensions/ExtensionBackground'), /onInterceptRequest\([^\n]*\n?[^\n]*this\.runtime\.intercept\(this\.page\.webId/)
})

test('the second step checks again: switched off, replaced, other method, other site, not a script', async () => {
  const { state, first, second } = await serving(undefined)
  state.manifest = JSON.stringify(PAGE_MANIFEST)
  const origin = PAGE.slice(0, PAGE.indexOf('/', 8))
  const one = async () => (await first(at('m.js'), { frame: PAGE })).headers.location
  const good = { headers: { Origin: origin } }
  for (const change of [() => { state.list = [item(A, '1.0', false)] }, () => { state.list = [] }, () => { state.held.push(A) }]) {
    const address = await one()
    change()
    assert.equal(second(address, good).status, 403)
    state.list = [item(A)]
    state.held.length = 0
    assert.equal(second(address, good).status, 200)
  }
  const address = await one()
  assert.equal(second(address, { headers: { Origin: 'https://evil.test' } }).status, 403)
  assert.equal(second(address, { ...good, method: 'POST' }).status, 403)
  assert.equal(second(address, good).status, 200)
  // 正文的地址每次都相同，网页猜得到
  const { url, token } = await issued(first, served.scheme.modules)
  const body = (await first(url.replace(token, '').replace('starreach-module=', 'starreach-part=body'), { frame: PAGE })).headers.location
  assert.equal(second(body, { headers: { Origin: origin, 'Sec-Fetch-Dest': 'empty' } }).status, 403)
  assert.equal(second(body, good).status, 200)
})

// 网页已经取过一次性地址，接下来可以取正文
async function issued(first, modules) {
  const url = modules.issue(A, 'm.js')
  assert.equal((await first(url, { frame: PAGE })).status, 307)
  return { url, token: new URL(url).searchParams.get('starreach-module') }
}

test('a request the page cancelled leaves no file behind', async () => {
  const { state, first, files } = await serving(undefined)
  state.manifest = JSON.stringify(PAGE_MANIFEST)
  await first(at('m.js'), { frame: PAGE, gone: true })
  await calm()
  assert.equal(files.size, 0)
})

test('hopeless requests of a website are refused before they reach the resource service', async () => {
  const { state, second } = await serving(undefined)
  state.manifest = JSON.stringify(PAGE_MANIFEST)
  const site = { headers: { Origin: 'https://a.test', 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Dest': 'empty' } }
  const script = { headers: { ...site.headers, 'Sec-Fetch-Dest': 'script' } }
  assert.equal(second(at('bg.js'), site).status, 403)
  assert.equal(second(at('../x'), site).status, 403)
  assert.equal(second(at('m.js', 'p'.repeat(32)), site).status, 403)
  assert.equal(second(at('m.js'), site), undefined)
  // 编出来的一次性地址和门铃号码
  assert.equal(second(at('m.js?starreach-module=' + 'x'.repeat(20)), script).status, 403)
  assert.equal(second(served.scheme.modules.issue(A, 'm.js'), script), undefined)
  assert.equal(second(at('_starreach/wait/' + 'x'.repeat(20)), site), undefined)
  state.free = false
  assert.equal(second(at('_starreach/wait/' + 'x'.repeat(20)), site).status, 403)
})

test('prepared files of a tab end with the extension, the renderer and the tab', async () => {
  const { runtime, state, tab, queue } = await browsing([risky()], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  const { prepared, modules } = served.at(-1)
  const fill = () => {
    prepared.add(at('m.js'), { location: '', path: 'm.js', csp: '', toPage: true }, '', prepared.version(A))
    assert.equal(prepared.size, 1)
    return modules.issue(A, 'm.js')
  }
  const { parseExtensionUrl } = await loadFile('Resources')
  let address = fill()
  await queue.setSwitch(A, 'enabled', false)
  assert.equal(prepared.size, 0)
  assert.equal(modules.has(parseExtensionUrl(address)), false)
  await queue.setSwitch(A, 'enabled', true)
  address = fill()
  pane.view.rendererExited()
  assert.equal(prepared.size, 0)
  assert.equal(modules.has(parseExtensionUrl(address)), false)
  fill()
  pane.view.closed()
  assert.equal(prepared.size, 0)
})

test('a page gets its shim although its first requests arrive before the browser knows its address', async () => {
  const { pages, ask, open } = await serving(A)
  const shim = at('_starreach/shim.js')
  assert.equal((await ask(shim)).status, 403)
  assert.equal(await open(), 200)
  // 判断时用请求到达那一刻的状态，读文件期间页面可能已经显示
  const early = ask(shim)
  pages.committed()
  assert.partialDeepStrictEqual(await early, { status: 200, text: 'KEY' })
  assert.equal((await ask(shim)).status, 403)
  assert.equal((await ask(shim, { frame: at('off.html') })).status, 200)
})

test('a web page that has no frame address yet is refused while an extension page is opening', async () => {
  const { ask, open } = await serving(A)
  const shim = at('_starreach/shim.js')
  assert.equal(await open(), 200)
  for (const site of ['cross-site', 'same-site', 'none', [], ['same-origin', 'cross-site'], ['same-origin', 'same-origin']]) {
    assert.equal((await ask(shim, { site })).status, 403, String(site))
  }
  assert.equal((await ask(shim, { type: 1 })).status, 403)
  assert.equal((await ask(at('a.js', B))).status, 403)
  // 没有登记所属扩展的网页组件，即普通标签页
  const tab = await serving(undefined)
  const shown = await tab.open()
  assert.equal(shown, 200)
  assert.equal((await tab.ask(at('a.js'))).status, 403)
})

test('the web view reports when its page is shown', async () => {
  assert.match(source('components/extensions/ExtensionBackground'),
    /onNavigationEntryCommitted\(\(\w+: LoadCommittedDetails\): void => \{\s*if \(\w+\.isMainFrame\) \{\s*this\.runtime\.committed\(this\.page\.webId\)/)
  const { runtime, view } = await app()
  const shown = view()
  await runtime.begin(shown.show)
  await calm()
  const page = shown.pages[0]
  runtime.attach(page, { registerJavaScriptProxy() {}, loadUrl() {} })
  const { pages } = served.at(-1)
  assert.equal(pages.take(page.address), true)
  assert.equal(pages.opening, A)
  runtime.committed(page.webId)
  assert.equal(pages.opening, '')
  runtime.end(shown.show)
})

test('generated files are given only to the extension they were made for', async () => {
  const { hostedFile } = await loadFile('Resources')
  const files = new Map([['_starreach/shim.js', 'KEY']])
  const url = id => ({ id, path: '_starreach/shim.js', token: '', part: '', run: 1 })
  assert.equal(hostedFile(url(A), 'extension', A, files), 'KEY')
  assert.equal(hostedFile(url(B), 'extension', A, files), undefined)
  assert.equal(hostedFile(url(A), 'page', A, files), undefined)
  assert.equal(hostedFile({ ...url(A), path: 'a.js' }, 'extension', A, files), undefined)
  assert.equal(hostedFile(url(A), 'extension', undefined, undefined), undefined)
  assert.match(source('model/extensions/SchemePlatform'), /hostedFile\(url, access, serving\.id, serving\.files\)/)
})

test('page addresses are written the way the browser reports them and compared without the hash', async () => {
  const { pageAddress, sameAddress } = await loadFile('Resources')
  assert.equal(pageAddress(at('off.html')), at('off.html'))
  assert.equal(pageAddress(at('a b/中.html?x=1 2&y=%20#p q')), at('a%20b/%E4%B8%AD.html?x=1%202&y=%20#p%20q'))
  assert.equal(pageAddress(pageAddress(at("a.html?q='100%'#50%"))), pageAddress(at("a.html?q='100%'#50%")))
  for (const bad of ['https://a.test/', at('../a.html'), at('a.html?\ud800')]) assert.equal(pageAddress(bad), '')
  assert.equal(sameAddress(at('a.html#x'), at('a.html')), true)
  assert.equal(sameAddress(at('a.html?b'), at('a.html')), false)
  assert.equal(sameAddress('', ''), false)
})

// ---- 定时器 ----
test('an alarm due while its background is down waits for it, others go on', async () => {
  const running = new Set([B])
  const { made, time, fired } = await alarms('', id => running.has(id))
  const start = time.now
  made.set(A, { name: 'once', scheduledTime: start + 30_000 })
  made.set(B, { name: 'other', scheduledTime: start + 60_000 })
  await time.advance(100_000)
  assert.deepEqual(fired, [['b', 'other', start + 60_000]])
  assert.equal(made.list(A).length, 1)
  assert.equal(time.timers.size, 0)
  running.add(A)
  made.check()
  assert.deepEqual(fired.at(-1), ['a', 'once', start + 30_000])
  assert.deepEqual(made.list(A), [])
})

test('the host tells when a background can take events', async () => {
  const calls = []
  const { host, state, started } = await fixture({ started: () => calls.push(host.isReady(A)) })
  assert.equal(host.isReady(A), false)
  await started()
  assert.deepEqual(calls, [true])
  host.failed(state.pages[0].webId)
  assert.equal(host.isReady(A), false)
})

async function alarms(saved = '', running = () => true) {
  const { AlarmClock } = await loadFile('Alarms')
  const time = clock()
  const fired = []
  const kept = { text: saved }
  const made = new AlarmClock({
    now: () => time.now, later: time.later, save: text => { kept.text = text }, isReady: running,
    fire: (id, alarm) => fired.push([id[0], alarm.name, alarm.scheduledTime])
  }, saved)
  return { made, time, fired, kept }
}

test('a one-time alarm fires once, a repeating one keeps its rhythm', async () => {
  const { made, time, fired } = await alarms()
  const start = time.now
  made.set(A, { name: 'once', scheduledTime: start + 60_000 })
  made.set(A, { name: 'often', scheduledTime: start + 30_000, periodInMinutes: 1 })
  await time.advance(150_000)
  assert.deepEqual(fired, [['a', 'often', start + 30_000], ['a', 'once', start + 60_000], ['a', 'often', start + 90_000],
    ['a', 'often', start + 150_000]])
  assert.deepEqual(made.list(A).map(alarm => [alarm.name, alarm.scheduledTime]), [['often', start + 210_000]])
})

test('alarms missed while suspended fire once', async () => {
  const { made, time, fired } = await alarms()
  const start = time.now
  made.set(A, { name: 'often', scheduledTime: start + 60_000, periodInMinutes: 1 })
  // 挂起：时间过去了，计时器没有跑
  time.now += 600_500
  made.check()
  assert.deepEqual(fired, [['a', 'often', start + 60_000]])
  assert.equal(made.list(A)[0].scheduledTime, start + 660_000)
  made.check()
  assert.equal(fired.length, 1)
})

test('alarms of the same name are replaced, others and other extensions are untouched', async () => {
  const { made, time, fired } = await alarms()
  made.set(A, { name: 'x', scheduledTime: time.now + 30_000 })
  made.set(A, { name: 'x', scheduledTime: time.now + 90_000 })
  made.set(B, { name: 'x', scheduledTime: time.now + 30_000 })
  await time.advance(40_000)
  assert.deepEqual(fired.map(one => one[0]), ['b'])
  assert.equal(made.clear(A, 'none'), false)
  assert.equal(made.clear(A, 'x'), true)
  assert.deepEqual(made.list(A), [])
  assert.equal(time.timers.size, 0)
})

test('alarms survive a restart but not the end of their extension', async () => {
  const first = await alarms()
  const due = first.time.now + 3_600_000
  first.made.set(A, { name: '中', scheduledTime: due, periodInMinutes: 60 })
  first.made.set(B, { name: 'b', scheduledTime: due })
  first.made.forget(B)
  const second = await alarms(first.kept.text)
  assert.deepEqual(second.made.list(A), [{ name: '中', scheduledTime: due, periodInMinutes: 60 }])
  assert.deepEqual(second.made.list(B), [])
  // 检查之前不触发：扩展还没有启动
  await second.time.advance(3_700_000)
  assert.deepEqual(second.fired, [])
  second.made.check()
  assert.equal(second.fired.length, 1)
})

test('damaged saved alarms are ignored and one extension cannot make them without limit', async () => {
  for (const text of ['{', 'null', '5', '[null,5,{}]', `[{"id":"${A}","name":"x","scheduledTime":"5"}]`, '[{"id":"../x","name":"x","scheduledTime":5}]']) {
    const { made } = await alarms(text)
    made.check()
    assert.deepEqual(made.list(A), [], text)
  }
  const { made, time } = await alarms()
  for (let i = 0; i < 500; i++) made.set(A, { name: 'n' + i, scheduledTime: time.now + 1e9 })
  assert.throws(() => made.set(A, { name: 'more', scheduledTime: time.now }))
  made.set(A, { name: 'n1', scheduledTime: time.now + 1e9 })
  made.set(B, { name: 'n1', scheduledTime: time.now + 1e9 })
})

test('a far alarm does not overflow the system timer', async () => {
  const { made, time, fired } = await alarms()
  made.set(A, { name: 'far', scheduledTime: time.now + 90 * 86_400_000 })
  assert.ok([...time.timers][0].at - time.now <= 2 ** 31 - 1)
  await time.advance(90 * 86_400_000)
  assert.equal(fired.length, 1)
})

// ---- 后台页面 ----
test('the background script is read from the manifest', async () => {
  const { backgroundScript } = await loadFile('BackgroundPage')
  const read = background => backgroundScript(JSON.stringify({ background }))
  assert.deepEqual(read({ service_worker: 'background.js' }), { path: 'background.js', isModule: false })
  assert.deepEqual(read({ service_worker: '/js/background.js', type: 'module' }), { path: 'js/background.js', isModule: true })
  assert.deepEqual(read({ service_worker: './a.js', type: 'classic' }), { path: 'a.js', isModule: false })
  for (const background of [undefined, null, [], {}, { service_worker: '' }, { service_worker: 5 }, { page: 'a.html' }]) {
    assert.equal(read(background), undefined)
  }
  assert.equal(backgroundScript('{'), undefined)
  assert.equal(backgroundScript('\ufeff{"background":{"service_worker":"a.js"}}').path, 'a.js')
})

test('the page sits beside the script and loads everything from the body as files', async () => {
  const { backgroundPage, besideScript } = await loadFile('BackgroundPage')
  assert.equal(besideScript('js/lib/bg.js', '_x.html'), 'js/lib/_x.html')
  assert.equal(besideScript('bg.js', '_x.html'), '_x.html')
  const text = backgroundPage([at('_starreach/shim.js'), at('lib.js')], at('js/bg.js'), true)
  assert.match(text, /^<!DOCTYPE html>/i)
  const body = text.split('<body>')[1]
  assert.deepEqual([...body.matchAll(/<script(?: type="(module)")? src="([^"]*)"><\/script>/g)].map(m => [m[1], m[2]]),
    [[undefined, at('_starreach/shim.js')], [undefined, at('lib.js')], ['module', at('js/bg.js')]])
  assert.equal((text.match(/<script/g) ?? []).length, 3)
  assert.equal(backgroundPage([], at('a.js'), false).includes('module'), false)
})

test('importScripts with literal names is found and resolved against the calling script', async () => {
  const { importedScripts } = await loadFile('BackgroundPage')
  const find = (text, from = 'js/bg.js') => importedScripts(text, from)
  assert.deepEqual(find(`importScripts('a.js', "../b.js",\n '/c.js', './d/e.js');self.importScripts(\`f.js\`)`),
    ['js/a.js', 'b.js', 'c.js', 'js/d/e.js', 'js/f.js'])
  assert.deepEqual(find(`importScripts('a.js');importScripts('a.js')`), ['js/a.js'])
  assert.deepEqual(find(`// importScripts('a.js')\n * importScripts('a.js')\n`), [])
  for (const text of ['importScripts(name)', "importScripts('a.js', name)", 'importScripts(`${x}.js`)', 'importScripts()',
    "importScripts('https://evil.test/a.js')", "importScripts('//evil.test/a.js')", "importScripts('../../a.js')", "myimportScripts('a.js')"]) {
    assert.deepEqual(find(text), [], text)
  }
})

// worker.js 在假的网页里运行
function worker({ imported = [], isNew = false, isModule = false } = {}) {
  const listeners = []
  const calls = []
  const page = vm.createContext({
    listeners, calls, URL, setTimeout, Event: class { constructor(type) { this.type = type } },
    DOMException: class extends Error { constructor(message, name) { super(message); this.name = name } },
    chrome: { tabs: { create: async given => { calls.push(given.url) } } }
  })
  vm.runInContext(`var window = globalThis, self = globalThis
    var addEventListener = (type, f) => listeners.push({ type, f })
    var dispatchEvent = e => { calls.push(e.type); for (const l of listeners) if (l.type === e.type) l.f(e); return true }`, page)
  const options = { script: at('js/bg.js'), scope: at(''), imported, isNew, isModule }
  vm.runInContext(`(${WORKER}\n)(${JSON.stringify(options)})`, page)
  return { page, calls, run: code => vm.runInContext(code, page), loaded: () => page.dispatchEvent({ type: 'DOMContentLoaded' }) }
}

test('importScripts accepts what was loaded in advance and refuses the rest', () => {
  const { run } = worker({ imported: [at('js/a.js')] })
  assert.equal(run(`importScripts('a.js', '/js/a.js', '${at('js/a.js')}'); importScripts()`), undefined)
  assert.throws(() => run(`importScripts('b.js')`), { name: 'NetworkError' })
  assert.throws(() => worker({ isModule: true }).run(`importScripts('a.js')`), { name: 'TypeError' })
})

test('install and activate run in order for a new version only', async () => {
  const fresh = worker({ isNew: true })
  fresh.run(`var order = []
    self.addEventListener('install', e => { self.skipWaiting(); e.waitUntil(new Promise(r => setTimeout(() => { order.push('installed'); r() }, 5))) })
    self.addEventListener('install', e => e.waitUntil(Promise.reject(new Error('no'))))
    self.onactivate = e => { order.push('active'); e.waitUntil(clients.claim()) }`)
  fresh.loaded()
  await new Promise(resolve => setTimeout(resolve, 20))
  assert.deepEqual([...fresh.page.order], ['installed', 'active'])
  const usual = worker()
  usual.loaded()
  await settle()
  assert.deepEqual(usual.calls, ['DOMContentLoaded'])
})

test('common worker objects answer without throwing', async () => {
  const { run, calls } = worker()
  assert.equal(run('registration.scope'), at(''))
  assert.equal(run('serviceWorker.scriptURL'), at('js/bg.js'))
  assert.equal((await run('clients.matchAll()')).length, 0)
  await run(`clients.openWindow('https://a.test/')`)
  assert.deepEqual(calls, ['https://a.test/'])
  await assert.rejects(run(`registration.showNotification('x')`))
})

test('the platform side stops an extension before its files change and only runs in debug builds', () => {
  const shared = source('model/extensions/SharedQueuePlatform')
  assert.match(shared, /finish: [^\n]*\n?[^\n]*this\.paused\(prepared\.id/)
  assert.match(shared, /remove: [^\n]*this\.paused\(id/)
  const browser = source('components/Browser')
  assert.equal(browser.match(/ExtensionBackground\(/g).length, 1)
  assert.match(browser, /if \(BuildProfile\.DEBUG\) \{\s*(\/\/[^\n]*\s*)*ExtensionBackground\(\{/)
})

test('stopping an extension cancels its proxied requests and forgets its permissions', async () => {
  const { runtime, state, view } = await app()
  const shown = view()
  await runtime.begin(shown.show)
  await calm()
  const [page] = shown.pages
  const [, key] = page.files.get('_starreach/shim.js').match(/\("(\w+)","background"\)/)
  const { token } = runtime.sessions.open(key, page.webId, page.address)
  assert.deepEqual([state.closed, state.forgotten], [[], []])
  state.list = [item(A, '1.0', false)]
  runtime.changed()
  assert.deepEqual([state.closed, state.forgotten], [[token], [A]])
  runtime.end(shown.show)
})

// ---- 标签页 ----
const risky = (id = A, extra = {}) => ({ ...item(id), info: { ...info('1.0'), hasPageScripts: true }, riskAccepted: true, ...extra })
const PAGE = 'https://page.test/'
// 已经检查过模块的扩展，与重新打开应用时相同
async function browsing(list, files, checked = [A, B]) {
  const made = await app(list, files)
  for (const id of checked) made.state.saved.set('modules:' + id, JSON.stringify({ version: '1.0', paths: ['m.js'] }))
  made.tab = (tabId = 7, incognito = false) => {
    const pane = { scripts: [], names: [], frame: PAGE, isWatched: false, shown: 0 }
    pane.view = made.runtime.openTab(tabId, incognito, (scripts, isWatched) => { pane.scripts = scripts; pane.isWatched = isWatched; pane.shown++ })
    pane.controller = { registerJavaScriptProxy: (object, name, methods) => { pane.names.push(name); pane.bridge = object; pane.methods = methods },
      deleteJavaScriptRegister: name => { pane.names = pane.names.filter(one => one !== name) },
      getLastJavascriptProxyCallingFrameUrl: () => pane.frame }
    pane.key = (at = 0) => pane.scripts[at].script.match(/\}\)\("(\w+)","\w+",\[/)[1]
    pane.open = key => {
      const text = pane.bridge.open(key ?? pane.key())
      const cut = text.indexOf('\n')
      return text === '' ? undefined : { ...JSON.parse(text.slice(0, cut)), start: JSON.parse(text.slice(cut + 1)) }
    }
    // 取走现在有的内容，返回指定调用的结果
    pane.outcome = (token, ticket) => {
      const text = pane.bridge.take(token)
      const cut = text.indexOf('\n')
      const { items } = JSON.parse(text.slice(0, cut))
      let at = cut + 1
      for (let i = 0; i < items.length; i += 3) {
        if (String(items[i]) === ticket) return JSON.parse(text.slice(at, at + items[i + 1]))
        at += items[i + 1] + items[i + 2]
      }
    }
    return pane
  }
  return made
}
const door = () => { const made = { calls: [] }; for (const name of ['open', 'ring', 'finish']) made[name] = () => { made.calls.push(name) }; return made }

test('a restored tab gets its scripts and its start data before any background has started', async () => {
  const { tab } = await browsing([risky()], packaged())
  const pane = tab()
  assert.equal(pane.scripts.length, 1)
  assert.match(pane.scripts[0].script, new RegExp('PAGE ' + A))
  pane.view.attached(pane.controller)
  assert.deepEqual(pane.names, ['starreachExtension'])
  pane.view.starting(PAGE)
  const opened = pane.open()
  pane.view.navigated(PAGE)
  assert.deepEqual(opened.start.modules, ['m.js'])
  // 握手早于跳转通知，会话仍然有效
  const address = pane.bridge.moduleUrl(opened.token, 'm.js')
  assert.match(address, new RegExp('^starreach-extension://' + A + '/m.js[?]starreach-module='))
  assert.equal(pane.bridge.moduleUrl(opened.token, 'plain.js'), '')
  assert.equal(served.at(-1).id, undefined)
})

test('a message sent before the backgrounds start waits for them', async () => {
  const { runtime, tab, view } = await browsing([risky()], packaged())
  const pane = tab(), shown = view()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  const { token } = pane.open()
  const ticket = pane.bridge.call(token, 'runtime.sendMessage', '{}', '1')
  await calm()
  assert.equal(pane.outcome(token, ticket), undefined)
  await runtime.begin(shown.show)
  await calm()
  // 后台已经在启动，仍在等它的监听
  assert.equal(pane.outcome(token, ticket), undefined)
  const [page] = shown.pages
  const [, key] = page.files.get('_starreach/shim.js').match(/\("(\w+)","background"\)/)
  const session = runtime.sessions.open(key, page.webId, page.address)
  const pushed = []
  runtime.router.join(session, head => { pushed.push(JSON.parse(head)); return true })
  runtime.router.listen(session, 'runtime.onMessage', true)
  runtime.bridge.call(page.webId, page.address, session.token, 'page.ready', '{}', '')
  await calm()
  assert.deepEqual(pushed.map(head => head.type), ['message'])
  assert.deepEqual([pushed[0].sender.frameId, pushed[0].sender.tab.id], [0, 7])
  runtime.end(shown.show)
})

test('nothing reaches a tab without an extension that may run', async () => {
  for (const list of [[], [risky(A, { enabled: false })], [risky(A, { riskAccepted: false })]]) {
    const { tab } = await browsing(list, packaged())
    const pane = tab()
    pane.view.attached(pane.controller)
    assert.deepEqual([pane.scripts, pane.names], [[], []])
  }
  const { runtime, view } = await browsing([risky(A, { riskAccepted: false })], packaged())
  const shown = view()
  await runtime.begin(shown.show)
  await calm()
  assert.deepEqual(shown.pages, [])
  runtime.end(shown.show)
})

test('switching reaches open tabs: accepted ones connect, disabled ones lose scripts, key and session', async () => {
  const { queue, tab } = await browsing([risky(A, { riskAccepted: false })], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  queue.setSwitch(A, 'riskAccepted', true)
  assert.deepEqual([pane.scripts.length, pane.names.length], [1, 1])
  const key = pane.key()
  const { token } = pane.open()
  queue.setSwitch(A, 'enabled', false)
  assert.deepEqual([pane.scripts, pane.names], [[], []])
  assert.equal(pane.open(key), undefined)
  assert.equal(pane.bridge.call(token, 'storage.get', '{}', ''), '')
  assert.equal(pane.bridge.take(token), '')
  queue.setSwitch(A, 'enabled', true)
  assert.notEqual(pane.key(), key)
  assert.equal(pane.names.length, 1)
})

test('an unrelated change keeps the scripts and keys of an open tab', async () => {
  const { queue, tab } = await browsing([risky(), risky(B)], { ...packaged(), ...packaged(B) })
  const pane = tab()
  const [first] = pane.scripts
  queue.setSwitch(B, 'enabled', false)
  assert.equal(pane.scripts.length, 1)
  assert.equal(pane.scripts[0], first)
})

test('an extension for one site cannot be reached from another, even with its key', async () => {
  const site = matches => ({ ...PAGE_MANIFEST, content_scripts: [{ matches, js: ['page.js'] }] })
  const { tab } = await browsing([risky(), risky(B)], { ...packaged(A, site([PAGE + '*'])), ...packaged(B, site(['https://other.test/*'])) })
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  assert.notEqual(pane.open(pane.key(0)), undefined)
  assert.equal(pane.open(pane.key(1)), undefined)
  pane.view.navigated('https://other.test/')
  pane.frame = 'https://other.test/x'
  assert.equal(pane.open(pane.key(0)), undefined)
  assert.notEqual(pane.open(pane.key(1)), undefined)
  // 系统给不出框架地址时也不行
  pane.controller.getLastJavascriptProxyCallingFrameUrl = () => { throw new Error('gone') }
  assert.equal(pane.open(pane.key(1)), undefined)
})

test('a storage change is passed on together with the page that made it', async () => {
  const { runtime, state } = await app()
  const sent = []
  runtime.router.emit = (...given) => { sent.push(given) }
  const from = { token: 't' }
  state.storageChanged(A, 'storage.onChanged', 'x', true, from)
  assert.deepEqual(sent, [[A, 'storage.onChanged', 'x', true, from]])
})

test('incognito tabs cannot fetch the files of an extension that is not on there', async () => {
  const { state, serving: work, first, second } = await serving(undefined)
  state.manifest = JSON.stringify(PAGE_MANIFEST)
  const address = (await first(at('m.js'), { frame: PAGE })).headers.location
  work.incognito = true
  assert.equal(second(address).status, 403)
  state.list = [{ ...item(A), incognito: true }]
  assert.equal(second(address).status, 200)
  const { tab } = await browsing([risky(A, { incognito: true })], packaged())
  const pane = tab(8, true)
  pane.view.attached(pane.controller)
  assert.equal(pane.view.intercept('u').incognito, true)
})

test('incognito tabs take only the extensions that are on there', async () => {
  const { queue, tab } = await browsing([risky(), risky(B, { incognito: true })], { ...packaged(), ...packaged(B) })
  const pane = tab(8, true)
  assert.equal(pane.scripts.length, 1)
  assert.match(pane.scripts[0].script, new RegExp('PAGE ' + B))
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  const { token } = pane.open()
  queue.setSwitch(B, 'incognito', false)
  assert.deepEqual(pane.scripts, [])
  assert.equal(pane.bridge.call(token, 'storage.get', '{}', ''), '')
  assert.equal(pane.bridge.take(token), '')
})

test('an update withdraws the old scripts before its files change and checks the modules again', async () => {
  const files = packaged()
  const { queue, state, tab } = await browsing([risky()], files)
  const pane = tab()
  pane.view.attached(pane.controller)
  let during
  state.step = async () => {
    during = pane.scripts.length
    files[`/f/extensions/${A}/page.js`] = 'NEW'
    state.list = [{ ...risky(), info: { ...risky().info, version: '2.0' } }]
    return true
  }
  await queue.start(A)
  assert.equal(during, 0)
  await calm()
  assert.match(pane.scripts[0].script, /NEW/)
  assert.deepEqual(JSON.parse(state.saved.get('modules:' + A)), { version: '2.0', paths: ['m.js'] })
})

test('a first check of the modules that ends after switching off injects nothing', async () => {
  const { queue, state, tab } = await browsing([risky()], packaged(), [])
  let done
  state.scan = new Promise(resolve => { done = resolve })
  const pane = tab()
  assert.deepEqual(pane.scripts, [])
  queue.setSwitch(A, 'enabled', false)
  done()
  await calm()
  assert.deepEqual(pane.scripts, [])
  assert.equal(state.saved.get('modules:' + A), undefined)
})

test('a crashed renderer gets new keys, a closed tab leaves no session', async () => {
  const { runtime, tab } = await browsing([risky()], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  const key = pane.key()
  pane.view.rendererExited()
  assert.notEqual(pane.key(), key)
  assert.equal(pane.open(key), undefined)
  assert.notEqual(pane.open(), undefined)
  pane.view.closed()
  assert.equal(pane.open(), undefined)
  assert.equal(runtime.tabs.views.length, 0)
})

test('a closed tab takes the bridge off its web view, and finishes even when the view is gone', async () => {
  const { runtime, tab } = await browsing([risky()], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.closed()
  assert.deepEqual(pane.names, [])
  const gone = tab(8)
  gone.view.attached(gone.controller)
  const { prepared } = served.at(-1)
  prepared.add(at('m.js'), { location: '', path: 'm.js', csp: '', toPage: true }, '', prepared.version(A))
  gone.controller.deleteJavaScriptRegister = () => { throw new Error('gone') }
  gone.view.closed()
  assert.equal(prepared.size, 0)
  assert.equal(runtime.tabs.views.length, 0)
})

test('an extension cannot open tabs without end, or addresses that are not web pages', async () => {
  const { runtime, tab } = await browsing([risky()], packaged())
  tab()
  const opened = []
  let next = 9
  runtime.tabs.use({ states: () => [], open: url => { opened.push(url); return next }, refused: () => {} })
  for (const url of ['https://', 'https://u:p@x.test/', 'https://x.test/a b', 'file:///x']) {
    assert.equal(await runtime.tabs.create(A, url, true), undefined, url)
  }
  assert.deepEqual(opened, [])
  next = -1
  assert.equal(await runtime.tabs.create(A, 'https://new.test/', true), undefined)
  next = 9
  for (let i = 0; i < 20; i++) await runtime.tabs.create(A, 'https://new.test/' + i, false)
  assert.equal(opened.length, 10)
})

test('a failed check of the modules is tried again when another tab opens, but not forever', async () => {
  const { runtime, state, tab } = await browsing([risky()], packaged(), [])
  state.scan = Promise.reject(new Error('busy'))
  state.scan.catch(() => {})
  tab()
  await calm()
  assert.equal(state.scans, 1)
  state.scan = undefined
  const pane = tab(8)
  await calm()
  assert.equal(state.scans, 2)
  assert.equal(pane.scripts.length, 1)
  const bad = await browsing([risky()], packaged(), [])
  bad.state.scan = Promise.reject(new Error('broken'))
  bad.state.scan.catch(() => {})
  for (let i = 0; i < 6; i++) {
    bad.tab(i + 1)
    await calm()
  }
  assert.equal(bad.state.scans, 3)
  // 文件换过之后重新计数
  bad.runtime.tabs.forget(A)
  bad.tab(9)
  await calm()
  assert.equal(bad.state.scans, 4)
})

test('an extension whose page scripts are too large together is not injected', async () => {
  const big = 'x'.repeat(6 * 1024 * 1024)
  const files = n => ({ ...packaged(A, { ...PAGE_MANIFEST, content_scripts: Array.from({ length: n }, () => ({ matches: ['<all_urls>'], js: ['page.js'] })) }),
    [`/f/extensions/${A}/page.js`]: big })
  assert.equal((await browsing([risky()], files(2))).tab().scripts.length, 1)
  assert.equal((await browsing([risky()], files(3))).tab().scripts.length, 0)
})

test('tab changes are only compared for extensions that listen, and the first change after that is not lost', async () => {
  const { runtime, tab, view } = await browsing([risky()], packaged())
  tab()
  const shown = view()
  await runtime.begin(shown.show)
  await calm()
  let read = 0
  const state = { id: 7, active: true, incognito: false, loading: false, url: PAGE, get title() { read++; return 'P' + state.n }, n: 0 }
  runtime.tabs.use({ states: () => [{ ...state }], open: () => 9 })
  const emitted = []
  const emit = runtime.router.emit.bind(runtime.router)
  runtime.router.emit = (...given) => { emitted.push(given[1] + JSON.parse(given[2])[1]?.title); emit(...given) }
  for (state.n = 1; state.n < 4; state.n++) runtime.tabs.tabsChanged()
  assert.deepEqual(emitted, [])
  const [page] = shown.pages
  const [, key] = page.files.get('_starreach/shim.js').match(/\("(\w+)","background"\)/)
  const session = runtime.sessions.open(key, page.webId, page.address)
  runtime.router.join(session, () => true)
  runtime.router.listen(session, 'tabs.onUpdated', true)
  state.n = 5
  runtime.tabs.tabsChanged()
  assert.deepEqual(emitted, ['tabs.onUpdatedP5'])
  runtime.end(shown.show)
})

test('the first tab change after the start, or after an extension is enabled, is reported', async () => {
  const { runtime, queue, tab } = await browsing([risky()], packaged())
  tab()
  const state = { id: 7, active: true, incognito: false, loading: false, url: PAGE, title: 'one' }
  runtime.router.isHeard = () => true
  const told = []
  runtime.router.emit = (id, name, data) => { told.push(JSON.parse(data)[1]?.title) }
  runtime.tabs.use({ states: () => [{ ...state }], open: () => 9 })
  state.title = 'two'
  runtime.tabs.tabsChanged()
  assert.deepEqual(told, ['two'])
  queue.setSwitch(A, 'enabled', false)
  await calm()
  // 停用期间的变化不用补报
  state.title = 'three'
  runtime.tabs.tabsChanged()
  queue.setSwitch(A, 'enabled', true)
  await calm()
  state.title = 'four'
  // 别的原因引起的刷新不能吞掉还没报告的变化
  tab(8)
  runtime.tabs.tabsChanged()
  assert.deepEqual(told, ['two', 'four'])
})

test('extensions see, open and follow tabs within their permissions', async () => {
  const { runtime, tab } = await browsing([risky()], packaged())
  tab()
  const states = [{ id: 7, active: true, incognito: false, loading: false, url: PAGE, title: 'P' },
    { id: 8, active: false, incognito: true, loading: false, url: 'https://secret.test/', title: 'S' }]
  const opened = [], told = []
  let next = 9
  const source = { states: () => states.slice(), open: (url, active) => { opened.push([url, active]); return next }, refused: reason => { told.push(reason) } }
  assert.deepEqual(runtime.tabs.list(A), [])
  runtime.tabs.use(source)
  assert.deepEqual(runtime.tabs.list(A).map(one => [one.id, one.url]), [[7, PAGE]])
  assert.deepEqual(runtime.tabs.list(B), [])
  assert.deepEqual(await runtime.tabs.create(A, 'https://new.test/', true), { id: 9, active: true })
  assert.equal(await runtime.tabs.create(A, at('options.html#general'), true), undefined)
  assert.deepEqual(opened, [['https://new.test/', true]])
  assert.deepEqual(told, ['own'])
  assert.equal(await runtime.tabs.create(A, 'https://', true), undefined)
  assert.deepEqual(told, ['own'])
  // 标签页已满，界面没有打开
  next = -1
  assert.equal(await runtime.tabs.create(A, 'https://guide.test/', true), undefined)
  assert.deepEqual(told, ['own', 'full'])
  // 一分钟内太多：没有打开也要告诉用户，但只说一次
  for (let i = 0; i < 20; i++) await runtime.tabs.create(A, at('options.html'), true)
  assert.deepEqual(told, ['own', 'full', ...Array(7).fill('own'), 'often'])
  const events = []
  runtime.router.isHeard = () => true
  runtime.router.emit = (...given) => { events.push(given) }
  runtime.tabs.tabsChanged()
  states[0] = { ...states[0], title: 'Q' }
  states[1] = { ...states[1], title: 'hidden' }
  runtime.tabs.tabsChanged()
  assert.deepEqual(events.map(([id, name, data]) => [id, name, JSON.parse(data)[1]]), [[A, 'tabs.onUpdated', { title: 'Q' }]])
})

test('a module asked for before the browser knows the page is judged by the page that got its address', async () => {
  const { ask, first, second, state } = await serving(undefined)
  state.manifest = JSON.stringify(PAGE_MANIFEST)
  const url = served.scheme.modules.issue(A, 'm.js', PAGE)
  assert.equal((await ask(url, { type: 13 })).status, 403)
  const got = await ask(url, { site: 'cross-site' })
  assert.equal(got.status, 200)
  assert.equal((await ask(url, { site: 'cross-site' })).status, 403)
  // 一次性地址只是很短的一段，它依次加载开门的一段和正文
  const [opening, body] = [...got.text.matchAll(/import[^"]*"([^"]+)"/g)].map(found => found[1])
  assert.equal(opening, url + '&starreach-part=open')
  assert.equal((await ask(opening, { site: 'cross-site' })).text, `starreach_${A}("open",import.meta.url);`)
  const moved = await first(body, { site: 'cross-site' })
  const file = `FILE /f/extensions/${A}/m.js`
  assert.equal(second(moved.headers.location).text, `const {chrome,globalThis,window,self,fetch}=starreach_${A}("take",${file.length});${file}`)
  for (const used of [opening, body]) assert.equal((await ask(used, { site: 'cross-site' })).status, 403)
  // 同一个 window 里再运行一次的脚本，用另一个取用函数
  const again = await ask(served.scheme.modules.issue(A, 'm.js', PAGE) + '&starreach-run=2', { site: 'cross-site' })
  const parts = [...again.text.matchAll(/import[^"]*"([^"]+)"/g)].map(found => found[1])
  assert.match(again.text, new RegExp(`;starreach_${A}_2\\("close"\\);$`))
  assert.equal((await ask(parts[0], { site: 'cross-site' })).text, `starreach_${A}_2("open",import.meta.url);`)
  const other = await first(parts[1], { site: 'cross-site' })
  assert.notEqual(other.headers.location, moved.headers.location)
  assert.match(second(other.headers.location).text, new RegExp(`=starreach_${A}_2\\("take",`))
  // 下一次加载，正文最终的地址不变
  await ask(served.scheme.modules.issue(A, 'm.js', PAGE), { site: 'cross-site' })
  assert.equal((await first(body, { site: 'cross-site' })).headers.location, moved.headers.location)
  assert.equal((await ask(at('m.js'), { site: 'cross-site' })).status, 403)
})

test('the web component is only changed in debug builds', () => {
  const pane = source('components/WebPane')
  assert.match(pane, /if \(BuildProfile\.DEBUG\) \{[^}]*extensionRuntime\(/)
  assert.equal(pane.match(/extensionRuntime\(/g).length, 1)
  assert.match(pane, /if \(event\.isMainFrame && !event\.isSameDocument\) \{\s*this\.extensions\?\.navigated/)
})

// ---- 门铃 ----
const WAIT = number => at('_starreach/wait/' + number)

test('the never-ending request is answered at once, stays open and carries nothing but filler', async () => {
  const { knock, state } = await serving(undefined)
  const got = knock(WAIT('n'.repeat(32)), { frame: PAGE })
  // 没有等待：登记表和文件都不读
  assert.equal(state.bells.length, 1)
  const [id, frame, number, bell] = state.bells[0]
  assert.deepEqual([id, frame, number], [A, PAGE, 'n'.repeat(32)])
  bell.open()
  assert.equal(got.status, 200)
  assert.equal(got.headers['cache-control'], 'no-store')
  assert.equal(got.headers['access-control-allow-origin'], '*')
  assert.equal(got.headers['cross-origin-resource-policy'], 'cross-origin')
  bell.ring()
  bell.ring()
  await calm()
  assert.deepEqual([got.sizes, got.ended], [[16, 16], 0])
  bell.finish()
  assert.equal(got.ended, 1)
  got.stop()
  assert.deepEqual(state.stopped, ['n'.repeat(32)])
})

test('a never-ending request that is not accepted ends at once', async () => {
  const { knock, state } = await serving(undefined)
  state.accepts = false
  const refused = knock(WAIT('n'.repeat(32)))
  assert.deepEqual([refused.status, refused.ended], [403, 1])
  // 它停止时不能当成有效的那一个断开
  assert.deepEqual(state.refused, ['n'.repeat(32)])
  state.accepts = true
  state.bells = []
  // 只认脚本发起的 GET，打开成网页、当脚本或图片加载的都不算
  for (const given of [{ type: 0 }, { type: 1 }, { type: 3 }, { method: 'POST' }]) {
    const got = knock(WAIT('n'.repeat(32)), given)
    assert.deepEqual([got.status >= 400, got.ended], [true, 1])
  }
  assert.equal(state.refused.length, 5)
  for (const url of [WAIT(''), WAIT('a/b'), WAIT('n'.repeat(65)), WAIT('é'.repeat(20))]) {
    knock(url)
    await calm()
  }
  assert.deepEqual(state.bells, [])
})

test('a request for a file that the browser cancels is not a doorbell', async () => {
  const { knock, state } = await serving(undefined)
  knock(at('a.js')).stop()
  await calm()
  assert.deepEqual(state.stopped, [])
})

test('web pages and extension pages are given every method of the bridge', async () => {
  const { runtime, tab, view } = await browsing([risky()], packaged())
  const pane = tab(), shown = view()
  pane.view.attached(pane.controller)
  await runtime.begin(shown.show)
  await calm()
  let hosted
  runtime.attach(shown.pages[0], { registerJavaScriptProxy: (object, name, methods) => { hosted = { object, methods } }, loadUrl() {} })
  for (const { object, methods } of [hosted, { object: pane.bridge, methods: pane.methods }]) {
    const own = Object.getOwnPropertyNames(Object.getPrototypeOf(object)).filter(name => name !== 'constructor' && name !== 'frameUrl')
    assert.deepEqual([...methods].sort(), own.sort())
    assert.deepEqual([...methods].sort(), ['call', 'moduleUrl', 'open', 'renewBell', 'take'])
  }
  runtime.end(shown.show)
})

test('the never-ending request of a tab ends when the page, the tab, the extension or the renderer goes away', async () => {
  for (const leave of [({ pane }) => pane.view.navigated('https://next.test/'), ({ pane }) => pane.view.closed(),
    ({ queue }) => queue.setSwitch(A, 'enabled', false), ({ pane }) => pane.view.rendererExited()]) {
    const made = await browsing([risky()], packaged())
    const pane = made.tab()
    pane.view.attached(pane.controller)
    pane.view.navigated(PAGE)
    const { bells } = served.at(-1)
    const { bell } = pane.open()
    const ring = door()
    assert.equal(bells.connect(A, '', bell, ring), true)
    assert.deepEqual(ring.calls, ['open', 'ring'])
    leave({ ...made, pane })
    assert.deepEqual(ring.calls, ['open', 'ring', 'finish'], String(leave))
  }
})

test('the never-ending request of a background ends when it is rebuilt, and only its own web view may use the number', async () => {
  const { runtime, tab, view } = await browsing([risky()], packaged())
  const pane = tab(), shown = view()
  pane.view.attached(pane.controller)
  const other = served.at(-1).bells
  await runtime.begin(shown.show)
  await calm()
  const [page] = shown.pages
  let object
  runtime.attach(page, { registerJavaScriptProxy: given => { object = given }, loadUrl() {}, getLastJavascriptProxyCallingFrameUrl: () => page.address })
  const { bells } = served.at(-1)
  const [, key] = page.files.get('_starreach/shim.js').match(/\("(\w+)","background"\)/)
  const text = object.open(key)
  const { bell } = JSON.parse(text.slice(0, text.indexOf('\n')))
  const ring = door()
  assert.equal(other.connect(A, '', bell, ring), false)
  assert.equal(bells.connect(A, page.address, bell, ring), true)
  runtime.failed(page.webId)
  await calm()
  assert.equal(ring.calls.at(-1), 'finish')
  runtime.end(shown.show)
})

test('a refused never-ending request that stops does not end the accepted one', async () => {
  const { tab } = await browsing([risky()], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  const { bell: number, token } = pane.open(), { bells } = served.at(-1), mine = door()
  assert.equal(bells.connect(A, PAGE, number, mine), true)
  assert.equal(bells.connect(A, PAGE, number, door()), false)
  bells.refused(number)
  const rings = async () => {
    const before = mine.calls.length
    pane.bridge.take(token)
    pane.bridge.call(token, 'unknown', '{}', '')
    await calm()
    return mine.calls.length - before
  }
  bells.stopped(number)
  assert.equal(await rings(), 1)
  bells.stopped(number)
  assert.equal(await rings(), 0)
})

test('a cancelled never-ending request does not end the session', async () => {
  const { tab } = await browsing([risky()], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  const { bells } = served.at(-1)
  const { token, bell } = pane.open()
  bells.connect(A, PAGE, bell, door())
  bells.stopped(bell)
  const next = pane.bridge.renewBell(token)
  assert.notEqual(next, '')
  assert.equal(bells.connect(A, PAGE, next, door()), true)
})

test('a tab reports navigations that do not show a new page', async () => {
  const { runtime, tab } = await browsing([risky()], packaged())
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  pane.view.starting('https://file.test/a.zip')
  pane.view.abandoned('https://file.test/a.zip')
  assert.deepEqual(runtime.sessions.webs.map(web => web.pending), [[]])
})

test('the web component tells about failed, stopped and downloaded navigations, but not about finished pages', () => {
  const pane = source('components/WebPane')
  assert.match(pane, /onBeforeDownload\(item => \{\s*this\.extensions\?\.abandoned\(item\.getUrl\(\)\)/)
  // 预先加载的请求失败不算
  assert.match(pane, /onErrorReceive\([^\n]*\n\s*if \(event\.request\.isMainFrame\(\) && !isSpeculative\(event\.request\.getRequestHeader\(\)\)\) \{\s*this\.extensions\?\.abandoned\(event\.request\.getRequestUrl\(\)\)/)
  // 停止之后马上打开别的网页：先了结停止的，标记不能留到新的跳转
  assert.match(pane, /if \(this\.tab\.loadStopped\) \{\s*this\.tab\.loadStopped = false;\s*this\.extensions\?\.abandoned\(''\);\s*\}\s*this\.extensions\?\.starting\(/)
  assert.match(pane, /if \(this\.tab\.loadStopped\) \{\s*(\/\/[^\n]*\s*)*this\.extensions\?\.abandoned\(''\)/)
  assert.equal(pane.match(/extensions\?\.abandoned\(/g).length, 4)
})

test('every script of an extension keeps its address on web pages, and imported modules count themselves', async () => {
  const { state, first, second, opened } = await serving(undefined)
  state.manifest = JSON.stringify({ ...PAGE_MANIFEST, web_accessible_resources: [{ resources: ['*.js', '*.png'], matches: ['<all_urls>'] }] })
  const address = async (path, how) => (await first(at(path), { frame: PAGE, ...how })).headers.location
  for (const path of ['chunk-a.js', 'plain.js']) {
    const one = await address(path), two = await address(path)
    assert.equal(one, at(path + '?starreach-file=sharedmodulebody'))
    assert.equal(two, one)
    const text = second(one).text, own = `FILE /f/extensions/${A}/${path}`
    assert.equal(text, path === 'plain.js' ? own :
      `${own}\n;typeof starreach_${A}==='function'&&starreach_${A}('count',${own.length});`)
    assert.equal(second(two).text, text)
    assert.equal(second(two).status, 403)
  }
  // 不是脚本的仍是一次性地址，直接交出文件
  const image = await address('a.png', { type: 4 })
  assert.doesNotMatch(image, /sharedmodulebody/)
  assert.equal(second(image, { headers: { 'Sec-Fetch-Dest': 'image' } }).isFile, true)
  // 扩展自己的页面里，脚本不改
  const own = await serving(A)
  assert.equal(await own.open(), 200)
  own.opened.clear()
  assert.equal((await own.ask(at('chunk-a.js'), { frame: at('off.html') })).text, `FILE /f/extensions/${A}/chunk-a.js`)
  assert.equal(opened.size, 1)
})

test('a file is closed when the answer cannot be made', async () => {
  const { state, first, second, opened } = await serving(undefined)
  state.manifest = JSON.stringify({ ...PAGE_MANIFEST, web_accessible_resources: [{ resources: ['*.png'], matches: ['<all_urls>'] }] })
  const url = (await first(at('a.png'), { type: 4, frame: PAGE })).headers.location
  const real = FakeResponse.prototype.setResponseData
  FakeResponse.prototype.setResponseData = data => { if (typeof data === 'number') throw new Error('bad') }
  try { assert.equal(second(url, { headers: { 'Sec-Fetch-Dest': 'image' } }).status, 404) } finally { FakeResponse.prototype.setResponseData = real }
  assert.equal(opened.size, 0)
})

test('a tab without extensions lets every request pass without looking at it', async () => {
  const { tab } = await browsing([], {}, [])
  const pane = tab()
  pane.view.attached(pane.controller)
  assert.equal(pane.view.intercept(new Proxy({}, { get() { throw new Error('looked at') } })), null)
})

test('a discarded tab frees everything it held, stays in the list with its id and is not reported as removed', async () => {
  const { runtime, tab, view } = await browsing([risky()], packaged())
  const states = [{ id: 7, active: false, incognito: false, loading: false, url: PAGE, title: 'P' }, { id: 8, active: true, incognito: false, loading: false, url: '', title: 'N' }]
  runtime.tabs.use({ states: () => states.map(state => ({ ...state })), open: () => 9 })
  const events = []
  runtime.router.isHeard = () => true
  runtime.router.emit = (...given) => { events.push(given[1]) }
  runtime.tabs.tabsChanged()
  const pane = tab()
  pane.view.attached(pane.controller)
  pane.view.navigated(PAGE)
  const { token } = pane.open()
  const session = runtime.sessions.sessions.find(one => one.token === token)
  runtime.router.listen(session, 'runtime.onMessage', true)
  assert.equal(runtime.bridge.mailboxes.size, 1)
  assert.equal(runtime.router.endpoints.size, 1)
  // 后台连着它，还有一条它没有取走的大消息
  const shown = view()
  await runtime.begin(shown.show)
  await calm()
  const [page] = shown.pages
  const [, key] = page.files.get('_starreach/shim.js').match(/\("(\w+)","background"\)/)
  const background = runtime.sessions.open(key, page.webId, page.address)
  const heard = []
  runtime.router.join(background, (...given) => { heard.push(JSON.stringify(given)); return true })
  runtime.router.listen(session, 'runtime.onConnect', true)
  const { quota } = runtime.bridge.work
  const port = Number((await runtime.router.connect(background, '', 1, { tabId: 7 })).data)
  runtime.router.post(background, port, 'x'.repeat(1024 * 1024))
  assert.equal(runtime.router.ports.size, 1)
  assert.ok(quota.used > 1024 * 1024)
  // 界面只去掉了网页组件，标签页还在
  pane.view.closed()
  runtime.tabs.tabsChanged()
  assert.equal(runtime.sessions.sessions.some(one => one.token === token), false)
  assert.equal(runtime.router.endpoints.has(token), false)
  assert.deepEqual([runtime.bridge.mailboxes.size, runtime.router.ports.size, quota.used, runtime.tabs.views.length], [0, 0, 0, 0])
  assert.match(heard.at(-1), /disconnect/)
  assert.deepEqual(events, [])
  assert.deepEqual(runtime.tabs.list(A).map(one => [one.id, one.url, one.status]), [[7, PAGE, 'complete'], [8, 'about:blank', 'complete']])
  assert.equal(runtime.tabs.tab(A, 7).id, 7)
  // 切回去时同一个编号，新的密钥
  const again = tab(7)
  again.view.attached(again.controller)
  assert.notEqual(again.key(), pane.key())
  assert.notEqual(again.open(), undefined)
  runtime.end(shown.show)
})

test('the scrollbar does not lie over the button of an extension, and stays on pages without one', () => {
  const pane = readFileSync(new URL('../entry/src/main/ets/components/WebPane.ets', import.meta.url), 'utf8')
  assert.match(pane, /\.verticalScrollBarAccess\(!this\.hasExtensionScripts\)/)
})

test('input in pages is watched exactly while an extension is enabled, also in tabs where it does not run', async () => {
  const none = (await browsing([], {}, [])).tab()
  assert.deepEqual([none.isWatched, none.shown], [false, 0])
  const { queue, state, tab } = await browsing([risky()], packaged())
  const plain = tab(7), incognito = tab(8, true)
  assert.deepEqual([plain.isWatched, plain.scripts.length, incognito.isWatched, incognito.scripts.length], [true, 1, true, 0])
  // 更新期间扩展停下，但仍是启用的：监听断开过的网页不能丢弃，不能每次更新都这样
  let finish
  state.step = () => new Promise(resolve => { finish = resolve })
  const updating = queue.start(A)
  await calm()
  assert.deepEqual([plain.isWatched, plain.scripts.length], [true, 0])
  finish(false)
  await updating
  await calm()
  assert.deepEqual([plain.isWatched, plain.scripts.length], [true, 1])
  queue.setSwitch(A, 'enabled', false)
  await calm()
  assert.deepEqual([plain.isWatched, plain.scripts.length, incognito.isWatched], [false, 0, false])
  queue.setSwitch(A, 'enabled', true)
  await calm()
  assert.deepEqual([plain.isWatched, incognito.isWatched], [true, true])
})

test('input is watched before the scripts of the extension are ready', async () => {
  const { tab } = await browsing([risky()], packaged(), [])
  const pane = tab()
  assert.deepEqual([pane.isWatched, pane.scripts.length], [true, 0])
  await calm()
  assert.equal(pane.scripts.length, 1)
})

test('the browser is told when the extensions that may run change', async () => {
  const { runtime } = await app([risky()], packaged())
  let told = 0
  runtime.onRunnable = () => { told++ }
  runtime.changed()
  assert.equal(told, 1)
  assert.equal(runtime.isOn(), true)
})

test('the settings page of an extension gets an extension session and ends when the extension is switched off', async () => {
  const manifest = { ...PAGE_MANIFEST, options_ui: { page: 'options.html' } }
  for (const act of [queue => queue.setSwitch(A, 'enabled', false), (queue, runtime, view) => runtime.end(view.show),
    queue => queue.remove(A)]) {
    const { runtime, queue, view } = await app([item()], packaged(A, manifest))
    const window = view()
    await runtime.begin(window.show)
    await calm()
    assert.equal(runtime.settingsAddress(A), at('options.html'))
    let ended = 0
    const page = await runtime.openSettings(at('options.html'), () => ended++)
    assert.equal(page.kind, 'options')
    const calls = []
    let frame = page.address
    const controller = { registerJavaScriptProxy: proxy => calls.push(['register', proxy]), loadUrl: url => calls.push(['load', url]),
      deleteJavaScriptRegister: () => calls.push(['delete']), getLastJavascriptProxyCallingFrameUrl: () => frame }
    runtime.attach(page, controller)
    assert.deepEqual(calls.map(call => call[0]), ['register', 'load'])
    const shim = page.files.get('_starreach/shim.js')
    const key = /\("([^"]+)",""\)/.exec(shim)[1]
    const session = runtime.sessions.open(key, page.webId, page.address)
    assert.equal(session.caller, 'extension')
    // 网页拿到密钥也得不到扩展身份
    assert.equal(runtime.sessions.open(key, page.webId, 'https://example.com/'), undefined)
    await act(queue, runtime, window)
    await calm()
    assert.equal(ended, 1)
    assert.equal(calls.at(-1)[0], 'delete')
    assert.equal(runtime.sessions.check(session.token, page.webId, page.address), undefined)
    // 已经关闭的页面，迟到的组件什么也装不上
    const before = calls.length
    runtime.attach(page, controller)
    assert.equal(calls.length, before)
  }
})

test('the menu reaches the bundled translator only while it is on, and only it can report a state', async () => {
  const ID = 'bingbingbingbingbingbingbingbing'
  const off = await app([item(ID, '1.0', false)])
  assert.equal(off.runtime.translates(false), false)
  assert.equal(await off.runtime.clickTranslator(7, false), false)

  const made = await app([{ ...item(ID), riskAccepted: true }, item()], { ...packaged(ID), ...packaged() })
  const { runtime, view } = made
  const shown = view()
  const reports = []
  runtime.onTranslation = (tabId, state) => reports.push([tabId, state])
  await runtime.begin(shown.show)
  await calm()
  assert.deepEqual([runtime.translates(false), runtime.translates(true)], [true, false])
  assert.equal(await runtime.clickTranslator(7, true), false)

  for (const page of shown.pages) {
    const [, key] = page.files.get('_starreach/shim.js').match(/\("(\w+)","background"\)/)
    const session = runtime.sessions.open(key, page.webId, page.address)
    runtime.bridge.call(page.webId, page.address, session.token, 'action.setTitle', '{}',
      JSON.stringify({ tabId: session.extensionId === ID ? 7 : 8, title: 'done' }))
  }
  await calm()
  assert.equal(shown.pages.length, 2)
  assert.deepEqual(reports, [[7, 'done']])
  runtime.end(shown.show)
})

test('a click stays with the page it was made on while the translator starts', async () => {
  const ID = 'bingbingbingbingbingbingbingbing'
  const made = await app([{ ...item(ID), riskAccepted: true }], packaged(ID))
  const { runtime, view } = made
  await runtime.begin(view().show)
  await calm()
  let ready = () => {}
  runtime.host.wake = async () => {}
  runtime.router.isHeard = () => true
  const emitted = [], reports = []
  runtime.router.emit = (id, event, data) => emitted.push(JSON.parse(data).map(tab => [tab.id, tab.documentId]))
  runtime.onTranslation = (tabId, state) => reports.push([tabId, state])
  const open = documentId => runtime.router.join({ token: documentId, extensionId: ID, caller: 'page', tabId: 7,
    frameId: 0, documentId, webId: 'w' }, () => true)
  open('d1')

  assert.equal(await runtime.clickTranslator(7, false, () => true), true)
  assert.deepEqual(emitted, [[[7, 'd1']]])

  // 后台还在启动时换了页：什么也不交给扩展
  runtime.host.wake = () => new Promise(resolve => { ready = resolve })
  let current = true
  const waiting = runtime.clickTranslator(7, false, () => current)
  current = false
  await calm()
  ready()
  assert.equal(await waiting, true)
  assert.equal(emitted.length, 1)

  // 点击时网页里还没有内容脚本
  runtime.host.wake = async () => {}
  assert.equal(await runtime.clickTranslator(8, false, () => true), true)
  assert.deepEqual(reports, [[8, 'unready']])
  assert.equal(emitted.length, 1)

  // 下一页的内容脚本已经接入，导航版本还没有变：分不清点的是哪个网页，什么也不发
  open('d2')
  assert.equal(await runtime.clickTranslator(7, false, () => true), true)
  assert.deepEqual(reports.at(-1), [7, 'loading'])
  assert.equal(emitted.length, 1)
})
