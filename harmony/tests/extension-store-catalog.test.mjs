import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const load = name => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/extensions/' + name + '.ets'))))

const ID = 'amkbmndfnliijdhojkpoglbnaaahippg'
const SUFFIX = '（微软扩展）'
const ICON = 'https://store-images.s-microsoft.com/image/apps.1.a.b.c'
// 只用来造 32 位的小写 a-p ID，不是商店的真实数据
const idFor = n => Array.from(String(n).padStart(32, '0'), digit => 'abcdefghij'[Number(digit)]).join('')
const entry = (overrides = {}) => ({
  crxId: ID, name: 'Sample', developerName: 'Dev', shortDescription: 'Short', logoUrl: '//store-images.s-microsoft.com/image/1',
  ...overrides
})
const list = (entries, extra = {}) => JSON.stringify({ extensionList: entries, hasMorePages: false, nextPageNo: -1, ...extra })

test('a list entry needs a 32-character a-p id; anything else is dropped', async () => {
  const { parseList } = await load('StoreCatalog')
  const bad = ['AMKBMNDFNLIIJDHOJKPOGLBNAAAHIPPG', 'amkbmndfnliijdhojkpoglbnaaahipp', 'amkbmndfnliijdhojkpoglbnaaahippgg',
    'amkbmndfnliijdhojkpoglbnaaahipq0', '', ' ' + ID]
  const entries = bad.map(crxId => entry({ crxId })).concat([entry({ crxId: undefined })])
  assert.deepEqual(parseList(list(entries)), [])
  assert.deepEqual(parseList(list([entry()])).map(item => item.id), [ID])
})

test('invalid JSON, wrong shapes and oversized bodies give an empty list without throwing', async () => {
  const { parseList, parseDetail } = await load('StoreCatalog')
  for (const body of ['', '{', 'null', '[]', '"x"', '{"extensionList":5}', '{"extensionList":[null,1,"a",[]]}',
    'x'.repeat(512 * 1024 + 1)]) {
    assert.deepEqual(parseList(body), [], body.slice(0, 20))
    assert.equal(parseDetail(body, ID), undefined)
  }
  assert.deepEqual(parseList(undefined), [])
})

test('at most sixty items are kept, and duplicate ids are kept once', async () => {
  const { parseList } = await load('StoreCatalog')
  const many = Array.from({ length: 70 }, (_, index) => entry({ crxId: idFor(index), name: 'n' + index }))
  assert.equal(parseList(list(many)).length, 60)
  assert.deepEqual(parseList(list([entry(), entry({ name: 'again' })])).map(item => item.name), ['Sample（微软扩展）'])
})

test('oversized text is cut, and control or direction characters cannot reshape it', async () => {
  const { parseList } = await load('StoreCatalog')
  const [item] = parseList(list([entry({ name: 'a'.repeat(500), shortDescription: 'b'.repeat(5000),
    developerName: 'c\u0001 d\u202E' })]))
  assert.equal(item.name, 'a'.repeat(80) + SUFFIX)
  assert.equal(item.summary.length, 200)
  assert.equal(item.developer, 'c d')
})

test('names are not empty and always end with the Edge store mark', async () => {
  const { parseList } = await load('StoreCatalog')
  assert.deepEqual(parseList(list([entry({ name: '  \u0000 ' })])), [])
  assert.deepEqual(parseList(list([entry({ name: 5 })])), [])
  assert.deepEqual(parseList(list([entry({ name: '沉浸式翻译' })])).map(item => item.name), ['沉浸式翻译' + SUFFIX])
})

test('icons are kept only as https addresses on the store image host', async () => {
  const { parseList } = await load('StoreCatalog')
  const icon = logoUrl => parseList(list([entry({ logoUrl })]))[0].iconUri
  assert.equal(icon(ICON), ICON)
  assert.equal(icon('//store-images.s-microsoft.com/image/1.a'), 'https://store-images.s-microsoft.com/image/1.a')
  for (const bad of ['http://store-images.s-microsoft.com/a', 'https://evil.example/a.png', 'javascript:alert(1)',
    'https://store-images.s-microsoft.com.evil.example/a', 'https://user@store-images.s-microsoft.com/a',
    'https://store-images.s-microsoft.com:8443/a', 'https://store-images.s-microsoft.com/a b', 5, null]) {
    assert.equal(icon(bad), '', String(bad))
  }
  // 图标不合格时条目保留，只是没有图标
  assert.equal(parseList(list([entry({ logoUrl: 'http://x.example/a' })])).length, 1)
})

