import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = new URL('../entry/src/main/ets/model/extensions/Manifest.ets', import.meta.url)
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(source, 'utf8'))))

const manifest = extra => JSON.stringify({ manifest_version: 3, name: 'x', version: '1.0', ...extra })
const ALL = '可以读取和修改你访问的网页，包括你输入的内容'
const SITES = '可以读取和修改这些网站：'
const TABS = '可以查看你打开的标签页'
const STORE = '在本机保存设置和数据'
const NET = '可以拦截或修改网络请求'
const OTHER = '还申请了这些权限：'

test('localised names come from the default messages', async () => {
  const { readManifest } = await load()
  const messages = JSON.stringify({ APPNAME: { message: 'Dark Reader' }, d: { message: '深色' } })
  const result = readManifest(manifest({ name: '__MSG_appName__', description: '__MSG_D__' }), messages, 144)
  assert.equal(result.problem, '')
  assert.equal(result.info.name, 'Dark Reader')
  assert.equal(result.info.description, '深色')
})

test('an unresolved name is refused and an unresolved description is empty', async () => {
  const { readManifest } = await load()
  for (const messages of ['', '{', 'null', '{"a":1}', '{"a":{"message":5}}']) {
    assert.equal(readManifest(manifest({ name: '__MSG_a__' }), messages, 144).problem, 'format', messages)
  }
  assert.equal(readManifest(manifest({ name: '__MSG_constructor__' }), '{}', 144).problem, 'format')
  assert.equal(readManifest(manifest({ description: '__MSG_no__' }), '', 144).info.description, '')
})

test('control and direction characters cannot reshape the dialog text', async () => {
  const { readManifest } = await load()
  const result = readManifest(manifest({ name: 'a\n\u202Eb', description: '\u0000c\td' }), '', 144)
  assert.equal(result.info.name, 'a b')
  assert.equal(result.info.description, 'c d')
  assert.equal(readManifest(manifest({ host_permissions: ['https://a.com\n/x'] }), '', 144).problem, 'format')
})

test('a byte order mark does not break parsing', async () => {
  const { readManifest } = await load()
  const result = readManifest('\uFEFF' + manifest({ name: '__MSG_n__' }), '\uFEFF{"n":{"message":"ok"}}', 144)
  assert.equal(result.info.name, 'ok')
})

test('the largest icon is chosen', async () => {
  const { readManifest } = await load()
  const icon = icons => readManifest(manifest({ icons }), '', 144).info.icon
  assert.equal(icon({ 16: 'a', 128: 'b', 48: 'c' }), 'b')
  assert.equal(icon({ 16: '//img/a.png', 128: 7, big: 'z' }), 'img/a.png')
  assert.equal(icon({ 16: '/../a.png' }), '')
  assert.equal(icon('a.png'), '')
})

test('hosts merge host permissions and content script matches', async () => {
  const { readManifest } = await load()
  const info = readManifest(manifest({
    permissions: ['storage', 5, 'storage'],
    host_permissions: ['https://a.com/*', null],
    content_scripts: [{ matches: ['https://a.com/*', 'https://b.com/*'] }, null, { js: [] }],
  }), '', 144).info
  assert.deepEqual(info.hosts, ['https://a.com/*', 'https://b.com/*'])
  assert.deepEqual(info.permissions, ['storage'])
  assert.equal(info.version, '1.0')
})

test('all-site access is stated first and plainly', async () => {
  const { permissionLines } = await load()
  for (const pattern of ['<all_urls>', '*://*/*', 'http://*/*', 'HTTPS://*/*', '*://*/', '*://*:*/*',
    'https://*/path*', '*://*.com/*']) {
    assert.deepEqual(permissionLines([], [pattern]), [ALL], pattern)
  }
  assert.deepEqual(permissionLines(['declarativeNetRequestFeedback', 'unlimitedStorage', 'tabs', 'storage',
    'alarms', 'declarativeNetRequest'], ['https://a.com/*', '<all_urls>']), [ALL, TABS, STORE, NET, OTHER + 'alarms'])
  assert.deepEqual(permissionLines(['<all_urls>'], []), [ALL])
})

