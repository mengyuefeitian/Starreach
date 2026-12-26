import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'
import vm from 'node:vm'

const main = new URL('../entry/src/main/', import.meta.url)
const source = name => readFileSync(new URL(`ets/model/extensions/${name}.ets`, main), 'utf8')
const loadFile = async name => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source(name))))
const { matchesPattern } = await loadFile('MatchPattern')
const policy = await loadFile('ProxyPolicy')
const headerRules = await loadFile('HeaderRules')
const { ProxyFetch } = await loadFile('ProxyFetch')

const A = 'amkbmndfnliijdhojkpoglbnaaahippg'
const ALL = ['<all_urls>']
const PUBLIC = '93.184.216.34'
const settle = async () => { for (let i = 0; i < 10; i++) await new Promise(resolve => setImmediate(resolve)) }
const problem = (url, hosts = ALL) => policy.proxyProblem(url, hosts, matchesPattern)

test('the pure files have no runtime imports', () => {
  for (const name of ['ProxyPolicy', 'HeaderRules', 'ProxyFetch']) assert.doesNotMatch(source(name), /^import (?!type )/m)
})

// ---- 地址 ----

test('this device, private networks and special ranges are private, public addresses are not', () => {
  for (const ip of ['0.0.0.0', '0.1.2.3', '10.0.0.1', '100.64.0.1', '100.127.255.255', '127.0.0.1', '127.9.9.9', '169.254.169.254',
    '172.16.0.1', '172.31.255.255', '192.0.0.1', '192.168.1.1', '224.0.0.251', '239.1.1.1', '240.0.0.1', '255.255.255.255',
    '2130706433', '0x7f000001', '0x7f.1', '0177.0.0.1', '127.1', '3232235777', '10.1', '127.0.0.1.',
    '::', '::1', '[::1]', '0:0:0:0:0:0:0:1', 'fc00::1', 'fd12:3456::1', 'fe80::1', 'fe80::1%wlan0', 'fec0::1', 'ff02::fb',
    '::ffff:127.0.0.1', '::ffff:7f00:1', '::ffff:c0a8:101', '::127.0.0.1', '64:ff9b::7f00:1', '64:ff9b::192.168.1.1', '64:ff9b:1::1',
    '2002:7f00:1::', '2002:c0a8:101::1', '2001:0:1::1',
    // 段里多余的 0 有的程序当八进制，有的当十进制，不猜
    '::ffff:0127.0.0.1', '::ffff:010.0.0.1', '::ffff:0172.16.0.1', '::ffff:08.8.8.8', '::ffff:8.8.8.010', '64:ff9b::010.0.0.1', '::ffff:8.8.8.1000',
    // 只有 2000::/3 是分配给公网的
    '::8.8.8.8', '100::1', '1fff::1', '4000::1', '5f00::1', '64:ff9b::1:808:808',
    // 认不出的一律当作内网
    '', 'example.com', '1.2.3.4.5', '256.1.1.1', '1.2.3.256', '08.1.1.1', '4294967296', ':::', '1::2::3', '12345::', '1:2:3:4:5:6:7', '::1.2.3']) {
    assert.equal(policy.privateAddress(ip), true, ip)
  }
  // 198.18.0.0/15 是不少 VPN 应用给所有域名返回的虚拟地址，不能拦
  for (const ip of [PUBLIC, '8.8.8.8', '100.63.255.255', '100.128.0.1', '172.15.0.1', '172.32.0.1', '192.0.1.1', '192.169.0.1', '198.18.0.5',
    '223.255.255.255', '134744072', '2606:4700::6810:1', '::ffff:8.8.8.8', '64:ff9b::8.8.8.8', '2002:808:808::1', '2400:3200::1']) {
    assert.equal(policy.privateAddress(ip), false, ip)
  }
})

test('only http and https addresses without a user name are accepted', () => {
  for (const url of ['https://a.com', 'http://a.com:8080/x?y#z', 'HTTPS://A.com/', 'https://a.com./x', 'https://8.8.8.8/', 'https://[2606:4700::1]/']) {
    assert.equal(problem(url), '', url)
  }
  for (const url of ['', 'a.com', '//a.com', 'file:///etc/hosts', 'ftp://a.com/', 'data:text/plain,x', 'ws://a.com/', `starreach-extension://${A}/a`,
    'https:a.com', 'https:/a.com', 'https:///a.com', 'https://', 'https://u@a.com/', 'https://u:p@a.com/', 'https://a.com\\@b.com/', 'https://a.com\\b',
    'https://a.com/\n', ' https://a.com/', 'https://a com/', 'https://a.com:99999/', 'https://a.com:x/', 'https://a..com/', 'https://例子.com/',
    'https://%31%32%37.0.0.1/', 'https://1.2.3.4.5/', 'https://1.2.3.999/', 'https://[1::2::3]/', 'https://[::1%25eth0]/']) {
    assert.equal(problem(url), 'scheme', JSON.stringify(url))
  }
})

test('this device and the local network are refused in every way of writing them', () => {
  for (const host of ['localhost', 'LOCALHOST', 'localhost.', 'a.localhost', 'a.localhost.', '127.0.0.1', '127.1', '2130706433', '0x7f000001', '0x7F.0.0.1',
    '0177.0.0.01', '192.168.1.1', '0xc0a80101', '[::1]', '[::ffff:127.0.0.1]', '[::ffff:7f00:1]', '[fe80::1]', '10.0.0.1.', '0', '0.0.0.0']) {
    assert.equal(problem(`http://${host}/`), 'private', host)
    assert.equal(problem(`https://${host}:8443/a`), 'private', host)
  }
  assert.equal(problem('http://localhost.example.com/'), '')
})

