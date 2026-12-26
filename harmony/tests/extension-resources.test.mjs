import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(
  readFileSync(new URL(`../entry/src/main/ets/model/extensions/${name}.ets`, import.meta.url), 'utf8'))))
const load = () => loadFile('Resources')

const A = 'a'.repeat(32)
const B = 'bp'.repeat(16)
const at = (path, id = A) => `starreach-extension://${id}/${path}`
const TOKEN = 'starreach-module'

const manifest = extra => JSON.stringify({ manifest_version: 3, ...extra })
const exposing = (resources, matches) => manifest({ web_accessible_resources: [{ resources, matches }] })
const SHARED = exposing(['main.js', 'locales/*.json'], ['https://*.example.com/*'])
const PAGE = 'https://www.example.com/a/b?c#d'

const ask = extra => ({ url: at('main.js'), frameUrl: PAGE, kind: 'other', expected: false, opening: '', fetchSite: 'same-origin', ...extra })
const access = async (extra, text = SHARED) => {
  const { parseExtensionUrl, resourceAccess } = await load()
  const asked = ask(extra)
  return resourceAccess(parseExtensionUrl(asked.url), asked, text)
}

test('an extension address gives its id and decoded path', async () => {
  const { parseExtensionUrl } = await load()
  assert.deepEqual(parseExtensionUrl(at('main.js')), { id: A, path: 'main.js', token: '', part: '', run: 1 })
  assert.deepEqual(parseExtensionUrl(at('a%20b/%E4%B8%AD.js?x=1#y')), { id: A, path: 'a b/中.js', token: '', part: '', run: 1 })
})

test('addresses that leave the package are refused', async () => {
  const { parseExtensionUrl } = await load()
  for (const path of ['', '/', '../x', 'a/../../x', '%2e%2e/x', 'a/%2E%2e/x', '%2e%2e%2fx', '..%2f' + B + '/x', 'a%2f..%2fx',
    '%252e%252e/x', 'a%5c..%5cx', 'a\\x', '/etc/passwd', '%2fetc/passwd', 'a//b', 'a/', './a', '%00', 'a%00.js',
    'a%3Fb', 'a%23b', '%', '%ff', 'x'.repeat(256)]) {
    assert.equal(parseExtensionUrl(at(path)), undefined, path)
  }
})

test('only a plain extension address is accepted', async () => {
  const { parseExtensionUrl } = await load()
  for (const url of ['', `https://${A}/x`, `chrome-extension://${A}/x`, `starreach-extension://${A}`,
    `starreach-extension://${A}:1/x`, `starreach-extension://u@${A}/x`, `starreach-extension://${A}a/x`,
    `starreach-extension://.staging/x`, `starreach-extension://${A}.old/x`, ` ${at('x')}`, `blob:${at('x')}`,
    `starreach-extension:///${A}/x`, `starreach-extension://${A.toUpperCase()}/x`]) {
    assert.equal(parseExtensionUrl(url), undefined, url)
  }
})

test('paths follow the same rule as the installer', async () => {
  const { parseExtensionUrl } = await load()
  const { isPackagePath } = await loadFile('InstallFlow')
  for (const path of ['a', 'a/b.js', '.a', 'a..b', '...', '..', '.', 'a/..', 'a//b', '/a', 'a/', 'a\\b', 'a%b', 'a?b',
    'a#b', 'a\0b', '中 文.js', '']) {
    assert.equal(parseExtensionUrl(at(encodeURIComponent(path))) !== undefined, isPackagePath(path), path)
  }
})

test('extensionUrl and parseExtensionUrl agree on awkward names', async () => {
  const { extensionUrl, parseExtensionUrl } = await load()
  assert.equal(extensionUrl(A, 'a b/中&=+.js'), at('a%20b/%E4%B8%AD%26%3D%2B.js'))
  assert.equal(parseExtensionUrl(extensionUrl(A, 'a b/中&=+.js')).path, 'a b/中&=+.js')
})

