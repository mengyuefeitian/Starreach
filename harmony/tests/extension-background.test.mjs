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
function platform(name, deps) {
  const code = stripTypeScriptTypes(source('model/extensions/' + name))
    .replace(/^import \{([^}]*)\} from '([^']+)';?$/gm, (all, names, from) => `const {${names}} = deps[${JSON.stringify(from)}];`)
  const names = [...code.matchAll(/^export (?:async )?(?:class|function|const) (\w+)/gm)].map(found => found[1])
  return new Function('deps', 'setTimeout', code.replace(/^export /gm, '') + `\nreturn { ${names.join(', ')} }`)(deps, (run, ms) => setTimeout(run, ms).unref())
}

async function app(list = [item()]) {
  const pure = {}
  for (const name of ['Alarms', 'BackgroundPage', 'Bridge', 'Injection', 'Lifecycle', 'Manifest', 'Messaging', 'NativeHandlers', 'Resources',
    'Registry', 'ShimData', 'InstallQueue']) pure['./' + name] = await (cache[name] ??= loadFile(name))
  const state = { list, saved: new Map(), step: undefined, ended: [], closed: [], forgotten: [] }
  const shared = platform('SharedQueuePlatform', {
    ...pure, '@kit.AbilityKit': {},
    './ExtensionInstaller': { ExtensionInstaller: class { cleanUp = async () => {}; remove = () => state.step() } },
    './ExtensionStore': { ExtensionStore: class {
      readable = () => state.list; read = () => state.list; has = id => state.list.some(one => one.id === id)
      write = next => { state.list = next; return true }
    } },
    './InstallFlow': { finishInstall: () => state.step(), prepareInstall: async id => ({ id, stage: 'ready', folder: 'f', info: info('2.0'), problem: '' }) }
  })
  const kept = { getSync: (key, none) => state.saved.get(key) ?? none, putSync: (key, value) => state.saved.set(key, value),
    deleteSync: key => state.saved.delete(key), flush: async () => {} }
  let count = 0
  const manifest = JSON.stringify({ manifest_version: 3, name: 'x', version: '1.0', background: { service_worker: 'bg.js' } })
  const { ExtensionRuntime } = platform('ExtensionRuntimePlatform', {
    ...pure, './SharedQueuePlatform': shared, '@kit.AbilityKit': {},
    '@kit.ArkTS': { util: { generateRandomUUID: () => String(++count).padStart(32, '0'), TextDecoder: { create: () => ({ decodeToString: () => 'x' }) } } },
    '@kit.ArkWeb': {}, '@kit.ArkData': { preferences: { getPreferencesSync: () => kept } },
    '@kit.LocalizationKit': { i18n: { System: { getPreferredLanguageList: () => ['zh-Hans-CN'] } } },
    './ExtensionStoragePlatform': { connectStorageEvents: () => {}, extensionStorage: () => ({ endSession: id => state.ended.push(id), handle: async () => {} }) },
    './PackagePlatform': { logFailure: () => {} },
    './FetchPlatform': { ExtensionNetwork: class { proxy = { closed: token => state.closed.push(token) }; forget = id => state.forgotten.push(id) } },
    './SchemePlatform': { createModuleUrls: () => ({}), serveExtension: (controller, given) => served.push(given), readManifestText: async () => manifest, readPackaged: async () => '' }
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
  let started
  const scheme = platform('SchemePlatform', {
    './Resources': pure, '@kit.AbilityKit': {}, '@kit.BasicServicesKit': {}, './PackagePlatform': { CHUNK_BYTES: 1024, logFailure: (what, error) => { throw error } },
    './SharedQueuePlatform': { sharedExtensions: () => ({ recovered: async () => {}, store: { read: () => [item(A), item(B)] } }) },
    '@kit.ArkTS': { util: { TextDecoder: { create: () => ({ decodeToString: () => '{}' }) },
      TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text) } } } },
    '@kit.ArkWeb': { WebNetErrorList: {}, webview: {
      WebSchemeHandler: class { onRequestStart(run) { started = run } },
      WebSchemeHandlerResponse: class {
        setNetErrorCode() {} setStatus(status) { this.status = status } setStatusText() {} setMimeType() {} setEncoding() {} setHeaderByName() {}
      }
    } },
    '@kit.CoreFileKit': { fileIo: { OpenMode: {}, lstat: async path => ({ isDirectory: () => !/\.\w+$/.test(path), isFile: () => /\.\w+$/.test(path) }),
      open: async () => ({ fd: 1 }), stat: async () => ({ size: 2 }), read: async (fd, bytes) => bytes.byteLength === 2 ? 2 : 0, close: async () => {} } }
  })
  const pages = new pure.ExpectedPage()
  scheme.serveExtension({ isIncognitoMode: () => false, setWebSchemeHandler() {} }, {
    context: { filesDir: '/f' }, pages, modules: {}, id, files: id === undefined ? undefined : new Map([['_starreach/shim.js', 'KEY']])
  })
  const ask = (url, { type = 3, frame = '', site = 'same-origin' } = {}) => new Promise((resolve, reject) => {
    const got = { status: 0, text: '' }
    started({
      getRequestUrl: () => url, getRequestResourceType: () => type, getRequestMethod: () => 'GET', getFrameUrl: () => frame,
      getHeader: () => [{ headerKey: 'Accept', headerValue: '*/*' }].concat([site].flat().map(value => ({ headerKey: 'Sec-Fetch-Site', headerValue: value })))
    }, {
      didReceiveResponse: response => { got.status = response.status }, didReceiveResponseBody: body => { got.text += new TextDecoder().decode(body) },
      didFinish: () => resolve(got), didFail: () => reject(new Error('failed'))
    })
  })
  return { pages, ask, open: async () => { pages.expect(at('off.html')); return (await ask(at('off.html'), { type: 0, site: 'none' })).status } }
}

test('a page gets its shim although its first requests arrive before the browser knows its address', async () => {
  const { pages, ask, open } = await serving(A)
  const shim = at('_starreach/shim.js')
  assert.equal((await ask(shim)).status, 403)
  assert.equal(await open(), 200)
  // 判断时用请求到达那一刻的状态，读文件期间页面可能已经显示
  const early = ask(shim)
  pages.committed()
  assert.deepEqual(await early, { status: 200, text: 'KEY' })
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
  const url = id => ({ id, path: '_starreach/shim.js', token: '' })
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
  assert.match(browser, /if \(BuildProfile\.DEBUG\) \{\s*(\/\/[^\n]*\s*)*ExtensionBackground\(\)/)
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