test('the address that is sent is the one that was checked', () => {
  for (const host of ['[::ffff:0127.0.0.1]', '[::ffff:010.0.0.1]', '[::ffff:0172.16.0.1]', '[::ffff:0x7f.0.0.1]', '[::ffff:127.1]']) {
    assert.equal(problem(`http://${host}/`), 'scheme', host)
    assert.equal(policy.proxyTarget(`http://${host}/`), undefined, host)
  }
  for (const [host, sent] of [['[::FFFF:8.8.8.8]', '[::ffff:808:808]'], ['[2606:4700:0:0:0:0:0:0001]', '[2606:4700::1]'], ['[2606:0:0:1:0:0:0:1]', '[2606:0:0:1::1]'],
    ['[2606:0:1:1:1:1:1:1]', '[2606:0:1:1:1:1:1:1]'], ['[2606:4700::]', '[2606:4700::]'], ['[::]', '[::]'], ['010.8.8.8', '8.8.8.8']]) {
    const target = policy.proxyTarget(`http://${host}:8080/x`)
    assert.deepEqual([target.host, target.url], [sent, `http://${sent}:8080/x`], host)
  }
})

test('very long addresses and ports of other services are refused', () => {
  const long = length => 'https://a.com/'.padEnd(length, 'a')
  assert.equal(problem(long(65536)), '')
  assert.equal(problem(long(65537)), 'scheme')
  // Fetch 标准的 port blocking
  for (const port of [0, 22, 25, 53, 110, 143, 465, 587, 993, 2049, 5060, 6000, 6665, 6669, 10080]) assert.equal(problem(`http://a.com:${port}/`), 'scheme', port)
  for (const port of [80, 443, 3000, 8080, 8443, 11434]) assert.equal(problem(`http://a.com:${port}/`), '', port)
})

test('the installed host permissions decide by scheme, host and port, never by path', () => {
  const hosts = ['https://*.example.com/only/this', 'http://plain.test/*', 'https://port.test:8443/*', 'nonsense', 'https://nopath.test']
  for (const url of ['https://example.com/', 'https://a.example.com/other', 'http://plain.test/x', 'https://port.test:8443/']) assert.equal(problem(url, hosts), '', url)
  for (const url of ['http://example.com/', 'https://badexample.com/', 'https://example.com.evil.test/', 'https://plain.test/', 'https://port.test/',
    'https://port.test:8444/', 'https://nopath.test/', 'https://other.test/']) assert.equal(problem(url, hosts), 'permission', url)
  assert.equal(problem('https://a.com/', []), 'permission')
  // 只写了具体地址时，换一种写法访问同一地址也要按规范地址比较
  assert.equal(problem('http://134744072/', ['http://8.8.8.8/*']), '')
})

test('host permissions come from the manifest only, content script matches do not count', () => {
  const read = value => policy.hostPermissions(typeof value === 'string' ? value : JSON.stringify(value))
  assert.deepEqual(read({ host_permissions: ['https://a.com/*', 5, null], optional_host_permissions: ['<all_urls>'], permissions: ['https://b.com/*'],
    content_scripts: [{ matches: ['<all_urls>'] }] }), ['https://a.com/*'])
  assert.deepEqual(read('\uFEFF{"host_permissions":["<all_urls>"]}'), ALL)
  for (const bad of ['', '{', 'null', '[]', '{"host_permissions":"<all_urls>"}', '{"host_permissions":{"0":"<all_urls>"}}']) assert.deepEqual(read(bad), [])
})

test('redirect targets are resolved like a browser does', () => {
  const from = 'https://a.com:8443/dir/page?q=1#h'
  const cases = {
    'https://b.com/x': 'https://b.com/x', 'HTTP://b.com': 'HTTP://b.com', '//b.com/x': 'https://b.com/x', '/x?y': 'https://a.com:8443/x?y',
    'x': 'https://a.com:8443/dir/x', '?z': 'https://a.com:8443/dir/page?z', '': 'https://a.com:8443/dir/page?q=1', '#f': 'https://a.com:8443/dir/page?q=1',
    ' /x ': 'https://a.com:8443/x', '/a b/é': 'https://a.com:8443/a%20b/%C3%A9', '/%41': 'https://a.com:8443/%41'
  }
  for (const [location, wanted] of Object.entries(cases)) assert.equal(policy.resolveRedirect(from, location), wanted, location)
  assert.equal(policy.resolveRedirect('https://a.com', 'x'), 'https://a.com/x')
  // 解析结果都要重新检查，浏览器当成 // 的写法也不能变成同站地址
  assert.equal(problem(policy.resolveRedirect(from, '//127.0.0.1/')), 'private')
  for (const location of ['/\\127.0.0.1/', '\\\\127.0.0.1/', 'file:///etc/hosts', 'javascript:1', 'data:,x', 'http:127.0.0.1', '///127.0.0.1']) {
    assert.notEqual(problem(policy.resolveRedirect(from, location)), '', location)
  }
})

// ---- 改头规则 ----

const rule = (urlFilter, requestHeaders, more = {}, condition = {}) => ({
  id: 1, priority: 1, action: { type: 'modifyHeaders', requestHeaders },
  condition: { urlFilter, resourceTypes: ['xmlhttprequest'], domainType: 'thirdParty', initiatorDomains: ['cfhamdkdjgoelclgllcoikbckcfpaklj', A], ...condition }, ...more
})
const set = (header, value) => ({ header, operation: 'set', value })
const remove = header => ({ header, operation: 'remove' })
const parse = (...rules) => headerRules.parseHeaderRules(JSON.stringify(rules), A)
const list = object => Object.entries(object).map(([name, value]) => ({ name, value }))
const applied = (rules, url, headers) => Object.fromEntries(headerRules.applyHeaderRules(rules, url, list(headers)).map(h => [h.name, h.value]))

test('the rules of the acceptance extension set and remove its own request headers', () => {
  const rules = parse(
    rule('https://www2.deepl.com/jsonrpc*', [set('Referer', 'https://www.deepl.com/'), set('origin', 'https://www.deepl.com'), set('DNT', '1'), remove('cookie')]),
    rule('https://dict.youdao.com/jsonapi_s*', [remove('origin'), remove('referer')]))
  assert.equal(rules.length, 2)
  assert.deepEqual(applied(rules, 'https://www2.deepl.com/jsonrpc?x', { origin: 'chrome-extension://x', accept: '*/*' }),
    { accept: '*/*', referer: 'https://www.deepl.com/', origin: 'https://www.deepl.com', dnt: '1' })
  assert.deepEqual(applied(rules, 'https://dict.youdao.com/jsonapi_s?doctype=json', { origin: 'x', referer: 'y', a: 'b' }), { a: 'b' })
  assert.deepEqual(applied(rules, 'https://www.deepl.com/jsonrpc', { origin: 'x' }), { origin: 'x' })
  assert.deepEqual(applied([], 'https://a.com/', { a: 'b' }), { a: 'b' })
})