test('only installed and enabled extensions are served', async () => {
  const { isServed } = await load()
  const list = [{ id: A, enabled: true, incognito: false }, { id: B, enabled: false, incognito: true }]
  assert.equal(isServed(list, A, false), true)
  assert.equal(isServed(list, B, false), false)
  assert.equal(isServed(list, B, true), false)
  assert.equal(isServed(list, 'c'.repeat(32), false), false)
})

test('incognito needs the incognito switch', async () => {
  const { isServed } = await load()
  assert.equal(isServed([{ id: A, enabled: true, incognito: false }], A, true), false)
  assert.equal(isServed([{ id: A, enabled: true, incognito: true }], A, true), true)
})

test('a web page needs both a matching resource and a matching site', async () => {
  const { webAccessible } = await load()
  assert.equal(webAccessible(SHARED, 'main.js', PAGE), true)
  assert.equal(webAccessible(SHARED, 'locales/a/zh.json', 'http://example.com/'), false)
  assert.equal(webAccessible(SHARED, 'locales/a/zh.json', 'https://example.com'), true)
  assert.equal(webAccessible(SHARED, 'background.js', PAGE), false)
  assert.equal(webAccessible(SHARED, 'xmain.js', PAGE), false)
  assert.equal(webAccessible(SHARED, 'MAIN.js', PAGE), false)
  assert.equal(webAccessible(SHARED, 'main.js', 'https://badexample.com/'), false)
  assert.equal(webAccessible(SHARED, 'main.js', 'https://example.com.evil.net/'), false)
  assert.equal(webAccessible(SHARED, 'main.js', 'https://www.example.com@evil.net/'), false)
})

test('a resource and a site from different entries do not combine', async () => {
  const { webAccessible } = await load()
  const text = manifest({ web_accessible_resources: [
    { resources: ['a.js'], matches: ['https://a.com/*'] }, { resources: ['b.js'], matches: ['https://b.com/*'] }] })
  assert.equal(webAccessible(text, 'a.js', 'https://a.com/'), true)
  assert.equal(webAccessible(text, 'a.js', 'https://b.com/'), false)
})

test('resource wildcards match any characters and nothing else is special', async () => {
  const { webAccessible } = await load()
  const allowed = (glob, path) => webAccessible(exposing([glob], ['<all_urls>']), path, PAGE)
  assert.equal(allowed('*', 'a/b.js'), true)
  assert.equal(allowed('/a.js', 'a.js'), true)
  assert.equal(allowed('a/*/c*.js', 'a/b/d/c1.js'), true)
  assert.equal(allowed('*.js', 'a.js.map'), false)
  assert.equal(allowed('a*a', 'a'), false)
  assert.equal(allowed('a.js', 'abjs'), false)
  assert.equal(allowed('a?js', 'a.js'), false)
  assert.equal(allowed('', 'a.js'), false)
})

test('site patterns compare scheme, host and port', async () => {
  const { webAccessible } = await load()
  const allowed = (pattern, page) => webAccessible(exposing(['a.js'], [pattern]), 'a.js', page)
  assert.equal(allowed('*://*/*', 'http://a.com/'), true)
  assert.equal(allowed('<all_urls>', 'https://a.com/'), true)
  assert.equal(allowed('https://*/*', 'http://a.com/'), false)
  assert.equal(allowed('https://A.com/*', 'https://a.com:444/'), true)
  assert.equal(allowed('https://a.com:444/*', 'https://a.com:444/'), true)
  assert.equal(allowed('https://a.com:444/*', 'https://a.com/'), false)
  assert.equal(allowed('https://a.com:443/*', 'https://a.com/'), true)
  assert.equal(allowed('https://a.*/*', 'https://a.com/'), false)
  assert.equal(allowed('https://a.com/private/*', 'https://a.com/private/'), false)
})

test('pages without a web address get nothing', async () => {
  const { webAccessible } = await load()
  const text = exposing(['*'], ['<all_urls>', 'file:///*', '*://*/*'])
  for (const page of ['', 'about:blank', 'about:srcdoc', 'data:text/html,x', 'file:///a.html', 'null',
    'blob:https://a.com/1', 'https://', 'https:\\\\a.com', at('x', B)]) {
    assert.equal(webAccessible(text, 'a.js', page), false, page)
  }
})