test('unknown fields are ignored and a bad entry does not stop the rest', async () => {
  const { parseList } = await load('StoreCatalog')
  const items = parseList(list([null, entry({ crxId: 'bad' }), entry({ name: 'Good', extra: { deep: [1, 2] } })], { surprise: 1 }))
  assert.deepEqual(items.map(item => item.name), ['Good' + SUFFIX])
  assert.deepEqual(Object.keys(items[0]).sort(), ['description', 'developer', 'iconUri', 'id', 'name', 'summary', 'version'])
})

test('the detail must be for the requested id and gives the description, developer and version', async () => {
  const { parseDetail } = await load('StoreCatalog')
  const body = JSON.stringify({ crxId: ID, name: 'Immersive', developer: 'Dev', version: '4.9.1',
    description: 'Long text', shortDescription: 'Short', logoUrl: ICON })
  assert.deepEqual(parseDetail(body, ID), {
    id: ID, name: 'Immersive' + SUFFIX, developer: 'Dev', version: '4.9.1', summary: 'Short',
    description: 'Long text', iconUri: ICON
  })
  assert.equal(parseDetail(body, idFor(1)), undefined)
  assert.equal(parseDetail(JSON.stringify({ name: 'x' }), ID), undefined)
})

test('the store list is read page by page, with a page limit', async () => {
  const { catalogFrom } = await load('StoreCatalog')
  const asked = []
  const pages = {
    1: list([entry({ crxId: idFor(1) })], { hasMorePages: true, nextPageNo: 2 }),
    2: list([entry({ crxId: idFor(2) })], { hasMorePages: true, nextPageNo: 3 }),
    3: list([entry({ crxId: idFor(3) })], { hasMorePages: true, nextPageNo: 4 }),
    4: list([entry({ crxId: idFor(4) })], { hasMorePages: true, nextPageNo: 5 }),
    5: list([entry({ crxId: idFor(5) })])
  }
  const items = await catalogFrom({
    fetchPage: async page => { asked.push(page); return pages[page] },
    readCache: () => '', writeCache: () => {}
  })
  assert.deepEqual(asked, [1, 2, 3, 4])
  assert.equal(items.length, 4)
})

test('a next page that does not move forward ends the list instead of looping', async () => {
  const { catalogFrom } = await load('StoreCatalog')
  const run = async nextOf => {
    const asked = []
    await catalogFrom({
      fetchPage: async page => {
        asked.push(page)
        if (asked.length > 10) throw new Error('kept asking')
        return list([entry({ crxId: idFor(page) })], { hasMorePages: true, nextPageNo: nextOf(page) })
      },
      readCache: () => '', writeCache: () => {}
    })
    return asked
  }
  assert.deepEqual(await run(() => 1), [1])
  assert.deepEqual(await run(page => page === 1 ? 2 : 1), [1, 2])
})

test('a failed page keeps the items already read and still saves them', async () => {
  const { catalogFrom } = await load('StoreCatalog')
  let written = ''
  const items = await catalogFrom({
    fetchPage: async page => page === 1 ? list([entry()], { hasMorePages: true, nextPageNo: 2 }) : undefined,
    readCache: () => '', writeCache: text => { written = text }
  })
  assert.deepEqual(items.map(item => item.id), [ID])
  assert.equal(JSON.parse(written).length, 1)
})

test('offline, the cache is used; without a cache the built-in eleven are used', async () => {
  const { catalogFrom, fallbackItems } = await load('StoreCatalog')
  const offline = { fetchPage: async () => undefined, writeCache: () => { throw new Error('must not write') } }
  const cached = await catalogFrom({ ...offline, readCache: () => JSON.stringify([{ id: ID, name: 'Cached', developer: '', version: '', summary: '', description: '', iconUri: '' }]) })
  assert.deepEqual(cached.map(item => item.name), ['Cached' + SUFFIX])
  for (const text of ['', '{', '[{"id":"bad"}]', 'null']) {
    const fallback = await catalogFrom({ ...offline, readCache: () => text })
    assert.deepEqual(fallback, fallbackItems().map(item => ({ ...item, name: item.name + SUFFIX })))
  }
  const built = fallbackItems()
  assert.equal(built.length, 11)
  assert.equal(new Set(built.map(item => item.id)).size, 11)
  assert.ok(built.every(item => /^[a-p]{32}$/.test(item.id) && item.name !== ''))
  assert.ok(built.some(item => item.id === ID && item.name.startsWith('沉浸式翻译')))
})