test('a rule cannot add cookies, change the host or touch the framing of the request', () => {
  const names = ['Cookie', 'cookie2', 'HOST', 'Content-Length', 'transfer-encoding', 'Connection', 'proxy-authorization', 'Accept-Encoding', 'upgrade', 'te',
    'bad name', '', 'x\r\ny']
  const rules = parse(rule('https://a.com/', [...names.map(name => set(name, 'x')), set('x-a', 'a\r\nCookie: b'), set('x-b', 5), set('dnt', '1')]),
    rule('https://a.com/', [remove('host'), remove('content-length')]))
  assert.deepEqual(applied(rules, 'https://a.com/', { 'content-type': 't' }), { 'content-type': 't', dnt: '1' })
})

test('rules for other extensions, other requests or with unknown conditions are left out', () => {
  const act = [set('dnt', '1')]
  assert.equal(parse(rule('a', act)).length, 1)
  assert.equal(parse(rule('a', act, {}, { initiatorDomains: undefined, resourceTypes: undefined, domainType: undefined })).length, 1)
  for (const condition of [{ initiatorDomains: ['cfhamdkdjgoelclgllcoikbckcfpaklj'] }, { initiatorDomains: [] }, { excludedInitiatorDomains: [A] },
    { resourceTypes: ['image'] }, { resourceTypes: undefined, excludedResourceTypes: ['xmlhttprequest'] }, { domainType: 'firstParty' },
    { regexFilter: '.*' }, { requestDomains: ['a.com'] }, { requestMethods: ['post'] }, { tabIds: [1] }, { urlFilter: 5 }, { urlFilter: '' }]) {
    assert.equal(parse(rule('a', act, {}, condition)).length, 0, JSON.stringify(condition))
  }
  for (const type of ['block', 'allow', 'redirect']) assert.equal(parse(rule('a', act, { action: { type, requestHeaders: act } })).length, 0)
  assert.equal(parse(rule('a', [{ header: 'dnt', operation: 'append', value: '1' }])).length, 0)
  for (const text of ['', '{', '{}', 'null', '[null,5,[],{}]']) assert.deepEqual(headerRules.parseHeaderRules(text, A), [])
})

test('address filters follow the documented syntax', () => {
  const cases = [
    ['https://a.com/x', 'https://a.com/xyz', true], ['a.com', 'https://b.com/?u=a.com', true], ['HTTPS://A.com/X', 'https://a.com/x', true],
    ['*', 'https://a.com/', true], ['https://*.sub.*/x*', 'https://b.sub.net/x/y', true], ['https://*.sub.*/x*', 'https://b.sub.net/y', false],
    ['http://*:11434', 'http://b.com:11434/api', true], ['|https://a.com', 'https://a.com/', true], ['|a.com', 'https://a.com/', false],
    ['x|', 'https://a.com/x', true], ['x|', 'https://a.com/xy', false], ['|https://a.com/|', 'https://a.com/', true], ['|https://a.com/|', 'https://a.com/b', false],
    ['||a.com', 'https://a.com/', true], ['||a.com', 'https://b.a.com/', true], ['||a.com', 'https://ba.com/', false], ['||a.com', 'https://b.com/a.com', false],
    ['||a.com^', 'https://a.com:80/', true], ['||a.com^', 'https://a.com.cn/', false], ['a.com^', 'https://b.com/a.com', true], ['a.com^|', 'https://b.com/a.com', true],
    ['x*y|', 'https://a.com/xyzy', true], ['https://*.(klimv1|jfimv2).xyz/images*', 'https://a.klimv1.xyz/images/1', false]
  ]
  for (const [filter, url, wanted] of cases) {
    assert.equal(applied(parse(rule(filter, [set('dnt', '1')])), url, {}).dnt === '1', wanted, `${filter} ${url}`)
  }
  assert.equal(applied(parse(rule('/X', [set('dnt', '1')], {}, { isUrlFilterCaseSensitive: true })), 'https://a.com/x', {}).dnt, undefined)
  const began = Date.now()
  applied(parse(rule('*a'.repeat(500) + 'b', [set('dnt', '1')])), 'https://a.com/' + 'a'.repeat(20000), {})
  assert.ok(Date.now() - began < 500)
})

test('the rule with the higher priority decides about a header', () => {
  const rules = parse(rule('a', [set('x', 'low')]), rule('a', [set('x', 'high'), remove('y')], { priority: 5 }), rule('a', [set('y', 'back')]))
  assert.deepEqual(applied(rules, 'https://a.com/', { y: '1' }), { x: 'high' })
})

test('only enabled rule files of an extension with the permission are read', () => {
  const files = manifest => headerRules.ruleFiles(JSON.stringify(manifest))
  const resources = [{ id: 'a', enabled: true, path: 'a.json' }, { id: 'b', enabled: false, path: 'b.json' }, { id: 'c', enabled: true, path: '/c.json' }, { id: 'd', path: 'd.json' }, 5]
  const declared = { declarative_net_request: { rule_resources: resources } }
  assert.deepEqual(files({ ...declared, permissions: ['declarativeNetRequest'] }), ['a.json', 'c.json'])
  assert.deepEqual(files({ ...declared, permissions: ['declarativeNetRequestWithHostAccess'] }), ['a.json', 'c.json'])
  assert.deepEqual(files({ ...declared, permissions: ['storage'] }), [])
  assert.deepEqual(files(declared), [])
  assert.deepEqual(headerRules.ruleFiles('{'), [])
  const many = Array.from({ length: 60 }, (_, i) => ({ id: String(i), enabled: true, path: i < 5 ? (i % 2 ? '/same.json' : 'same.json') : i + '.json' }))
  const found = files({ permissions: ['declarativeNetRequest'], declarative_net_request: { rule_resources: many } })
  assert.equal(found.length, 50)
  assert.equal(new Set(found).size, 50)
})