test('malformed manifests expose nothing', async () => {
  const { webAccessible } = await load()
  for (const text of ['', '{', 'null', '[]', manifest({}), manifest({ web_accessible_resources: ['main.js'] }),
    manifest({ web_accessible_resources: { resources: ['*'], matches: ['<all_urls>'] } }),
    manifest({ web_accessible_resources: [null, { resources: '*', matches: ['<all_urls>'] },
      { resources: ['*'] }, { resources: ['*'], extension_ids: ['*'] }, { resources: [1], matches: [null] }] })]) {
    assert.equal(webAccessible(text, 'main.js', PAGE), false, text)
  }
})

test('a page script gets web accessible files only', async () => {
  assert.equal(await access({}), 'page')
  assert.equal(await access({ url: at('popup.html') }), '')
  assert.equal(await access({ frameUrl: 'https://other.net/' }), '')
})

test('an extension page gets every file of its own extension', async () => {
  assert.equal(await access({ url: at('secret.js'), frameUrl: at('popup.html?x#y') }), 'extension')
  assert.equal(await access({ url: at('secret.js'), frameUrl: at('popup.html', B) }), '')
  assert.equal(await access({ url: at('main.js'), frameUrl: at('popup.html', B) }), '')
})

test('an unknown requester gets nothing', async () => {
  for (const frameUrl of ['', 'about:blank', 'about:srcdoc', `blob:${at('x')}`, `starreach-extension://${A}.evil/x`]) {
    assert.equal(await access({ frameUrl }), '', frameUrl)
  }
})

test('the first files of a page the app is opening are served although the frame address is still empty', async () => {
  const early = { url: at('secret.js'), frameUrl: '', opening: A }
  assert.equal(await access({ ...early, kind: 'script' }), 'extension')
  assert.equal(await access({ ...early, kind: 'other' }), 'extension')
})

test('an empty frame address is refused unless every sign points to the page being opened', async () => {
  const early = { url: at('main.js'), frameUrl: '', opening: A, kind: 'script' }
  assert.equal(await access(early), 'extension')
  // 没有正在打开的页面，或打开的是别的扩展
  assert.equal(await access({ ...early, opening: '' }), '')
  assert.equal(await access({ ...early, opening: B }), '')
  // 网页的请求也会没有框架地址，模拟器上它带的是 cross-site
  for (const fetchSite of ['', 'cross-site', 'same-site', 'none', 'Same-Origin', 'same-origin, same-origin']) {
    assert.equal(await access({ ...early, fetchSite }), '', fetchSite)
  }
  for (const kind of ['main', 'sub']) assert.equal(await access({ ...early, kind }), '', kind)
  // 有地址时只看地址
  for (const frameUrl of [PAGE.replace('www.example.com', 'other.net'), 'about:blank', 'about:srcdoc', at('x.html', B)]) {
    assert.equal(await access({ ...early, frameUrl }), '', frameUrl)
  }
})

test('a page counts as being opened from its request until the browser shows it', async () => {
  const { ExpectedPage } = await load()
  const page = new ExpectedPage()
  const open = () => { page.expect(at('popup.html')); return page.take(at('popup.html')) }
  assert.equal(page.opening, '')
  page.expect(at('popup.html'))
  assert.equal(page.opening, '')
  assert.equal(page.take(at('popup.html')), true)
  assert.equal(page.opening, A)
  page.committed()
  assert.equal(page.opening, '')
  for (const end of [() => page.cancel(), () => page.take(at('popup.html')), () => page.expect(at('a.html', B)), () => page.expect('https://a.test/')]) {
    open()
    assert.equal(page.opening, A)
    end()
    assert.equal(page.opening, '')
  }
  page.expect(at('popup.html'))
  page.take(at('other.html'))
  assert.equal(page.opening, '')
})

test('extension pages open in the main frame only when the app started it', async () => {
  const main = { url: at('popup.html'), kind: 'main' }
  for (const frameUrl of ['', 'about:blank', at('popup.html'), at('options.html'), PAGE]) {
    assert.equal(await access({ ...main, frameUrl, expected: true }), 'extension', frameUrl)
    assert.equal(await access({ ...main, frameUrl }), '', frameUrl)
  }
  assert.equal(await access({ ...main, url: at('main.js') }), 'page')
})