test('a successful load saves the cache, which is read back through the same checks', async () => {
  const { catalogFrom, parseList } = await load('StoreCatalog')
  let saved = ''
  const first = await catalogFrom({
    fetchPage: async () => list([entry(), entry({ crxId: idFor(9), logoUrl: 'http://bad.example/x' })]),
    readCache: () => '', writeCache: text => { saved = text }
  })
  assert.equal(first.length, 2)
  const back = await catalogFrom({ fetchPage: async () => undefined, readCache: () => saved, writeCache: () => {} })
  assert.deepEqual(back, first)
  assert.equal(parseList(list([entry()]))[0].name, 'Sample' + SUFFIX)
})

test('the store addresses and the platform request follow the installer, with no cookie and no user data', async () => {
  const { listAddress, detailAddress, STORE_LIST_LIMIT_BYTES } = await load('StoreSource')
  assert.equal(listAddress(1), 'https://microsoftedge.microsoft.com/addons/getcuratedextensionslistv2/Edge_Android_Extensions?hl=zh-CN&gl=CN&noItems=18&pgNo=1&IncludeExtensionDetailsFields=true')
  assert.equal(detailAddress(ID), 'https://microsoftedge.microsoft.com/addons/getproductdetailsbycrxid/' + ID + '?hl=zh-CN&gl=CN')
  assert.equal(STORE_LIST_LIMIT_BYTES, 512 * 1024)
  const platform = source('model/extensions/StoreCatalogPlatform.ets')
  assert.match(platform, /from '@kit\.NetworkKit'/)
  assert.match(platform, /maxLimit: /)
  assert.doesNotMatch(platform, /[Cc]ookie|[Aa]uthorization|[Uu]ser-?[Aa]gent|deviceId|getUdid|getOAID/)
  assert.doesNotMatch(platform, /edge\.microsoft\.com|microsoftedge\.microsoft\.com/)
})

test('a store item shows its support from the built-in knowledge only', async () => {
  const { cardFromStore } = await load('ExtensionCard')
  const item = { id: ID, name: '沉浸式翻译（微软扩展）', developer: 'Dev', version: '4', summary: 'a', description: 'b', iconUri: ICON }
  const card = cardFromStore(item, false)
  assert.deepEqual(card, { id: ID, name: item.name, developer: 'Dev', version: '4', summary: 'a', description: 'b',
    iconUri: ICON, support: '已验证', builtin: false })
  assert.equal(cardFromStore({ ...item, id: idFor(7) }, true).support, '暂不可运行')
  assert.equal(cardFromStore({ ...item, id: idFor(7) }, false).support, '未验证')
})

