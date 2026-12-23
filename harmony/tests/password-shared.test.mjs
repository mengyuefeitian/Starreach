import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const load = async name => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(new URL('model/' + name, ets), 'utf8'))))
const shared = () => load('SharedPolicy.ets')

const meta = (alias, origin, username, stamp = '2026-01-01T00:00:00.000Z', baseId = '') =>
  ({ alias, origin, username, stamp, baseId })

test('the save location accepts arcanekey', async () => {
  const { parseSaveMode } = await load('PasswordPolicy.ets')
  assert.equal(parseSaveMode('arcanekey'), 'arcanekey')
  assert.equal(parseSaveMode('other'), 'local')
})

test('only a well formed config enables arcanekey', async () => {
  const { parseSharedConfig } = await shared()
  assert.deepEqual(parseSharedConfig('face:1'), { mode: 'face', fallback: true })
  assert.deepEqual(parseSharedConfig('lock:0'), { mode: 'lock', fallback: false })
  for (const bad of ['', 'off:0', 'face', 'face:2', 'voice:1', 'face:1:1']) assert.equal(parseSharedConfig(bad), null, bad)
})

test('sites are accepted exactly as the authenticator accepts them', async () => {
  const { shareOrigin } = await shared()
  assert.equal(shareOrigin('https://Login.Example.com:443'), 'https://login.example.com')
  assert.equal(shareOrigin('http://example.com:8080'), 'http://example.com:8080')
  for (const bad of ['https://intranet', 'https://[::1]', 'https://my_host.example.com', 'ftp://a.com', '']) {
    assert.equal(shareOrigin(bad), '', bad)
  }
})

test('a pending save hides only the older copy of the same account', async () => {
  const { sharedEntries } = await shared()
  const newer = sharedEntries([meta('ak_1', 'https://a.com', 'u'), meta('ak_config', '', 'face:1', 'face:1'),
    meta('sr_x', 'https://a.com', 'u', '2026-02-01T00:00:00.000Z', '1')])
  assert.deepEqual(newer.map(e => [e.id, e.pending]), [['sr_x', true]])
  const older = sharedEntries([meta('ak_1', 'https://a.com', 'u', '2026-03-01T00:00:00.000Z'),
    meta('sr_x', 'https://a.com', 'u', '2026-02-01T00:00:00.000Z', '1')])
  assert.deepEqual(older.map(e => e.id).sort(), ['ak_1', 'sr_x'])
  const two = sharedEntries([meta('sr_a', 'https://a.com', 'u', '2026-02-01T00:00:00.000Z'),
    meta('sr_b', 'https://a.com', 'u', '2026-02-02T00:00:00.000Z'), meta('ak_2', 'https://a.com', 'other')])
  assert.deepEqual(two.map(e => e.id).sort(), ['ak_2', 'sr_b'])
})

test('plain http records always need confirmation and still match their site', async () => {
  const { sharedEntries, sharedMatches } = await shared()
  const { matchCredentials } = await load('PasswordPolicy.ets')
  const list = sharedEntries([meta('ak_1', 'https://example.com', 'a'), meta('ak_2', 'http://example.com', 'b'),
    meta('ak_3', 'http://m.example.com', 'c'), meta('ak_4', 'http://other.com', 'd')])
  const found = sharedMatches(list, 'https://example.com', matchCredentials)
  assert.deepEqual(found.exact.map(e => e.username), ['a'])
  assert.deepEqual(found.related.map(e => e.username).sort(), ['b', 'c'])
})

test('a repeat login is quiet only while the digest and the shared record both exist', async () => {
  const { decideShared, sharedEntries } = await shared()
  const list = sharedEntries([meta('ak_1', 'https://a.com', 'u')])
  const submitted = { username: 'u', password: 'p' }
  assert.equal(decideShared(false, 'https://a.com', submitted, list, [], ['u']), 'none')
  assert.equal(decideShared(false, 'https://a.com', submitted, list, [], []), 'update')
  assert.equal(decideShared(false, 'https://a.com', submitted, [], [], ['u']), 'save')
  assert.equal(decideShared(true, 'https://a.com', submitted, list, [], []), 'none')
  assert.equal(decideShared(false, 'https://a.com', submitted, list, ['https://a.com'], []), 'none')
  assert.equal(decideShared(false, 'https://intranet', submitted, [], [], []), 'none')
  // 两步登录：没有账号
  assert.equal(decideShared(false, 'https://a.com', { username: '', password: 'p' }, list, [], ['u']), 'none')
  assert.equal(decideShared(false, 'https://a.com', { username: '', password: 'q' }, list, [], []), 'save')
})

test('a new save points at its copy and replaces older pending saves of that account only', async () => {
  const { baseIdFor, stalePendings } = await shared()
  const metas = [meta('ak_7', 'https://a.com', 'u'), meta('sr_old', 'https://a.com', 'u'),
    meta('sr_new', 'https://a.com', 'u'), meta('sr_else', 'https://a.com', 'other'), meta('sr_b', 'https://b.com', 'u')]
  assert.equal(baseIdFor(metas, 'https://a.com', 'u'), '7')
  assert.equal(baseIdFor(metas, 'https://a.com', 'nobody'), '')
  assert.deepEqual(stalePendings(metas, 'https://a.com', 'u', 'sr_new'), ['sr_old'])
})