test('what a script may not set itself is dropped before sending', () => {
  const sent = headerRules.sendableHeaders([['Content-Type', 'text/plain'], ['X-Key', 'k'], ['Authorization', 'Bearer t'], ['Cookie', 'a=b'], ['Host', 'x'], ['Origin', 'https://a.com'],
    ['Referer', 'https://a.com'], ['Content-Length', '5'], ['Sec-Fetch-Site', 'none'], ['Proxy-Authorization', 'x'], ['Accept-Encoding', 'x'], ['bad name', 'x'], ['x-crlf', 'a\r\nb: c'],
    ['x-nul', 'a\0'], ['x-wide', '中'], ['', 'x']])
  assert.deepEqual(sent, list({ 'content-type': 'text/plain', 'x-key': 'k', authorization: 'Bearer t' }))
})

// ---- 代发 ----

const bytes = text => new TextEncoder().encode(text).buffer

function setup({ hosts = ALL, rules = [], names = {}, ...more } = {}) {
  const made = { hops: [], pushed: [], cancelled: 0, names, timers: new Set(), failures: [], alive: true }
  const work = {
    access: async () => ({ hosts, rules }),
    resolve: async host => { const found = made.names[host] ?? [PUBLIC]; if (found instanceof Error) throw found; return found },
    send: (hop, on) => { made.hops.push({ ...hop, on }); return () => { made.cancelled++ } },
    push: (token, type, id, data) => { if (made.alive) made.pushed.push([token, type, id, data]); return made.alive },
    drained: () => made.waiting,
    encode: data => Buffer.from(data).toString('base64'),
    defaults: () => list({ accept: '*/*', 'user-agent': 'UA' }),
    later: (run, ms) => { const timer = { run, ms }; made.timers.add(timer); return () => made.timers.delete(timer) },
    failed: reason => made.failures.push(reason), matches: matchesPattern, ...more
  }
  made.proxy = new ProxyFetch(work, { ...policy, ...headerRules })
  made.fetch = (change = {}, token = 'T') => {
    const state = { done: undefined }
    made.proxy.fetch({ token, extensionId: A }, { id: '1', url: 'https://a.com/x', method: 'GET', headers: [], redirect: 'follow', ...change })
      .then(value => { state.done = value }, error => { state.failed = error.message })
    return state
  }
  made.last = () => made.hops.at(-1)
  return made
}
const redirect = (location, status = 302) => [status, [['Location', location]]]

test('a response is answered as soon as its headers arrive, the content follows in pieces', async () => {
  const net = setup()
  const state = net.fetch({ url: 'https://a.com/x#part', method: 'POST', headers: [['X-A', '1'], ['Cookie', 'a=b']], body: 'AA==' })
  await settle()
  const { on, ...hop } = net.last()
  assert.deepEqual(hop, {
    url: 'https://a.com/x', host: 'a.com', port: 443, addresses: [PUBLIC], method: 'POST', body: 'AA==',
    headers: list({ accept: '*/*', 'user-agent': 'UA', origin: 'chrome-extension://' + A, 'x-a': '1' })
  })
  on.replied(201, [['Content-Type', 'text/plain'], ['Set-Cookie', 'a=b'], ['set-cookie2', 'x'], ['X-B', '2']])
  // 内容可能早于应答到达网页
  on.received(bytes('一'))
  await settle()
  assert.deepEqual(state.done, { status: 201, statusText: '', url: 'https://a.com/x', headers: [['Content-Type', 'text/plain'], ['X-B', '2']] })
  on.received(bytes('b'))
  on.ended('')
  assert.deepEqual(net.pushed, [['T', 'fetch.data', '1', '5LiA'], ['T', 'fetch.data', '1', 'Yg=='], ['T', 'fetch.end', '1', '']])
  on.received(bytes('late'))
  on.ended('')
  assert.equal(net.pushed.length, 3)
  net.fetch()
  await settle()
  assert.equal(net.last().headers.some(h => h.name === 'origin'), false)
})

test('nothing is sent to refused addresses', async () => {
  const names = { 'lan.test': ['192.168.1.2'], 'mixed.test': [PUBLIC, '127.0.0.1'], 'six.test': ['::ffff:10.0.0.1'], 'none.test': [], 'fail.test': new Error('dns') }
  const net = setup({ hosts: ['https://*/*'], names })
  for (const url of ['http://a.com/', 'https://127.0.0.1/', 'https://localhost/', 'https://[::1]/', ...Object.keys(names).map(name => `https://${name}/`)]) {
    const state = net.fetch({ url })
    await settle()
    assert.equal(typeof state.failed, 'string', url)
  }
  assert.equal(net.hops.length, 0)
  assert.deepEqual(net.pushed, [])
  // 记录的原因里没有网址
  assert.equal(net.failures.length, 9)
  assert.doesNotMatch(net.failures.join(), /test|127|https?:/)
})

test('an address needs no lookup and nothing to pin', async () => {
  const net = setup()
  for (const [url, host] of [['http://8.8.8.8/', '8.8.8.8'], ['https://[2606:4700::1]/', '[2606:4700::1]']]) {
    net.fetch({ id: host, url })
    await settle()
    assert.deepEqual([net.last().host, net.last().addresses], [host, []])
  }
})

test('a name that is not resolved in time fails', async () => {
  const net = setup({ resolve: () => new Promise(() => {}) })
  const state = net.fetch()
  await settle()
  for (const timer of [...net.timers]) timer.run()
  await settle()
  assert.equal(typeof state.failed, 'string')
  assert.equal(net.hops.length, 0)
})

