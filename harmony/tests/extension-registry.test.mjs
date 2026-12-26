import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = new URL('../entry/src/main/ets/model/extensions/Registry.ets', import.meta.url)
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(source, 'utf8'))))

const A = 'a'.repeat(32)
const B = 'bp'.repeat(16)
const info = extra => ({
  name: 'x', description: '', version: '1.0', icon: 'i/128.png',
  permissions: ['tabs'], hosts: ['https://a.com/*'], minimumChrome: 0, hasPageScripts: true, ...extra
})
const entry = extra => ({ id: A, info: info(), enabled: true, incognito: false, riskAccepted: false, ...extra })
const freeze = value => {
  if (typeof value === 'object' && value !== null) {
    Object.values(value).forEach(freeze)
    Object.freeze(value)
  }
  return value
}

test('a new extension starts enabled and off in incognito', async () => {
  const { upsert } = await load()
  assert.deepEqual(upsert(freeze([]), A, info()), [entry()])
  assert.deepEqual(upsert(freeze([entry()]), B, info()), [entry(), entry({ id: B })])
})

test('reinstalling keeps the switches and replaces the info', async () => {
  const { upsert } = await load()
  const list = freeze([entry({ enabled: false, incognito: true }), entry({ id: B })])
  assert.deepEqual(upsert(list, A, info({ version: '2.0' })), [
    entry({ info: info({ version: '2.0' }), enabled: false, incognito: true }), entry({ id: B })
  ])
})

test('switching and removing never change the original list', async () => {
  const { withSwitch, without } = await load()
  const list = freeze([entry(), entry({ id: B })])
  assert.deepEqual(withSwitch(list, A, 'enabled', false), [entry({ enabled: false }), entry({ id: B })])
  assert.deepEqual(withSwitch(list, B, 'incognito', true), [entry(), entry({ id: B, incognito: true })])
  assert.deepEqual(without(list, A), [entry({ id: B })])
  const unknown = 'c'.repeat(32)
  for (const result of [withSwitch(list, unknown, 'enabled', false), without(list, unknown)]) {
    assert.deepEqual(result, list)
    assert.notEqual(result, list)
  }
})

test('a saved registry reads back unchanged', async () => {
  const { parseRegistry } = await load()
  const list = [entry({ enabled: false, incognito: true }), entry({ id: B })]
  assert.deepEqual(parseRegistry(JSON.stringify(list)), list)
})

test('a list that was never saved is empty, a damaged one is unreadable', async () => {
  const { parseRegistry } = await load()
  for (const raw of ['', '[]', '[null,1,"a",[],{}]']) {
    assert.deepEqual(parseRegistry(raw), [], raw)
  }
  for (const raw of ['x', ' ', 'null', '{}', '5', '"[]"', JSON.stringify([entry()]).slice(0, -1)]) {
    assert.equal(parseRegistry(raw), undefined, raw)
  }
})

// 手机上已经存着这种格式。以后加字段时不要改这段文字：旧条目缺的新字段要取默认值，不能被丢掉
test('a list in the format of 1.11.17 still loads', async () => {
  const { parseRegistry } = await load()
  const stored = '[{"id":"amkbmndfnliijdhojkpoglbnaaahippg","info":{"name":"沉浸式翻译","description":"双语",' +
    '"version":"1.36.5","icon":"icons/128.png","permissions":["storage"],"hosts":["<all_urls>"],' +
    '"minimumChrome":88},"enabled":true,"incognito":false}]'
  const list = parseRegistry(stored)
  assert.equal(list.length, 1)
  assert.equal(list[0].id, 'amkbmndfnliijdhojkpoglbnaaahippg')
  assert.equal(list[0].info.name, '沉浸式翻译')
  assert.deepEqual(list[0].info.hosts, ['<all_urls>'])
  assert.equal(list[0].enabled, true)
  assert.equal(list[0].incognito, false)
  // 没看过风险说明，不能当作已经同意
  assert.equal(list[0].riskAccepted, false)
  const { canRun, needsConsent } = await load()
  assert.deepEqual([needsConsent(list[0]), canRun(list[0])], [true, false])
})

test('missing switches read as off', async () => {
  const { parseRegistry } = await load()
  assert.deepEqual(parseRegistry(JSON.stringify([{ id: A, info: info() }])), [entry({ enabled: false })])
})

test('saving keeps the entries that could not be read', async () => {
  const { parseRegistry, serializeRegistry, withSwitch } = await load()
  const broken = [{ id: B, info: { name: 'later format' }, enabled: true }, null, 7, { id: 'odd' }]
  const raw = JSON.stringify([broken[0], entry(), ...broken.slice(1)])
  const next = withSwitch(parseRegistry(raw), A, 'enabled', false)
  const saved = serializeRegistry(raw, next)
  assert.deepEqual(JSON.parse(saved), [entry({ enabled: false }), ...broken])
  // 反复保存不会增加或丢失
  assert.equal(serializeRegistry(saved, next), saved)
})

test('installing or removing an extension replaces its unreadable entry', async () => {
  const { parseRegistry, serializeRegistry, upsert, without } = await load()
  const raw = JSON.stringify([{ id: B, info: 'broken' }, entry()])
  const list = parseRegistry(raw)
  assert.deepEqual(JSON.parse(serializeRegistry(raw, upsert(list, B, info()))), [entry(), entry({ id: B })])
  assert.deepEqual(JSON.parse(serializeRegistry(raw, without(list, B), B)), [entry()])
  // 重复的条目不能在删除后又冒出来
  const twice = JSON.stringify([entry(), entry({ enabled: false })])
  assert.deepEqual(JSON.parse(serializeRegistry(twice, without(parseRegistry(twice), A), A)), [])
})

