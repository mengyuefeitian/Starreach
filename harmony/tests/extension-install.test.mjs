import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const folder = new URL('../entry/src/main/ets/model/extensions/', import.meta.url)
const text = name => readFileSync(new URL(name, folder), 'utf8')
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(text('InstallFlow.ets'))))

const ID = 'amkbmndfnliijdhojkpoglbnaaahippg'
const OTHER = 'b'.repeat(32)
const INFO = {
  name: 'x', description: '', version: '2.0', icon: '', permissions: [], hosts: [], minimumChrome: 0
}
const BAD_IDS = ['', 'a'.repeat(31), 'a'.repeat(33), 'q'.repeat(32), 'A'.repeat(32), '../' + 'a'.repeat(29), ID + '\n']

// 记录调用的假步骤；overrides 里的函数替换对应步骤
const fakeSteps = (overrides = {}) => {
  const calls = []
  const defaults = {
    download: async () => '/s/1.crx',
    verify: async () => '',
    unpack: async () => '/s/1',
    inspect: async () => ({ info: INFO, problem: '' }),
    commit: async () => true,
    discard: async () => {},
  }
  const steps = { calls }
  for (const name of Object.keys(defaults)) {
    steps[name] = async (...args) => {
      calls.push([name, ...args])
      return (overrides[name] ?? defaults[name])(...args)
    }
  }
  return steps
}
const named = (steps, name) => steps.calls.filter(call => call[0] === name)
const fails = message => async () => { throw new Error(message) }

test('a good package is prepared without touching the installed one', async () => {
  const { prepareInstall } = await load()
  const steps = fakeSteps()
  assert.deepEqual(await prepareInstall(ID, steps),
    { id: ID, stage: 'ready', folder: '/s/1', info: INFO, problem: '' })
  assert.deepEqual(steps.calls, [
    ['download', ID], ['verify', '/s/1.crx', ID], ['unpack', '/s/1.crx', ID], ['inspect', '/s/1'],
    ['discard', ['/s/1.crx']]
  ])
})

test('each failing step reports its stage and removes temporary files', async () => {
  const { prepareInstall } = await load()
  const crx = ['/s/1.crx']
  const both = ['/s/1.crx', '/s/1']
  const cases = [
    [{ download: fails('404') }, 'download', 'error', undefined],
    [{ verify: fails('io') }, 'verify', 'error', crx],
    [{ verify: async () => 'signature' }, 'verify', 'signature', crx],
    [{ unpack: fails('zip') }, 'unpack', 'error', crx],
    [{ inspect: fails('io') }, 'manifest', 'error', both],
    [{ inspect: async () => ({ problem: 'mv2' }) }, 'manifest', 'mv2', both],
    [{ inspect: async () => ({ problem: '' }) }, 'manifest', 'format', both],
  ]
  for (const [overrides, stage, problem, discarded] of cases) {
    const steps = fakeSteps(overrides)
    assert.deepEqual(await prepareInstall(ID, steps), { id: ID, stage, folder: '', problem })
    assert.deepEqual(named(steps, 'discard'), discarded === undefined ? [] : [['discard', discarded]])
    assert.deepEqual(named(steps, 'commit'), [])
  }
})

test('running out of space while unpacking cleans up', async () => {
  const { prepareInstall } = await load()
  const steps = fakeSteps({
    unpack: async () => { throw Object.assign(new Error('No space left on device'), { code: 'ENOSPC' }) }
  })
  assert.equal((await prepareInstall(ID, steps)).stage, 'unpack')
  assert.deepEqual(steps.calls.at(-1), ['discard', ['/s/1.crx']])
})

test('a full disk is told apart from a failed download', async () => {
  const { prepareInstall, NO_SPACE } = await load()
  const full = await prepareInstall(ID, fakeSteps({ download: fails(NO_SPACE) }))
  assert.deepEqual([full.stage, full.problem], ['download', 'space'])
  const steps = fakeSteps({ verify: async () => NO_SPACE })
  assert.equal((await prepareInstall(ID, steps)).problem, 'space')
  assert.deepEqual(named(steps, 'unpack'), [])
  assert.deepEqual(named(steps, 'discard'), [['discard', ['/s/1.crx']]])
})