test('every redirect is checked again, by address, by resolved address and by permission', async () => {
  for (const location of ['http://127.0.0.1/', '//192.168.1.1/x', 'https://lan.test/', 'https://other.test/', 'file:///etc/hosts', 'http://a.com/']) {
    const net = setup({ hosts: ['https://a.com/*', 'https://lan.test/*', 'http://127.0.0.1/*', 'https://192.168.1.1/*'], names: { 'lan.test': ['10.0.0.8'] } })
    const state = net.fetch()
    await settle()
    net.last().on.replied(...redirect(location))
    await settle()
    assert.equal(typeof state.failed, 'string', location)
    assert.equal(net.hops.length, 1, location)
    assert.equal(net.cancelled, 1)
  }
})

test('a redirect is followed without its content, cookies or the authorization of another site', async () => {
  const rules = parse(rule('https://a.com/', [set('referer', 'https://secret.test/')]))
  const net = setup({ rules })
  const state = net.fetch({ method: 'POST', body: 'AA==', headers: [['Content-Type', 'text/plain'], ['Authorization', 'k'], ['X-A', '1']] })
  await settle()
  const first = net.last()
  assert.equal(first.headers.find(h => h.name === 'referer').value, 'https://secret.test/')
  first.on.replied(302, [['location', 'https://a.com/y'], ['set-cookie', 'a=b']])
  first.on.received(bytes('moved'))
  first.on.ended('')
  await settle()
  const second = net.last()
  assert.deepEqual([second.url, second.method, second.body], ['https://a.com/y', 'GET', undefined])
  assert.deepEqual(second.headers.map(h => h.name).sort(), ['accept', 'authorization', 'referer', 'user-agent', 'x-a'])
  second.on.replied(...redirect('https://b.com/z', 307))
  await settle()
  assert.deepEqual(net.last().headers.map(h => h.name).sort(), ['accept', 'user-agent', 'x-a'])
  net.last().on.replied(200, [])
  net.last().on.ended('')
  await settle()
  assert.equal(state.done.url, 'https://b.com/z')
  assert.deepEqual(net.pushed, [['T', 'fetch.end', '1', '']])
})

test('a redirect cannot reach an address that is written ambiguously or is too long', async () => {
  for (const to of ['http://[::ffff:0127.0.0.1]:8080/', 'http://[::ffff:010.0.0.1]/', '//[::ffff:0172.16.0.1]/', 'https://a.com:22/', '/' + 'a'.repeat(65536)]) {
    const net = setup()
    const state = net.fetch()
    await settle()
    net.last().on.replied(...redirect(to))
    await settle()
    assert.deepEqual([typeof state.failed, net.hops.length], ['string', 1], to.slice(0, 40))
  }
})

test('307 and 308 keep the method and the content, 303 keeps HEAD', async () => {
  for (const [method, status, wanted, body] of [['PUT', 307, 'PUT', 'AA=='], ['POST', 308, 'POST', 'AA=='], ['PUT', 301, 'PUT', 'AA=='], ['PUT', 303, 'GET', undefined], ['HEAD', 303, 'HEAD', undefined]]) {
    const net = setup()
    net.fetch({ method, body: method === 'HEAD' ? undefined : 'AA==' })
    await settle()
    net.last().on.replied(...redirect('/y', status))
    await settle()
    assert.deepEqual([net.last().method, net.last().body], [wanted, body], `${method} ${status}`)
  }
})

test('at most ten redirects are followed', async () => {
  const net = setup()
  const state = net.fetch()
  for (let i = 0; i < 12; i++) {
    await settle()
    if (net.hops.length > i) net.last().on.replied(...redirect('/' + i))
  }
  assert.equal(net.hops.length, 11)
  assert.equal(typeof state.failed, 'string')
})

test('redirects can be refused or reported without telling where they lead', async () => {
  const net = setup()
  const refused = net.fetch({ redirect: 'error' })
  await settle()
  net.last().on.replied(...redirect('/y'))
  await settle()
  assert.equal(typeof refused.failed, 'string')
  const manual = net.fetch({ redirect: 'manual' })
  await settle()
  net.last().on.replied(...redirect('/y'))
  await settle()
  assert.deepEqual(manual.done, { status: 0, statusText: '', url: 'https://a.com/x', headers: [] })
  assert.equal(net.hops.length, 2)
  assert.equal(net.cancelled, 2)
  // 没有 Location 的 3xx 是普通响应
  const plain = net.fetch()
  await settle()
  net.last().on.replied(304, [])
  await settle()
  assert.equal(plain.done.status, 304)
})

test('a response over 20 MB is refused, announced or not', async () => {
  const net = setup()
  const announced = net.fetch()
  await settle()
  net.last().on.replied(200, [['content-length', String(20 * 1024 * 1024 + 1)]])
  await settle()
  assert.equal(typeof announced.failed, 'string')
  assert.equal(net.cancelled, 1)
  net.fetch()
  await settle()
  const { on } = net.last()
  on.replied(200, [])
  await settle()
  for (let i = 0; i < 20; i++) on.received(new ArrayBuffer(1024 * 1024))
  assert.equal(net.pushed.length, 20)
  on.received(new ArrayBuffer(1))
  on.received(new ArrayBuffer(1))
  assert.equal(net.pushed.length, 21)
  assert.deepEqual(net.pushed[20].slice(0, 3), ['T', 'fetch.end', '1'])
  assert.notEqual(net.pushed[20][3], '')
  assert.equal(net.cancelled, 2)
})

test('a failed connection fails the request, a broken one ends the content with an error', async () => {
  const net = setup()
  const state = net.fetch()
  await settle()
  net.last().on.ended('timeout')
  await settle()
  assert.equal(typeof state.failed, 'string')
  assert.deepEqual(net.pushed, [])
  net.fetch()
  await settle()
  net.last().on.replied(200, [])
  net.last().on.ended('timeout')
  assert.equal(net.pushed.length, 1)
  assert.notEqual(net.pushed[0][3], '')
})