test('digests of vanished records are dropped', async () => {
  const { staleDigests, sharedEntries } = await shared()
  const digests = [{ id: 'd1', origin: 'https://a.com', username: 'u', pending: '', base: '' },
    { id: 'd2', origin: 'https://a.com', username: 'gone', pending: '', base: '' }]
  assert.deepEqual(staleDigests(digests, sharedEntries([meta('ak_1', 'https://a.com', 'u')])), ['d2'])
})

test('a rejected or revoked update is offered again, an imported one is not', async () => {
  const { staleDigests, sharedEntries, copyStamp } = await shared()
  const before = [meta('ak_1', 'https://a.com', 'u', '2026-01-01T00:00:00.000Z')]
  const base = copyStamp(before, 'https://a.com', 'u')
  assert.notEqual(base, '')
  const digest = [{ id: 'd', origin: 'https://a.com', username: 'u', pending: 'sr_x', base }]
  const waiting = before.concat(meta('sr_x', 'https://a.com', 'u', '2026-02-01T00:00:00.000Z'))
  assert.deepEqual(staleDigests(digest, sharedEntries(waiting)), [])
  assert.deepEqual(staleDigests(digest, sharedEntries(before)), ['d'])
  const imported = [meta('ak_1', 'https://a.com', 'u', '2026-02-02T00:00:00.000Z')]
  assert.deepEqual(staleDigests(digest, sharedEntries(imported)), [])
})

test('the pending record points at the newest copy of the account', async () => {
  const { baseIdFor } = await shared()
  assert.equal(baseIdFor([meta('ak_1', 'https://a.com', 'u', '2026-01-01T00:00:00.000Z'),
    meta('ak_2', 'https://a.com', 'u', '2026-03-01T00:00:00.000Z')], 'https://a.com', 'u'), '2')
})

test('the config is read from the same listing as the records', async () => {
  const { configOf } = await shared()
  assert.deepEqual(configOf([meta('ak_config', '', 'lock:0')]), { mode: 'lock', fallback: false })
  assert.equal(configOf([meta('ak_1', 'https://a.com', 'u')]), null)
})

test('every copy of the legal text explains the shared store and what survives uninstalling', () => {
  const root = new URL('../../', import.meta.url)
  for (const name of ['privacy-policy', 'user-agreement']) {
    for (const file of [`harmony/entry/src/main/resources/rawfile/${name}.md`, `docs/${name}.md`, `docs/${name}.html`]) {
      const text = readFileSync(new URL(file, root), 'utf8')
      assert.match(text, /同一开发者的共享密码区/, file)
      assert.match(text, /只卸载其中一个应用/, file)
      assert.doesNotMatch(text, /用于与「星枢令」应用互相通信|用于后续与「星枢令」应用进行本地通信|用于与「星枢令」应用进行本地通信/, file)
    }
  }
})

test('clearing removes only password copies, never the config', async () => {
  const { copyAliases } = await shared()
  assert.deepEqual(copyAliases([meta('ak_config', '', 'face:1'), meta('ak_1', 'https://a.com', 'u'),
    meta('sr_x', 'https://a.com', 'u')]), ['ak_1'])
})

test('the legal text says accepted passwords follow the authenticator cloud sync', () => {
  const root = new URL('../../', import.meta.url)
  for (const name of ['privacy-policy', 'user-agreement']) {
    for (const file of [`harmony/entry/src/main/resources/rawfile/${name}.md`, `docs/${name}.md`, `docs/${name}.html`]) {
      assert.match(readFileSync(new URL(file, root), 'utf8'), /收录进星枢令后，按星枢令的云同步设置/, file)
    }
  }
})

test('a digest taken from a pending record stays tied to it', async () => {
  const { pendingBinding, copyStamp } = await shared()
  const metas = [meta('ak_1', 'https://a.com', 'u'), meta('sr_x', 'https://a.com', 'u', '2026-02-01T00:00:00.000Z')]
  assert.deepEqual(pendingBinding('sr_x', metas, 'https://a.com', 'u'),
    { alias: 'sr_x', base: copyStamp(metas, 'https://a.com', 'u') })
  assert.deepEqual(pendingBinding('ak_1', metas, 'https://a.com', 'u'), { alias: '', base: '' })
})