test('a failed clean-up does not change the result', async () => {
  const { prepareInstall, finishInstall } = await load()
  const discard = fails('busy')
  assert.equal((await prepareInstall(ID, fakeSteps({ discard }))).stage, 'ready')
  assert.equal((await prepareInstall(ID, fakeSteps({ discard, verify: async () => 'id' }))).problem, 'id')
  const ready = await prepareInstall(ID, fakeSteps())
  assert.equal(await finishInstall(ID, ready, fakeSteps({ discard, commit: async () => false })), false)
})

test('only extension ids start an install', async () => {
  const { prepareInstall } = await load()
  for (const id of BAD_IDS) {
    const steps = fakeSteps()
    const result = await prepareInstall(id, steps)
    assert.equal(result.stage, 'download')
    assert.equal(result.problem, 'id')
    assert.deepEqual(steps.calls, [])
  }
})

test('finishing commits the prepared package once', async () => {
  const { prepareInstall, finishInstall } = await load()
  const ready = await prepareInstall(ID, fakeSteps())
  const steps = fakeSteps()
  assert.equal(await finishInstall(ID, ready, steps), true)
  assert.deepEqual(steps.calls, [['commit', '/s/1', ID, INFO]])
})

test('a failed commit is reported and only the temporary folder is discarded', async () => {
  const { prepareInstall, finishInstall } = await load()
  const ready = await prepareInstall(ID, fakeSteps())
  for (const commit of [async () => false, fails('io')]) {
    const steps = fakeSteps({ commit })
    assert.equal(await finishInstall(ID, ready, steps), false)
    assert.deepEqual(named(steps, 'discard'), [['discard', ['/s/1']]])
  }
})

test('only a ready package for the same extension can be finished', async () => {
  const { prepareInstall, finishInstall } = await load()
  const ready = await prepareInstall(ID, fakeSteps())
  const refused = [
    [OTHER, ready],
    [ID, { ...ready, stage: 'manifest' }],
    [ID, { ...ready, info: undefined }],
    [ID, { ...ready, folder: '' }],
    ...BAD_IDS.map(id => [id, { ...ready, id }]),
  ]
  for (const [id, prepared] of refused) {
    const steps = fakeSteps()
    assert.equal(await finishInstall(id, prepared, steps), false)
    assert.deepEqual(named(steps, 'commit'), [])
  }
})

test('after a kill, staging is removed and a lone backup is restored', async () => {
  const { planRecovery } = await load()
  assert.deepEqual(planRecovery(['.staging', 'a.old']), { remove: ['.staging'], restore: ['a.old'] })
  assert.deepEqual(planRecovery(['a', 'a.old']), { remove: ['a.old'], restore: [] })
  assert.deepEqual(planRecovery(['a', 'b']), { remove: [], restore: [] })
  assert.deepEqual(planRecovery([]), { remove: [], restore: [] })
})

// 假磁盘：目录名 -> 版本，list 是登记表里的版本。第 failAt 次操作抛错；dead 时从那次起全部抛错（模拟被杀）。
const TARGET = '/e/' + ID
const BACKUP = TARGET + '.old'
const disk = (dirs, list, failAt = -1, dead = false) => {
  const state = { dirs: { ...dirs }, list, trashed: [], count: 0 }
  const step = () => {
    const at = state.count++
    if (at === failAt || (dead && failAt >= 0 && at > failAt)) throw new Error('io')
  }
  const files = {
    exists: path => { step(); return path in state.dirs },
    move: (from, to) => {
      step()
      if (!(from in state.dirs) || to in state.dirs) throw new Error('move ' + from)
      state.dirs[to] = state.dirs[from]
      delete state.dirs[from]
    },
    trash: path => {
      step()
      if (!(path in state.dirs)) throw new Error('trash ' + path)
      state.trashed.push(state.dirs[path])
      delete state.dirs[path]
    },
    save: () => { step(); state.list = state.dirs[TARGET]; return true },
  }
  return { state, files }
}
// 下次启动时的处理，与 ExtensionInstaller.cleanUp 相同
const recover = ({ planRecovery, settleUpdate }, state, broken = []) => {
  const { files, state: next } = disk(state.dirs, state.list)
  const plan = planRecovery(Object.keys(state.dirs).map(path => path.slice(3)))
  for (const name of plan.restore.concat(plan.remove)) {
    assert.equal(name, ID + '.old')
    settleUpdate(TARGET, next.list !== undefined, TARGET in next.dirs && !broken.includes(next.dirs[TARGET]), files)
  }
  return next
}