test('cancelling stops the request at any stage, only for its own session', async () => {
  const early = setup()
  const state = early.fetch()
  early.proxy.cancel('T', '1')
  await settle()
  assert.equal(typeof state.failed, 'string')
  assert.equal(early.hops.length, 0)
  assert.deepEqual(early.failures, [])

  const net = setup()
  net.fetch()
  const other = net.fetch({}, 'U')
  await settle()
  net.proxy.cancel('T', '2')
  net.proxy.cancel('V', '1')
  assert.equal(net.cancelled, 0)
  net.proxy.cancel('T', '1')
  assert.equal(net.cancelled, 1)
  net.hops[0].on.replied(200, [])
  net.hops[0].on.received(bytes('x'))
  net.hops[0].on.ended('')
  assert.deepEqual(net.pushed, [])
  net.hops[1].on.replied(200, [])
  await settle()
  assert.equal(other.done.status, 200)
  // 会话结束
  net.proxy.closed('U')
  assert.equal(net.cancelled, 2)
  net.hops[1].on.received(bytes('x'))
  assert.deepEqual(net.pushed, [])
})

test('reading stops when the page no longer takes the content', async () => {
  const net = setup()
  net.fetch()
  await settle()
  net.last().on.replied(200, [])
  net.alive = false
  net.last().on.received(bytes('x'))
  assert.equal(net.cancelled, 1)
})

test('the network waits while the page has not collected what came before', async () => {
  const net = setup()
  net.fetch()
  await settle()
  const { on } = net.last()
  on.replied(200, [])
  assert.equal(on.received(bytes('a')), undefined)
  let free
  net.waiting = new Promise(resolve => { free = resolve })
  // 先放进去再等，结束的通知不会早于内容
  const waited = on.received(bytes('b'))
  assert.equal(net.pushed.length, 2)
  let isDone = false
  waited.then(() => { isDone = true })
  await settle()
  assert.equal(isDone, false)
  free()
  await settle()
  assert.equal(isDone, true)
  net.proxy.cancel('T', '1')
  assert.equal(on.received(bytes('c')), undefined)
})

test('the platform hands the wait to the network library', () => {
  const text = readFileSync(new URL('ets/model/extensions/FetchPlatform.ets', main), 'utf8')
  assert.match(text, /onDataReceive: \(data: ArrayBuffer\): Promise<void> \| void => events\.received\(data\)/)
})

test('a number in use and too many requests at once are refused', async () => {
  const net = setup()
  net.fetch()
  const twice = net.fetch()
  await settle()
  assert.equal(typeof twice.failed, 'string')
  assert.equal(net.hops.length, 1)
  for (let i = 2; i <= 200; i++) net.fetch({ id: String(i) })
  const more = net.fetch({ id: '201' })
  await settle()
  assert.equal(net.hops.length, 200)
  assert.equal(typeof more.failed, 'string')
  assert.equal((await (async () => { const free = net.fetch({}, 'U'); await settle(); return free })()).failed, undefined)
})

// ---- 扩展页面里的 fetch 和 XMLHttpRequest ----

const NETWORK = readFileSync(new URL('resources/rawfile/extension/network.js', main), 'utf8')
const BASE = `starreach-extension://${A}/_starreach_background.html`

function page() {
  const made = { asked: [], told: [], own: [], replies: [], base: BASE }
  // 系统自带的，只记下交给它的请求。on 开头的属性和浏览器一样由事件触发
  class NativeXhr extends EventTarget {
    responseType = ''; timeout = 0; readyState0 = 0
    get readyState() { return this.readyState0 }
    get status() { return -1 }
    get responseText() { return 'own' }
    open(...args) { made.own.push(['open', ...args.map(String)]); this.readyState0 = 1 }
    setRequestHeader(...args) { made.own.push(args) }
    send(body) { made.own.push(['send', body]) }
    abort() { made.own.push(['abort']) }
    getResponseHeader() { return 'own' }
    dispatchEvent(event) { this['on' + event.type]?.(event); return super.dispatchEvent(event) }
  }
  class ProgressEvent extends Event { constructor(type, init) { super(type); Object.assign(this, init) } }
  const window = {
    document: { get baseURI() { return made.base } }, XMLHttpRequest: NativeXhr,
    fetch: async (...args) => { made.own.push(args); return 'own response' }
  }
  const network = {
    ask: (method, args, data) => { made.asked.push({ method, ...args, data: JSON.parse(data) }); return new Promise((resolve, reject) => made.replies.push({ resolve, reject })) },
    tell: (method, args) => made.told.push([method, args.id]), receive: events => { made.events = events }
  }
  vm.runInThisContext(`(window, ProgressEvent) => (${NETWORK})`)(window, ProgressEvent)(network)
  made.reply = (head = {}, index = made.replies.length - 1) => made.replies[index].resolve({ ok: true, code: '', error: '',
    data: JSON.stringify({ status: 200, statusText: '', url: made.asked[index].data.url, headers: [], ...head }) })
  made.data = (text, index = made.asked.length - 1) => made.events.data(made.asked[index].id, Buffer.from(text).toString('base64'))
  made.end = (error = '', index = made.asked.length - 1) => made.events.end(made.asked[index].id, error)
  return Object.assign(made, { window, fetch: window.fetch, Xhr: window.XMLHttpRequest, NativeXhr })
}

test('requests to websites are proxied, the extension\'s own files are not', async () => {
  const own = page()
  for (const url of ['config.json', '/a.json', `starreach-extension://${A}/x`, 'data:text/plain,x', 'blob:null/x']) {
    assert.equal(await own.fetch(url), 'own response', url)
  }
  assert.equal(await own.fetch(new URL(`starreach-extension://${A}/x`), { method: 'GET' }), 'own response')
  assert.equal(own.own.length, 6)
  assert.deepEqual(own.asked, [])
  const net = page()
  const asked = net.fetch('https://a.com/x?y', { method: 'post', headers: { 'X-A': '1' }, body: '中文' })
  await settle()
  assert.deepEqual(net.own, [])
  assert.deepEqual(net.asked, [{ method: 'fetch', id: '1', data: {
    url: 'https://a.com/x?y', method: 'POST', headers: [['content-type', 'text/plain;charset=UTF-8'], ['x-a', '1']], body: Buffer.from('中文').toString('base64'), redirect: 'follow'
  } }])
  net.reply({ status: 201, headers: [['content-type', 'application/json'], ['x-b', '1'], ['x-b', '2'], ['bad name', 'x']] })
  const response = await asked
  assert.deepEqual([response.status, response.ok, response.url, response.redirected, response.type], [201, true, 'https://a.com/x?y', false, 'basic'])
  assert.equal(response.headers.get('x-b'), '1, 2')
  net.data('{"a":')
  net.data('1}')
  net.end()
  const copy = response.clone()
  assert.equal(copy.url, 'https://a.com/x?y')
  assert.deepEqual(await response.json(), { a: 1 })
  assert.deepEqual(await copy.json(), { a: 1 })
})