test('a frame address is never proof for a frame navigation', async () => {
  const sub = { url: at('options.html'), kind: 'sub' }
  for (const frameUrl of ['', PAGE, at('embed.html'), at('options.html'), at('offscreen.html')]) {
    assert.equal(await access({ ...sub, frameUrl }), '', frameUrl)
    assert.equal(await access({ ...sub, frameUrl, expected: true }), '', frameUrl)
  }
  assert.equal(await access({ ...sub, url: at('main.js') }), 'page')
})

test('an expected page is accepted once and only for its own address', async () => {
  const { ExpectedPage } = await load()
  const page = new ExpectedPage()
  assert.equal(page.take(at('popup.html')), false)
  assert.equal(page.expect(at('popup.html?a=1#top')), true)
  assert.equal(page.take(at('popup.html?a=1')), true)
  assert.equal(page.take(at('popup.html?a=1')), false)
})

test('another navigation or a cancel ends the expectation', async () => {
  const { ExpectedPage } = await load()
  const page = new ExpectedPage()
  page.expect(at('popup.html'))
  assert.equal(page.take(at('options.html')), false)
  assert.equal(page.take(at('popup.html')), false)
  page.expect(at('popup.html'))
  page.cancel()
  assert.equal(page.take(at('popup.html')), false)
  page.expect(at('popup.html'))
  assert.equal(page.expect('https://a.com/'), false)
  assert.equal(page.take(at('popup.html')), false)
  assert.equal(page.take('https://a.com/'), false)
})