test('an update replaces the directory, the list, then drops the backup', async () => {
  const { replaceInstalled } = await load()
  const { state, files } = disk({ [TARGET]: 'v1', '/s/1': 'v2' }, 'v1')
  assert.equal(replaceInstalled('/s/1', TARGET, files), true)
  assert.deepEqual([state.dirs, state.list, state.trashed], [{ [TARGET]: 'v2' }, 'v2', ['v1']])
})

test('a fresh install needs no backup', async () => {
  const { replaceInstalled } = await load()
  const { state, files } = disk({ '/s/1': 'v2' }, undefined)
  assert.equal(replaceInstalled('/s/1', TARGET, files), true)
  assert.deepEqual([state.dirs, state.list, state.trashed], [{ [TARGET]: 'v2' }, 'v2', []])
})

test('a list that cannot be saved puts the previous version back', async () => {
  const { replaceInstalled } = await load()
  for (const save of [() => false, () => { throw new Error('io') }]) {
    const update = disk({ [TARGET]: 'v1', '/s/1': 'v2' }, 'v1')
    assert.equal(replaceInstalled('/s/1', TARGET, { ...update.files, save }), false)
    assert.deepEqual([update.state.dirs, update.state.list], [{ [TARGET]: 'v1' }, 'v1'])
    const fresh = disk({ '/s/1': 'v2' }, undefined)
    assert.equal(replaceInstalled('/s/1', TARGET, { ...fresh.files, save }), false)
    assert.deepEqual([fresh.state.dirs, fresh.state.list], [{}, undefined])
  }
})

test('any single failing operation leaves a complete version that matches the result', async () => {
  const flow = await load()
  const total = disk({ [TARGET]: 'v1', '/s/1': 'v2' }, 'v1')
  flow.replaceInstalled('/s/1', TARGET, total.files)
  assert.ok(total.state.count >= 5)
  for (let failAt = 0; failAt < total.state.count; failAt++) {
    const { state, files } = disk({ [TARGET]: 'v1', '/s/1': 'v2' }, 'v1', failAt)
    const done = flow.replaceInstalled('/s/1', TARGET, files)
    assert.equal(state.dirs[TARGET], done ? 'v2' : 'v1', 'step ' + failAt)
    assert.equal(state.list, done ? 'v2' : 'v1', 'step ' + failAt)
  }
})

test('a kill at any point of an update leaves a working version that matches the list', async () => {
  const flow = await load()
  for (let killAt = 0; killAt < 12; killAt++) {
    const { state, files } = disk({ [TARGET]: 'v1', '/s/1': 'v2' }, 'v1', killAt, true)
    flow.replaceInstalled('/s/1', TARGET, files)
    const next = recover(flow, state)
    assert.match(next.dirs[TARGET], /^v[12]$/, 'step ' + killAt)
    assert.equal(next.list, next.dirs[TARGET], 'step ' + killAt)
    assert.equal(BACKUP in next.dirs, false, 'step ' + killAt)
  }
})

test('a leftover backup never blocks an install or loses the only copy', async () => {
  const { replaceInstalled } = await load()
  const stale = disk({ [TARGET]: 'v1', [BACKUP]: 'v0', '/s/1': 'v2' }, 'v1')
  assert.equal(replaceInstalled('/s/1', TARGET, stale.files), true)
  assert.deepEqual(stale.state.dirs, { [TARGET]: 'v2' })
  const lone = disk({ [BACKUP]: 'v1', '/s/1': 'v2' }, 'v1')
  assert.equal(replaceInstalled('/s/1', TARGET, { ...lone.files, save: () => false }), false)
  assert.deepEqual(lone.state.dirs, { [TARGET]: 'v1' })
})