test('a Request object, a URL object and a GET without content work, large content is sent whole', async () => {
  const net = page()
  void net.fetch(new Request('https://a.com/r', { method: 'PUT', body: 'x', redirect: 'manual' }))
  void net.fetch(new URL('https://a.com/u#h'))
  const big = new Uint8Array(200000).map((_, i) => i * 7)
  void net.fetch('https://a.com/', { method: 'POST', body: big })
  await settle()
  const by = url => net.asked.find(a => a.data.url === url).data
  assert.deepEqual([by('https://a.com/r').method, by('https://a.com/r').body, by('https://a.com/r').redirect], ['PUT', 'eA==', 'manual'])
  assert.equal('body' in by('https://a.com/u#h'), false)
  assert.equal(by('https://a.com/').body, Buffer.from(big).toString('base64'))
  assert.equal(new Set(net.asked.map(a => a.id)).size, 3)
})

test('content that arrives before the answer is kept, reading is a real stream', async () => {
  const net = page()
  const asked = net.fetch('https://a.com/')
  await settle()
  net.data('one')
  net.reply({ url: 'https://b.com/' })
  const response = await asked
  assert.equal(response.redirected, true)
  const reader = response.body.getReader()
  const read = async () => { const { done, value } = await reader.read(); return done ? undefined : Buffer.from(value).toString() }
  assert.equal(await read(), 'one')
  const waiting = read()
  net.data('two')
  assert.equal(await waiting, 'two')
  net.end()
  assert.equal(await read(), undefined)
  net.data('late')
  net.end()
  // 全部内容都可能先到
  const quick = net.fetch('https://a.com/')
  await settle()
  net.data('all')
  net.end()
  net.reply()
  assert.equal(await (await quick).text(), 'all')
})

test('failures are the TypeError a browser gives', async () => {
  const net = page()
  const refused = net.fetch('http://127.0.0.1/')
  await settle()
  net.replies[0].resolve({ ok: false, code: 'failed', error: 'The operation failed.', data: '' })
  await assert.rejects(refused, { name: 'TypeError', message: 'Failed to fetch' })
  const lost = net.fetch('https://a.com/')
  await settle()
  net.replies[1].reject(new Error('x'))
  await assert.rejects(lost, TypeError)
  const broken = net.fetch('https://a.com/')
  await settle()
  net.reply()
  const response = await broken
  net.data('x')
  net.end('interrupted')
  await assert.rejects(response.text(), TypeError)
  for (const [url, init] of [['https://u:p@a.com/', {}], ['https://a.com/', { method: 'GET', body: 'x' }], ['https://', {}], ['https://a.com/', { integrity: 'sha256-x' }]]) {
    await assert.rejects(net.fetch(url, init), TypeError)
  }
  assert.equal(net.asked.length, 3)
  // 离开网页：会话结束后不会再有任何推送
  const left = net.fetch('https://a.com/')
  await settle()
  net.events.lost()
  await assert.rejects(left, TypeError)
})

test('an answer the page cannot represent is cancelled', async () => {
  const net = page()
  const asked = net.fetch('https://a.com/')
  await settle()
  net.reply({ status: 999 })
  await assert.rejects(asked, { name: 'TypeError', message: 'Failed to fetch' })
  assert.deepEqual(net.told, [['fetch.cancel', '1']])
  // 原生侧已经说失败的，没有可取消的
  const refused = net.fetch('https://a.com/')
  await settle()
  net.replies[1].resolve({ ok: false, code: 'failed', error: '', data: '' })
  await assert.rejects(refused, TypeError)
  assert.equal(net.told.length, 1)
})

test('answers without content and unfollowed redirects can be represented', async () => {
  const net = page()
  for (const status of [204, 205, 304]) {
    const asked = net.fetch('https://a.com/')
    await settle()
    net.reply({ status })
    net.end()
    const response = await asked
    assert.deepEqual([response.status, response.body], [status, null])
  }
  const head = net.fetch('https://a.com/', { method: 'HEAD' })
  await settle()
  net.reply()
  net.end()
  assert.equal((await head).body, null)
  const manual = net.fetch('https://a.com/', { redirect: 'manual' })
  await settle()
  net.reply({ status: 0 })
  const response = await manual
  assert.deepEqual([response.type, response.status, response.ok, response.url], ['opaqueredirect', 0, false, 'https://a.com/'])
})

test('aborting rejects with its reason, ends the stream and cancels the native request', async () => {
  const net = page()
  await assert.rejects(net.fetch('https://a.com/', { signal: AbortSignal.abort() }), { name: 'AbortError' })
  assert.deepEqual(net.asked, [])
  const first = new AbortController()
  const asked = net.fetch('https://a.com/', { signal: first.signal })
  await settle()
  first.abort(new Error('mine'))
  await assert.rejects(asked, { message: 'mine' })
  assert.deepEqual(net.told, [['fetch.cancel', '1']])
  net.reply()
  const second = new AbortController()
  const streaming = net.fetch('https://a.com/', { signal: second.signal })
  await settle()
  net.reply()
  const response = await streaming
  net.data('x')
  second.abort()
  await assert.rejects(response.text(), { name: 'AbortError' })
  assert.deepEqual(net.told[1], ['fetch.cancel', '2'])
  // 读完之后再中止没有作用
  const third = new AbortController()
  const done = net.fetch('https://a.com/', { signal: third.signal })
  await settle()
  net.reply()
  net.end()
  await (await done).text()
  third.abort()
  // 不想再读
  const unread = net.fetch('https://a.com/')
  await settle()
  net.reply()
  await (await unread).body.cancel()
  net.data('x')
  assert.deepEqual(net.told.slice(2), [['fetch.cancel', '4']])
})