test('requests are classified by resource type only', async () => {
  const { requestKind } = await load()
  const kinds = { 0: 'main', 19: 'main', 1: 'sub', 7: 'sub', 20: 'sub', 3: 'script', 2: 'other', 9: 'other', 13: 'other' }
  for (const [type, kind] of Object.entries(kinds)) {
    assert.equal(requestKind(Number(type)), kind, type)
  }
  // 认不出的类型按限制最严的处理
  assert.equal(requestKind(21), 'sub')
  assert.equal(requestKind(-1), 'sub')
  const platform = readFileSync(
    new URL('../entry/src/main/ets/model/extensions/SchemePlatform.ets', import.meta.url), 'utf8')
  assert.doesNotMatch(platform, /isMainFrame\(/)
})

test('a one-time address is refused for anything but a script', async () => {
  const url = at(`main.js?${TOKEN}=token-000000000001`)
  assert.equal(await access({ url, kind: 'script' }), 'page')
  for (const kind of ['other', 'sub', 'main']) {
    assert.equal(await access({ url, kind }), '', kind)
    assert.equal(await access({ url, kind, frameUrl: at('popup.html'), expected: true }), '', kind)
  }
})

test('subdomain wildcards never match IP addresses', async () => {
  const { webAccessible } = await load()
  const allowed = (pattern, page) => webAccessible(exposing(['a.js'], [pattern]), 'a.js', page)
  assert.equal(allowed('http://*.0.0.1/*', 'http://127.0.0.1/'), false)
  assert.equal(allowed('http://*.127.0.0.1/*', 'http://127.0.0.1/'), false)
  assert.equal(allowed('http://127.0.0.1/*', 'http://127.0.0.1:8080/'), true)
  assert.equal(allowed('http://[::1]/*', 'http://[::1]/'), true)
  assert.equal(allowed('http://*/*', 'http://127.0.0.1/'), true)
  assert.equal(allowed('<all_urls>', 'http://[::1]/'), true)
})

test('an oversized resource declaration exposes nothing', async () => {
  const { webAccessible } = await load()
  const declared = count => manifest({ web_accessible_resources: [
    { resources: ['a.js'], matches: ['<all_urls>'] },
    { resources: Array(count - 3).fill('b.js'), matches: ['<all_urls>'] }] })
  assert.equal(webAccessible(declared(1000), 'a.js', PAGE), true)
  assert.equal(webAccessible(declared(1001), 'a.js', PAGE), false)
})

test('names that cannot be encoded give no address', async () => {
  const { extensionUrl, ModuleUrls } = await load()
  assert.equal(extensionUrl(A, '\ud800.js'), '')
  assert.equal(new ModuleUrls(counter()).issue(A, '\ud800.js'), '')
})

test('content types cover what extensions ship', async () => {
  const { contentType } = await load()
  const types = { 'a.js': 'text/javascript', 'a.mjs': 'text/javascript', 'a/B.HTML': 'text/html', 'a.css': 'text/css',
    'a.json': 'application/json', 'a.wasm': 'application/wasm', 'a.svg': 'image/svg+xml', 'a.png': 'image/png',
    'a.woff2': 'font/woff2', 'a.js/ReadMe': 'application/octet-stream', 'js': 'application/octet-stream',
    'a.constructor': 'application/octet-stream' }
  for (const [path, type] of Object.entries(types)) {
    assert.equal(contentType(path), type, path)
  }
})

test('the extension page policy always keeps the strict minimum', async () => {
  const { extensionPageCsp } = await load()
  const minimum = "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'"
  const standard = "script-src 'self'; object-src 'self'"
  const policy = value => extensionPageCsp(manifest({ content_security_policy: value }))
  assert.equal(extensionPageCsp(manifest({})), standard)
  assert.equal(extensionPageCsp('{'), standard)
  assert.equal(policy("script-src 'self'"), standard)
  assert.equal(policy({ extension_pages: 1 }), standard)
  assert.equal(policy({ extension_pages: ' ' }), standard)
  assert.equal(policy({ extension_pages: "script-src *\r\nX: y" }), standard)
  assert.equal(policy({ extension_pages: "default-src 'self'" }), `default-src 'self', ${minimum}`)
  assert.equal(policy({ extension_pages: "script-src * 'unsafe-inline'" }), `script-src * 'unsafe-inline', ${minimum}`)
})

const counter = () => {
  let count = 0
  return () => 'token-' + String(++count).padStart(12, '0')
}

const PART = 'starreach-part'

test('a one-time module address works once, and lets its two parts be loaded once each', async () => {
  const { ModuleUrls, moduleParts, parseExtensionUrl } = await load()
  const modules = new ModuleUrls(counter())
  const url = modules.issue(A, 'a b/main.js')
  assert.equal(url, at(`a%20b/main.js?${TOKEN}=token-000000000001`))
  const parsed = parseExtensionUrl(url)
  assert.deepEqual(parsed, { id: A, path: 'a b/main.js', token: 'token-000000000001', part: '', run: 1 })
  const { opening, body } = moduleParts(parsed)
  assert.equal(opening, url + `&${PART}=open`)
  // 正文的地址每次都一样，编译结果才能重复使用
  assert.equal(body, at(`a%20b/main.js?${PART}=body`))
  const [first, second] = [opening, body].map(parseExtensionUrl)
  assert.deepEqual([first.token, first.part, second.token, second.part], ['token-000000000001', 'open', '', 'body'])
  assert.deepEqual([modules.consume(first), modules.consume(second)], [false, false])
  assert.equal(modules.consume(parsed), true)
  assert.equal(modules.consume(parsed), false)
  assert.deepEqual([modules.consume(first), modules.consume(second)], [true, true])
  assert.deepEqual([modules.consume(first), modules.consume(second)], [false, false])
})

test('a script that runs again in the same window gets other addresses for its modules', async () => {
  const { ModuleUrls, moduleParts, parseExtensionUrl } = await load()
  const modules = new ModuleUrls(counter())
  const url = modules.issue(A, 'main.js') + '&starreach-run=2'
  const parsed = parseExtensionUrl(url)
  assert.equal(parsed.run, 2)
  const { opening, body } = moduleParts(parsed)
  assert.deepEqual([opening, body], [`${url}&${PART}=open`, at(`main.js?starreach-run=2&${PART}=body`)])
  assert.deepEqual([opening, body].map(address => parseExtensionUrl(address).run), [2, 2])
  assert.deepEqual([url, opening, body].map(address => modules.consume(parseExtensionUrl(address))), [true, true, true])
  for (const run of ['', '=', '=1', '=0', '=02', '=101', '=x', '=2&starreach-run=3']) {
    assert.equal(parseExtensionUrl(at(`main.js?${PART}=body&starreach-run${run}`)), undefined, run)
  }
  assert.equal(parseExtensionUrl(at('main.js?starreach-run=2')), undefined)
})

test('module parts that do not fit together are refused', async () => {
  const { parseExtensionUrl } = await load()
  for (const query of [PART, `${PART}=`, `${PART}=x`, `${PART}=open`, `${PART}=body&${PART}=body`, `${TOKEN}=token-000000000001&${PART}=body`]) {
    assert.equal(parseExtensionUrl(at('main.js?' + query)), undefined, query)
  }
})

test('the parts of a module are loaded only as scripts', async () => {
  const { resourceAccess, parseExtensionUrl } = await load()
  const text = JSON.stringify({ web_accessible_resources: [{ resources: ['m.js'], matches: ['<all_urls>'] }] })
  const url = parseExtensionUrl(at(`m.js?${PART}=body`))
  const request = kind => ({ frameUrl: 'https://page.test/', kind, expected: false, opening: '', fetchSite: 'cross-site' })
  assert.equal(resourceAccess(url, request('script'), text), 'page')
  assert.equal(resourceAccess(url, request('other'), text), '')
})

test('a one-time address is bound to its extension and file', async () => {
  const { ModuleUrls, parseExtensionUrl } = await load()
  const modules = new ModuleUrls(counter())
  const parsed = parseExtensionUrl(modules.issue(A, 'main.js'))
  assert.equal(modules.consume({ ...parsed, id: B }), false)
  assert.equal(modules.consume({ ...parsed, path: 'other.js' }), false)
  assert.equal(modules.consume({ ...parsed, token: 'token-000000000009' }), false)
  assert.equal(new ModuleUrls(counter()).consume(parsed), false)
  assert.equal(modules.consume(parsed), true)
})

test('a malformed module marker never falls back to the plain file', async () => {
  const { ModuleUrls, parseExtensionUrl } = await load()
  for (const query of [TOKEN, `${TOKEN}=`, `${TOKEN}=%41`, `x=1&${TOKEN}=a`, `${TOKEN}=a&${TOKEN}=b`]) {
    const parsed = parseExtensionUrl(at('main.js?' + query))
    assert.ok(parsed === undefined || parsed.token !== '', query)
    if (parsed !== undefined) {
      assert.equal(new ModuleUrls(counter()).consume(parsed), false)
    }
  }
})

test('module addresses are issued only for scripts inside the package', async () => {
  const { ModuleUrls } = await load()
  const modules = new ModuleUrls(counter())
  for (const [id, path] of [[A, '../x.js'], [A, 'a.html'], [A, ''], ['x', 'a.js']]) {
    assert.equal(modules.issue(id, path), '', path)
  }
})

test('unused module addresses do not pile up', async () => {
  const { ModuleUrls, parseExtensionUrl } = await load()
  const modules = new ModuleUrls(counter())
  const urls = Array.from({ length: 300 }, () => parseExtensionUrl(modules.issue(A, 'main.js')))
  assert.equal(modules.consume(urls[0]), false)
  assert.equal(modules.consume(urls[299]), true)
  assert.equal(urls.filter(url => modules.consume(url)).length, 255)
})

test('the scheme is registered for debug builds before any page is loaded', () => {
  const ability = readFileSync(new URL('../entry/src/main/ets/entryability/EntryAbility.ets', import.meta.url), 'utf8')
  assert.match(ability, /onCreate\(want: Want\): void \{\s*if \(BuildProfile\.DEBUG\) \{\s*registerExtensionScheme\(\);\s*\}/)
  assert.equal(ability.match(/registerExtensionScheme\(/g).length, 1)
})

test('a one-time address remembers the page that asked for it, without being used up', async () => {
  const { ModuleUrls, parseExtensionUrl } = await load()
  const modules = new ModuleUrls(counter())
  const url = parseExtensionUrl(modules.issue(A, 'm.js', 'https://page.test/'))
  assert.equal(modules.pageOf(url), 'https://page.test/')
  assert.equal(modules.pageOf({ ...url, path: 'other.js' }), '')
  assert.equal(modules.pageOf({ ...url, token: '' }), '')
  assert.equal(modules.consume(url), true)
  // 正文没有随机数，用正在等它的那个网页
  const opening = { ...url, part: 'open' }, body = { ...url, token: '', part: 'body' }
  assert.deepEqual([modules.pageOf(opening), modules.pageOf(body)], ['https://page.test/', 'https://page.test/'])
  assert.deepEqual([modules.consume(opening), modules.consume(body)], [true, true])
  assert.deepEqual([modules.pageOf(url), modules.pageOf(opening), modules.pageOf(body)], ['', '', ''])
})

test('scripts that pages may load are found among the packaged files', async () => {
  const { accessibleScripts } = await load()
  const text = JSON.stringify({ web_accessible_resources: [{ resources: ['/a/*', 'b.js', 'c.css'], matches: ['<all_urls>'] }] })
  assert.deepEqual(accessibleScripts(text, ['a/x.js', 'a/y.png', 'a/z/w.mjs', 'b.js', 'c.css', 'd.js']), ['a/x.js', 'a/z/w.mjs', 'b.js'])
  assert.deepEqual(accessibleScripts('{}', ['b.js']), [])
})

test('module addresses accept only the parameters the app writes', async () => {
  const { parseExtensionUrl } = await load()
  const token = 'starreach-module=' + 'x'.repeat(16), number = 'starreach-file=' + 'y'.repeat(16)
  for (const query of [token, token + '&starreach-run=2', token + '&starreach-part=open&' + number, 'starreach-run=2&starreach-part=body&' + number]) {
    assert.notEqual(parseExtensionUrl(at('a.js?' + query)), undefined, query)
  }
  // 每换一个参数就是一个新地址，浏览器会另留一份编译结果
  for (const query of [token + '&v=1', 'v=1&' + token, 'starreach-part=body&1', 'starreach-part=body&', '&starreach-part=body', token + '&starreach-file2=1']) {
    assert.equal(parseExtensionUrl(at('a.js?' + query)), undefined, query)
  }
  assert.notEqual(parseExtensionUrl(at('a.js?v=1&' + number)), undefined)
})

test('the origin of a page is written like the Origin header', async () => {
  const { siteOrigin } = await load()
  for (const [url, origin] of [['https://A.com/x?y#z', 'https://a.com'], ['https://a.com:443/', 'https://a.com'], ['http://a.com:8080/', 'http://a.com:8080'],
    ['http://[::1]:80/', 'http://[::1]'], ['about:blank', ''], ['null', ''], ['', ''], [at('a.html'), '']]) assert.equal(siteOrigin(url), origin, url)
})

test('requests from websites that can only be refused are recognised without waiting', async () => {
  const { isHopeless, parseExtensionUrl } = await load()
  const manifest = JSON.stringify({ web_accessible_resources: [{ resources: ['open/*'], matches: ['https://a.com/*'] }] })
  const ask = (path, more = {}, text = manifest) =>
    isHopeless(parseExtensionUrl(at(path)), { method: 'GET', origin: 'https://a.com', site: 'cross-site', destination: 'empty', ...more }, text)
  assert.equal(ask('open/a.js'), false)
  assert.equal(ask('bg.js'), true)
  assert.equal(ask('open/a.js', { origin: 'https://b.com' }), true)
  assert.equal(ask('open/a.js', { method: 'POST' }), true)
  assert.equal(isHopeless(undefined, { method: 'GET', origin: '', site: 'cross-site', destination: 'image' }, manifest), true)
  // 不能确定的都照常检查：扩展自己的页面、没有来源、还没读到清单、打开页面
  assert.equal(ask('bg.js', { site: 'same-origin' }), false)
  assert.equal(ask('bg.js', { site: '' }), false)
  assert.equal(ask('bg.js', { origin: 'null' }), false)
  assert.equal(isHopeless(parseExtensionUrl(at('bg.js')), { method: 'GET', origin: 'https://a.com', site: 'cross-site', destination: 'empty' }, undefined), false)
  for (const destination of ['document', 'iframe', 'embed', '']) assert.equal(ask('bg.js', { destination }), false, destination)
})