test('digests can still be cleared after the shared copies are gone, and pending rows are labelled', () => {
  const layer = readFileSync(new URL('components/PasswordLayer.ets', ets), 'utf8')
  assert.match(layer, /if \(this\.sharedCopies\.length > 0 \|\| this\.digestCount > 0\)/)
  assert.match(layer, /startsWith\('sr_'\) \? '（待收录）' : ''/)
  const vault = readFileSync(new URL('model/SharedVault.ets', ets), 'utf8')
  assert.match(vault, /pendingBinding\(existing\.id, metas/)
})

test('users who agreed to the previous text are asked again and told why', () => {
  const index = readFileSync(new URL('pages/Index.ets', ets), 'utf8')
  assert.match(index, /CONSENT_REVISION = '2'/)
  assert.match(index, /隐私政策和许可协议已更新，请重新阅读并同意/)
})

test('the privacy summary names ArcaneKey as a save location', () => {
  for (const file of ['../../docs/privacy-policy.md', '../../docs/privacy-policy.html', '../entry/src/main/resources/rawfile/privacy-policy.md']) {
    assert.match(readFileSync(new URL(file, import.meta.url), 'utf8'), /改用鸿蒙系统密码保险箱或星枢令/, file)
  }
})

const config = (stamp) => meta('ak_config', '', 'face:1', stamp)

test('free slots come from the config record and are absent for members', async () => {
  const { quotaFull } = await shared()
  assert.equal(quotaFull([config('face:1;0')], 'https://a.com', 'u'), true)
  assert.equal(quotaFull([config('face:1;1')], 'https://a.com', 'u'), false)
  // 会员、旧版星枢令、没有配置：不限
  assert.equal(quotaFull([config('face:1')], 'https://a.com', 'u'), false)
  assert.equal(quotaFull([], 'https://a.com', 'u'), false)
})

test('pending new accounts use up the free slots, one per account', async () => {
  const { quotaFull } = await shared()
  const metas = [config('face:1;2'), meta('sr_1', 'https://b.com', 'u'), meta('sr_2', 'https://b.com', 'u')]
  assert.equal(quotaFull(metas, 'https://a.com', 'u'), false)
  assert.equal(quotaFull(metas.concat(meta('sr_3', 'https://c.com', 'u')), 'https://a.com', 'u'), true)
  // 改已有账号的密码不占名额
  assert.equal(quotaFull(metas.concat(meta('sr_4', 'https://d.com', 'u'), meta('ak_9', 'https://d.com', 'u')),
    'https://a.com', 'u'), false)
})

test('a full quota never blocks an account that already exists', async () => {
  const { quotaFull } = await shared()
  const metas = [config('face:1;0'), meta('ak_1', 'https://a.com', 'u'), meta('sr_1', 'https://b.com', 'u')]
  assert.equal(quotaFull(metas, 'https://a.com', 'u'), false)
  assert.equal(quotaFull(metas, 'https://b.com', 'u'), false)
  assert.equal(quotaFull(metas, 'https://a.com', 'other'), true)
})

test('a full quota is refused before any verification', () => {
  const vault = readFileSync(new URL('model/SharedVault.ets', ets), 'utf8')
  const save = vault.slice(vault.indexOf('export async function savePending'))
  const full = save.indexOf("return saveResult('full')")
  assert.ok(full > 0 && full < save.indexOf('readShared(existing.id') && full < save.indexOf('authorizeShared('))
})

test('when the quota is full the user is offered to switch to local storage and save there', () => {
  const layer = readFileSync(new URL('components/PasswordLayer.ets', ets), 'utf8')
  assert.match(layer, /outcome === 'full'\) \{\s*this\.offerLocalSave\(current\.origin, submitted\)/)
  const offer = layer.slice(layer.indexOf('private offerLocalSave'), layer.indexOf('private neverForSite'))
  assert.match(offer, /title: '额度已满'/)
  assert.match(offer, /value: '保存到本地'[\s\S]*saveCredential\(origin, submitted\)[\s\S]*this\.onModeChange\('local'\)/)
  assert.match(offer, /defaultFocus: true/)
})

test('save locations are listed as local, ArcaneKey, system', () => {
  const layer = readFileSync(new URL('components/PasswordLayer.ets', ets), 'utf8')
  const order = ["title: '本地保存'", "title: '星枢令'", "title: '系统密码保险箱'"].map(text => layer.indexOf(text))
  assert.ok(order[0] > 0 && order[0] < order[1] && order[1] < order[2], order.join())
  assert.doesNotMatch(layer, /仅本地保存/)
  assert.doesNotMatch(readFileSync(new URL('components/Browser.ets', ets), 'utf8'), /仅本地保存/)
})

test('the save location is switched only after the local copy is stored, and a failure asks again', () => {
  const layer = readFileSync(new URL('components/PasswordLayer.ets', ets), 'utf8')
  const offer = layer.slice(layer.indexOf('private offerLocalSave'), layer.indexOf('private neverForSite'))
  assert.match(offer, /saveCredential\(origin, submitted\)\.then\(\(\) => \{\s*this\.onModeChange\('local'\)/)
  assert.match(offer, /catch\(\(\) => \{[\s\S]*this\.offerLocalSave\(origin, submitted\)/)
})

test('rows are rebuilt when they become the first one, so no divider is left on top', () => {
  const layer = readFileSync(new URL('components/PasswordLayer.ets', ets), 'utf8')
  const lists = layer.match(/divided: index > 0/g).length
  assert.equal(layer.match(/index === 0/g)?.length ?? 0, lists)
})