function xhr(net, { url = 'https://a.com/', method = 'GET', body, ...more } = {}) {
  const x = new net.Xhr()
  const seen = []
  for (const type of ['loadstart', 'progress', 'load', 'error', 'abort', 'timeout', 'loadend']) x.addEventListener(type, () => seen.push(type))
  x.onreadystatechange = () => seen.push(x.readyState)
  x.open(method, url)
  Object.assign(x, more)
  return { x, seen, send: () => x.send(body) }
}

test('XMLHttpRequest to websites is proxied with the usual events', async () => {
  const net = page()
  const { x, seen, send } = xhr(net, { method: 'POST', body: '{}' })
  assert.ok(x instanceof net.NativeXhr)
  x.setRequestHeader('X-A', '1')
  x.setRequestHeader('X-A', '2')
  let loaded = 0
  x.onload = () => { loaded++ }
  send()
  assert.throws(send)
  await settle()
  assert.deepEqual(net.own, [])
  assert.deepEqual(net.asked[0].data.headers, [['content-type', 'text/plain;charset=UTF-8'], ['x-a', '1, 2']])
  assert.equal(x.status, 0)
  net.reply({ status: 404, headers: [['Content-Type', 'text/plain'], ['X-B', 'b']], url: 'https://b.com/' })
  await settle()
  assert.deepEqual([x.readyState, x.status, x.responseURL, x.getResponseHeader('x-b'), x.getResponseHeader('none')], [2, 404, 'https://b.com/', 'b', null])
  assert.equal(x.getAllResponseHeaders(), 'content-type: text/plain\r\nx-b: b\r\n')
  net.data(Buffer.from('中').subarray(0, 2))
  await settle()
  assert.deepEqual([x.readyState, x.responseText], [3, ''])
  net.data(Buffer.from('中').subarray(2))
  net.end()
  await settle()
  assert.deepEqual([x.readyState, x.responseText, x.response, loaded], [4, '中', '中', 1])
  assert.deepEqual(seen, [1, 'loadstart', 2, 3, 'progress', 3, 'progress', 4, 'load', 'loadend'])
})

test('XMLHttpRequest gives every response type', async () => {
  const get = async (responseType, text = '{"a":1}') => {
    const net = page()
    const { x, send } = xhr(net, { responseType })
    send()
    await settle()
    net.reply({ headers: [['content-type', 'application/json']] })
    net.data(text)
    await settle()
    if (responseType !== '' && responseType !== 'text') assert.equal(x.response, null)
    net.end()
    await settle()
    return x
  }
  assert.deepEqual((await get('json')).response, { a: 1 })
  assert.equal((await get('json', '{')).response, null)
  const x = await get('arraybuffer')
  assert.equal(Buffer.from(x.response).toString(), '{"a":1}')
  assert.equal(x.response, x.response)
  assert.throws(() => x.responseText)
  const { response } = await get('blob')
  assert.deepEqual([response.type, await response.text()], ['application/json', '{"a":1}'])
})

test('XMLHttpRequest failures, timeouts and abort end it once', async () => {
  const net = page()
  const failed = xhr(net)
  failed.send()
  await settle()
  net.replies[0].resolve({ ok: false, code: 'failed', error: '', data: '' })
  await settle()
  assert.deepEqual(failed.seen, [1, 'loadstart', 4, 'error', 'loadend'])
  assert.deepEqual([failed.x.status, failed.x.responseText], [0, ''])
  const slow = xhr(net, { timeout: 5 })
  slow.send()
  await new Promise(resolve => setTimeout(resolve, 30))
  assert.deepEqual(slow.seen, [1, 'loadstart', 4, 'timeout', 'loadend'])
  assert.deepEqual(net.told, [['fetch.cancel', '2']])
  const stopped = xhr(net)
  stopped.send()
  await settle()
  net.reply()
  await settle()
  stopped.x.abort()
  await settle()
  assert.deepEqual(stopped.seen, [1, 'loadstart', 2, 4, 'abort', 'loadend'])
  assert.equal(stopped.x.readyState, 0)
  // 同一个对象再次使用
  stopped.x.open('GET', 'https://a.com/2')
  stopped.x.send()
  await settle()
  net.reply()
  net.end()
  await settle()
  assert.equal(stopped.x.readyState, 4)
  assert.equal(stopped.x.status, 200)
})

test('XMLHttpRequest leaves the extension\'s own files to the system and refuses synchronous proxying', () => {
  const net = page()
  const { x, send } = xhr(net, { url: '/a.json' })
  x.setRequestHeader('a', 'b')
  send()
  assert.deepEqual(net.own.map(call => call[0]), ['open', 'a', 'send'])
  assert.deepEqual([x.status, x.responseText, x.getResponseHeader('a')], [-1, 'own', 'own'])
  x.open('GET', '/b.json', false)
  assert.deepEqual(net.own.at(-1), ['open', 'GET', '/b.json', 'false'])
  assert.throws(() => x.open('GET', 'https://a.com/', false))
  assert.deepEqual(net.asked, [])
})

test('rule matching reads a long address once, not once per rule', () => {
  let lowered = 0
  const url = Object.assign(new String('https://a.com/' + 'A'.repeat(1000)), {
    toLowerCase() { lowered++; return String(this).toLowerCase() }
  })
  const rules = Array.from({ length: 20 }, () => ({ priority: 1, filter: 'nothing', isCaseSensitive: false, changes: [{ name: 'x', value: '1' }] }))
  assert.deepEqual(headerRules.applyHeaderRules(rules, url, []), [])
  assert.equal(lowered, 1)
})