test('the center shows the store list, loads details on demand and keeps text as Text', async () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /import \{ loadCatalog, loadDetail \} from '\.\.\/\.\.\/model\/extensions\/StoreCatalogPlatform'/)
  assert.match(center, /loadCatalog\(context\)/)
  assert.match(center, /this\.recommended = items;\s*this\.refresh\(\);/)
  assert.match(center, /loadDetail\(id\)/)
  const catalogRow = center.split('private catalogCard()')[1].split('@Builder')[0]
  assert.match(catalogRow, /ForEach\(this\.recommended/)
  assert.match(catalogRow, /siteIcon: item\.iconUri/)
  assert.doesNotMatch(center, /RichText|Web\(\{/)
})

const ADGUARD_VPN = 'bkcoaehlnhbggcbmohegigjfgfdiihmp'
const BROWSEC = 'fjnehcbecaggobjholekjijaaekbnlgj'

test('VPN and proxy extensions are never shown: the two known ids are dropped from live pages', async () => {
  const { parseList, parseDetail } = await load('StoreCatalog')
  const shown = parseList(list([entry({ crxId: ADGUARD_VPN, name: 'Other' }), entry({ crxId: BROWSEC, name: 'Other' }), entry({ name: 'Keep' })]))
  assert.deepEqual(shown.map(item => item.name), ['Keep' + SUFFIX])
  assert.equal(parseDetail(JSON.stringify({ crxId: ADGUARD_VPN, name: 'AdGuard VPN' }), ADGUARD_VPN), undefined)
})

test('a future item whose name or summary mentions VPN, 代理, 翻墙 or 科学上网 is dropped, VPN in any case', async () => {
  const { parseList } = await load('StoreCatalog')
  const blockedNames = ['Free vpn for you', 'Super VPN Pro', 'vPn', '代理工具', '翻墙助手', '科学上网插件']
  const blocked = blockedNames.map((name, index) => entry({ crxId: idFor(100 + index), name: name }))
    .concat([entry({ crxId: idFor(200), name: 'Quiet', shortDescription: '一键设置代理' }),
      entry({ crxId: idFor(201), name: 'Quiet', shortDescription: '一键科学上网' })])
  assert.deepEqual(parseList(list(blocked)), [])
  // 只看名称和简介；描述里出现也不影响
  const kept = parseList(list([entry({ crxId: idFor(202), name: 'Reader', shortDescription: 'Reads pages', description: 'not a vpn' })]))
  assert.deepEqual(kept.map(item => item.name), ['Reader' + SUFFIX])
})

test('a cache that still holds VPN extensions does not show them', async () => {
  const { catalogFrom } = await load('StoreCatalog')
  const cachedItem = (id, name) => ({ id: id, name: name, developer: '', version: '', summary: '', description: '', iconUri: '' })
  const items = await catalogFrom({
    fetchPage: async () => undefined,
    readCache: () => JSON.stringify([cachedItem(ADGUARD_VPN, 'AdGuard VPN'), cachedItem(BROWSEC, 'Browsec'), cachedItem(idFor(3), 'Reader'), cachedItem(idFor(4), '免费 VPN')]),
    writeCache: () => {}
  })
  assert.deepEqual(items.map(item => item.name), ['Reader' + SUFFIX])
})

test('the built-in fallback has no VPN or proxy extensions', async () => {
  const { fallbackItems } = await load('StoreCatalog')
  const built = fallbackItems()
  assert.ok(!built.some(item => item.id === ADGUARD_VPN || item.id === BROWSEC))
  assert.ok(!built.some(item => /vpn|代理|翻墙|科学上网/i.test(item.name)))
})

test('the mark can be shown apart from a name that is cut off', async () => {
  const { storeMark, unmarked, STORE_MARK } = await load('StoreCatalog')
  const long = 'Global Speed: 视频速度控制'
  assert.deepEqual([unmarked(long + SUFFIX), storeMark(long + SUFFIX)], [long, STORE_MARK])
  assert.deepEqual([unmarked(long), storeMark(long)], [long, ''])
  // 只认结尾的标记
  assert.deepEqual([unmarked(SUFFIX + long), storeMark(SUFFIX + long)], [SUFFIX + long, ''])
})

test('the recommended list cuts the name, never the mark', () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /title: unmarked\(item\.name\), titleMark: storeMark\(item\.name\)/)
  const row = source('components/VaultRow.ets')
  assert.match(row, /Text\(this\.title\)\.flexShrink\(1\)[\s\S]{0,200}TextOverflow\.Ellipsis/)
  assert.match(row, /Text\(this\.titleMark\)\.flexShrink\(0\)/)
})

test('Dark Reader is not recommended: the browser adapts pages to dark itself', async () => {
  const DARK_READER = 'ifoakfbpdcdoeenechcleahebpibofpc'
  const { parseList, parseDetail, fallbackItems } = await load('StoreCatalog')
  const shown = parseList(list([entry({ crxId: DARK_READER, name: 'Dark Reader' }), entry({ name: 'Keep' })]))
  assert.deepEqual(shown.map(item => item.name), ['Keep' + SUFFIX])
  assert.equal(parseDetail(JSON.stringify({ crxId: DARK_READER, name: 'Dark Reader' }), DARK_READER), undefined)
  assert.ok(!fallbackItems().some(item => item.id === DARK_READER))
})