test('named sites are listed once each', async () => {
  const { permissionLines } = await load()
  assert.deepEqual(permissionLines([], ['https://A.com/*', 'http://a.com:8080/x', '*://*.b.com/*']),
    [SITES + 'a.com、*.b.com'])
  assert.deepEqual(permissionLines([], ['file:///*']), [SITES + 'file:///*'])
  assert.deepEqual(permissionLines([], []), [])
})

test('only newly requested access is reported for an update', async () => {
  const { addedAccess } = await load()
  const of = (hosts, permissions = []) => ({ hosts, permissions })
  const a = 'https://a.com/*'
  const b = 'https://b.com/*'
  const added = (before, after) => addedAccess(before, after)
  assert.deepEqual(added(of([a]), of([a, b])), [SITES + 'a.com、b.com'])
  assert.deepEqual(added(of([a, b]), of([a])), [])
  assert.deepEqual(added(of([a, b]), of([b, a])), [])
  assert.deepEqual(added(of(['<all_urls>']), of([a])), [])
  assert.deepEqual(added(of([a]), of(['<all_urls>'])), [ALL])
  assert.deepEqual(added(of(['http://*/*']), of(['<all_urls>'])), [])
  assert.deepEqual(added(of(['*://*.a.com/*']), of(['https://x.a.com/*', a])), [])
  assert.deepEqual(added(of([a]), of(['*://*.a.com/*'])), [SITES + '*.a.com'])
  assert.deepEqual(added(of([], ['storage']), of([], ['storage', 'unlimitedStorage'])), [])
  assert.deepEqual(added(of([a]), of([a], ['tabs', 'declarativeNetRequest'])), [TABS, NET])
})

test('manifest v2 and newer kernel requirements are refused', async () => {
  const { readManifest } = await load()
  assert.equal(readManifest(manifest({ manifest_version: 2 }), '', 144).problem, 'mv2')
  assert.equal(readManifest(manifest({ minimum_chrome_version: '150' }), '', 144).problem, 'kernel')
  const ok = readManifest(manifest({ minimum_chrome_version: '144.0.1' }), '', 144)
  assert.equal(ok.problem, '')
  assert.equal(ok.info.minimumChrome, 144)
  assert.equal(readManifest(manifest({ minimum_chrome_version: 150 }), '', 144).info.minimumChrome, 0)
})

test('broken json or a missing name is a format problem', async () => {
  const { readManifest } = await load()
  const bad = ['', '{', 'null', '[]', '"a"', '3', manifest({ name: undefined }), manifest({ name: 5 }),
    manifest({ name: '  ' }), manifest({ version: undefined }), manifest({ manifest_version: '3' }),
    manifest({ manifest_version: 4 }), manifest({ permissions: 'tabs' }), manifest({ host_permissions: {} }),
    manifest({ content_scripts: {} }), manifest({ content_scripts: [{ matches: '<all_urls>' }] })]
  for (const text of bad) {
    assert.equal(readManifest(text, '', 144).problem, 'format', text)
  }
  const odd = readManifest(manifest({ description: [], icons: null, minimum_chrome_version: {} }), '', 144)
  assert.equal(odd.problem, '')
})

test('a site name that could forge dialog text is refused', async () => {
  const { readManifest } = await load()
  const problem = extra => readManifest(manifest(extra), '', 144).problem
  const forged = ['https://a.com\n可以放心使用/*', 'https://a.com（仅用于翻译，不读取内容）/*',
    'https://a.com、b.com/*', 'https://例子.com/*']
  for (const pattern of forged) {
    assert.equal(problem({ permissions: [pattern] }), 'format', pattern)
    assert.equal(problem({ host_permissions: [pattern] }), 'format', pattern)
    assert.equal(problem({ content_scripts: [{ matches: [pattern] }] }), 'format', pattern)
  }
  assert.equal(problem({ host_permissions: ['本扩展不会读取任何内容'] }), 'format')
  assert.equal(problem({ host_permissions: ['https://a.com/foo bar/*', 'https://xn--fsqu00a.com/*'] }), '')
})