test('a missing temporary folder changes nothing', async () => {
  const { replaceInstalled } = await load()
  const { state, files } = disk({ [TARGET]: 'v1' }, 'v1')
  assert.equal(replaceInstalled('/s/1', TARGET, files), false)
  assert.deepEqual([state.dirs, state.trashed], [{ [TARGET]: 'v1' }, []])
})

test('recovery goes back to the backup when the new version is unreadable', async () => {
  const flow = await load()
  const next = recover(flow, { dirs: { [TARGET]: 'v2', [BACKUP]: 'v1' }, list: 'v2' }, ['v2'])
  assert.deepEqual([next.dirs, next.list], [{ [TARGET]: 'v1' }, 'v1'])
})

test('recovery keeps the backup until the list is saved and never lists a removed extension', async () => {
  const { settleUpdate } = await load()
  const both = { [TARGET]: 'v2', [BACKUP]: 'v1' }
  const unsaved = disk(both, 'v1')
  settleUpdate(TARGET, true, true, { ...unsaved.files, save: () => false })
  assert.deepEqual(unsaved.state.dirs, both)
  const unlisted = disk(both, undefined)
  settleUpdate(TARGET, false, true, unlisted.files)
  assert.deepEqual([unlisted.state.dirs, unlisted.state.list], [{ [TARGET]: 'v2' }, undefined])
})

test('icon paths cannot leave the extension folder', async () => {
  const { isPackagePath } = await load()
  for (const path of ['icon.png', 'i/a b/128.png', '图标.png', 'a..b.png']) {
    assert.equal(isPackagePath(path), true, path)
  }
  for (const path of ['', '/a.png', '../a.png', 'a/../b.png', 'a/..', './a.png', 'a//b.png', 'a/', 'a\\..\\b.png',
    '%2e%2e/a.png', 'a.png?x', 'a.png#x', 'a\x00.png']) {
    assert.equal(isPackagePath(path), false, path)
  }
})

test('the kernel version comes from the user agent', async () => {
  const { kernelVersion } = await load()
  assert.equal(kernelVersion('Mozilla/5.0 (Phone) AppleWebKit/537.36 Chrome/140.0.0.0 Safari/537.36 ArkWeb/6'), 140)
  for (const agent of ['', 'Mozilla/5.0', 'Chrome/x']) {
    assert.equal(kernelVersion(agent), 132)
  }
})

test('the flow has no runtime imports', () => {
  assert.doesNotMatch(text('InstallFlow.ets'), /^import (?!type )/m)
})

// 平台文件只能编译检查，这里钉住几条不能丢的规则
test('the platform side keeps its safety rules', () => {
  const platform = text('PackagePlatform.ets')
  assert.match(platform, /verifyCrx\([\s\S]*bytes\.subarray\(crx\.zipOffset\)[\s\S]*listEntries\(payload[\s\S]*entriesProblem\([\s\S]*writeBytes\([^)]*payload/)
  assert.equal(platform.match(/readBytes\(path/g).length, 1)
  // 写不下时不能当作通过
  assert.match(platform, /writeBytes\(archive, payload\);\s*\} catch \(error\) \{[\s\S]*?return NO_SPACE;/)
  const installer = text('ExtensionInstaller.ets')
  assert.match(installer, /throw new Error\(NO_SPACE\)/)
  assert.match(installer, /responseCode !== 200/)
  assert.match(installer, /maxLimit: MAX_PACKAGE_BYTES/)
  const remove = installer.slice(installer.indexOf('async remove('))
  assert.ok(remove.indexOf('store.write(') > 0 && remove.indexOf('store.write(') < remove.indexOf('this.trash('))
  // 提交和删除必须在同一次执行里做完，中间不能让出线程
  const commit = installer.slice(installer.indexOf('async commit('), installer.indexOf('async discard('))
  assert.doesNotMatch(commit, /await/)
  assert.doesNotMatch(remove.slice(0, remove.indexOf('\n  }')), /await/)
})