test('a removed readable entry does not come back and a damaged list is never replaced', async () => {
  const { serializeRegistry } = await load()
  assert.equal(serializeRegistry(JSON.stringify([entry()]), []), '[]')
  assert.equal(serializeRegistry('', [entry()]), JSON.stringify([entry()]))
  assert.equal(serializeRegistry('{', [entry()]), undefined)
})

test('entries without a usable id are dropped', async () => {
  const { parseRegistry } = await load()
  const ids = [undefined, 5, [A], '', 'a'.repeat(31), 'a'.repeat(33), 'A'.repeat(32), 'q'.repeat(32),
    '../' + 'a'.repeat(29), A + '\n']
  for (const id of ids) {
    const raw = JSON.stringify([entry({ id }), entry({ id: B })])
    assert.deepEqual(parseRegistry(raw), [entry({ id: B })], String(id))
  }
})

test('entries without well-formed info are dropped', async () => {
  const { parseRegistry } = await load()
  const broken = [undefined, null, 'x', [],
    info({ name: undefined }), info({ name: '' }), info({ name: 5 }), info({ description: undefined }),
    info({ version: '' }), info({ version: 1 }), info({ icon: undefined }), info({ icon: '../x.png' }),
    info({ icon: '/x.png' }), info({ permissions: 'tabs' }), info({ permissions: [1] }),
    info({ hosts: undefined }), info({ hosts: [null] }), info({ minimumChrome: '1' })]
  for (const value of broken) {
    const raw = JSON.stringify([entry({ info: value }), entry({ id: B })])
    assert.deepEqual(parseRegistry(raw), [entry({ id: B })], JSON.stringify(value))
  }
})

test('a damaged switch reads as off, and one id is listed once', async () => {
  const { parseRegistry } = await load()
  const raw = JSON.stringify([
    entry({ enabled: 'true', incognito: 1, extra: 'x', info: info({ extra: 'x' }) }), entry()
  ])
  assert.deepEqual(parseRegistry(raw), [entry({ enabled: false })])
})

test('a failed save is reported to the caller and leaves the old list', () => {
  const store = readFileSync(new URL('./ExtensionStore.ets', source), 'utf8')
  const write = store.slice(store.indexOf('write(list'))
  assert.match(write, /^write\(list: InstalledExtension\[\], removed: string = ''\): boolean \{/)
  assert.match(write, /if \(this\.storage === undefined\) \{\s*return false;/)
  // 读旧值、写内存、落盘各自一个 try：读或写内存失败时直接返回，只有写进内存之后才回滚
  const read = /try \{\s*previous = this\.storage\.getSync\(LIST_KEY, ''\);\s*\} catch \{\s*return false;\s*\}\s*/
  // 旧内容认不出来时一个字都不写
  const merge = /const text = typeof previous === 'string' \? serializeRegistry\(previous, list, removed\) : undefined;\s*if \(text === undefined\) \{\s*return false;\s*\}\s*/
  const put = /try \{\s*this\.storage\.putSync\(LIST_KEY, text\);\s*\} catch \{\s*return false;\s*\}\s*/
  const flush = /try \{\s*this\.storage\.flushSync\(\);\s*return true;\s*\} catch \{/
  assert.match(write, new RegExp(read.source + merge.source + put.source + flush.source))
  assert.equal(write.match(/putSync\(/g).length, 2)
  assert.match(write.slice(write.indexOf('flushSync')), /putSync\(LIST_KEY, previous\)[\s\S]*return false;/)
  assert.doesNotMatch(write, /\?\.|throw /)
})

test('an unreadable registry is not mistaken for an empty one', () => {
  const store = readFileSync(new URL('./ExtensionStore.ets', source), 'utf8')
  const start = store.indexOf('readable(): InstalledExtension[] | undefined {')
  assert.ok(start > 0)
  const readable = store.slice(start, store.indexOf('read(): InstalledExtension[] {'))
  assert.match(readable, /if \(this\.storage === undefined\) \{\s*return undefined;/)
  assert.match(readable, /catch \{\s*return undefined;/)
  assert.match(readable, /typeof raw === 'string' \? parseRegistry\(raw\) : undefined/)
  assert.match(store, /return this\.readable\(\) \?\? \[\];/)
  const installer = readFileSync(new URL('./ExtensionInstaller.ets', source), 'utf8')
  assert.match(installer, /this\.store\.write\(without\(list, id\), id\)/)
})

test('an extension that runs in pages waits for the user to accept the risk', async () => {
  const { canRun, needsConsent, withSwitch, upsert, parseRegistry } = await load()
  const list = freeze([entry()])
  assert.equal(canRun(list[0]), false)
  const accepted = withSwitch(list, A, 'riskAccepted', true)
  assert.equal(canRun(accepted[0]), true)
  // 更新和保存都不会丢掉
  assert.equal(upsert(accepted, A, info({ version: '2.0' }))[0].riskAccepted, true)
  assert.deepEqual(parseRegistry(JSON.stringify(accepted)), accepted)
  assert.equal(canRun(withSwitch(accepted, A, 'enabled', false)[0]), false)
  // 没有网页脚本的不用问；更新后有了就要问
  const quiet = [entry({ info: info({ hasPageScripts: false }) })]
  assert.deepEqual([needsConsent(quiet[0]), canRun(quiet[0])], [false, true])
  assert.equal(canRun(upsert(quiet, A, info())[0]), false)
})