test('permissions without their own wording are listed together', async () => {
  const { permissionLines, addedAccess } = await load()
  assert.deepEqual(permissionLines(['history', 'storage', 'cookies', 'history', 'https://a.com/*'], []),
    [SITES + 'a.com', STORE, OTHER + 'history、cookies'])
  for (const power of ['debugger', 'proxy']) {
    assert.deepEqual(permissionLines([power], []), [ALL, OTHER + power])
    assert.deepEqual(permissionLines([power], ['https://a.com/*']), [ALL, OTHER + power])
  }
  const of = (permissions, hosts = []) => ({ permissions, hosts })
  assert.deepEqual(addedAccess(of(['history']), of(['history', 'cookies'])), [OTHER + 'history、cookies'])
  assert.deepEqual(addedAccess(of(['history', 'cookies']), of(['cookies'])), [])
  assert.deepEqual(addedAccess(of([]), of(['proxy'])), [ALL, OTHER + 'proxy'])
  assert.deepEqual(addedAccess(of([], ['<all_urls>']), of(['debugger'], ['<all_urls>'])), [OTHER + 'debugger'])
  assert.deepEqual(addedAccess(of(['debugger']), of(['debugger'], ['<all_urls>'])), [])
})

test('a permission id that could forge dialog text is refused', async () => {
  const { readManifest } = await load()
  const problem = id => readManifest(manifest({ permissions: [id] }), '', 144).problem
  for (const id of ['', 'a b', 'history、cookies', '不读取内容', 'a\nb', 'x'.repeat(65)]) {
    assert.equal(problem(id), 'format', id)
  }
  assert.equal(problem('system.cpu'), '')
})

test('narrow grants do not count as access to every site on update', async () => {
  const { addedAccess } = await load()
  const of = hosts => ({ permissions: [], hosts })
  const added = (before, after) => addedAccess(of(before), of(after))
  for (const narrow of ['file://*/*', 'ftp://*/*', 'file:///*', '*://*.com/*']) {
    assert.deepEqual(added([narrow], ['<all_urls>']), [ALL], narrow)
    assert.deepEqual(added([narrow], ['*://*/*']), [ALL], narrow)
  }
  assert.deepEqual(added(['file://a.com/*'], ['https://a.com/*']), [SITES + 'a.com'])
  assert.deepEqual(added(['file://*/*'], ['https://a.com/*']), [SITES + 'a.com'])
  assert.deepEqual(added(['*://*.com/*'], ['https://a.com/*', '*://*.b.com/*']), [])
  assert.deepEqual(added(['*://*.com/*'], ['*://*.com/*']), [])
  assert.deepEqual(added(['*://*.com/*'], ['https://a.org/*']), [SITES + 'a.org'])
  assert.deepEqual(added(['file://*/*'], ['file://a.com/*']), [])
  assert.deepEqual(added(['https://*/*'], ['<all_urls>']), [])
})

test('name, version and description cannot crowd out the permission lines', async () => {
  const { readManifest } = await load()
  const read = extra => readManifest(manifest(extra), '', 144)
  assert.equal(read({ name: 'n'.repeat(75), version: '1'.repeat(32) }).problem, '')
  assert.equal(read({ name: 'n'.repeat(76) }).problem, 'format')
  assert.equal(read({ version: '1'.repeat(33) }).problem, 'format')
  assert.equal(read({ description: 'd'.repeat(500) }).info.description, 'd'.repeat(132))
  assert.equal(read({ description: 'd'.repeat(131) + '\u{1F600}' }).info.description, 'd'.repeat(131))
})

test('the default locale is only accepted as a plain folder name', async () => {
  const { defaultLocale } = await load()
  const read = value => defaultLocale(JSON.stringify({ default_locale: value }))
  for (const locale of ['en', 'zh_CN', 'es_419', 'fil', 'pt-BR']) {
    assert.equal(read(locale), locale)
  }
  for (const locale of [undefined, '', 5, ['en'], '..', '../en', 'en/..', '/en', 'en\\x', 'en\n', 'e n', 'en%2f', 'x'.repeat(40)]) {
    assert.equal(read(locale), '', String(locale))
  }
  assert.equal(defaultLocale('\uFEFF{"default_locale":"en"}'), 'en')
  assert.equal(defaultLocale('nope'), '')
})
