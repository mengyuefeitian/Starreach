import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = path => readFileSync(new URL('../entry/src/main/ets/' + path, import.meta.url), 'utf8')
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/ThreatPolicy.ets'))))

const LIST = '# Title: test\n*.bad.example\n0.0.0.0 hosts.example\n||abp.example^\nplain.example\r\n\n'

async function matcher(text) {
  const policy = await load()
  const indexes = new Map([['hagezi-tif', [policy.buildThreatIndex(text)]]])
  return (address, allow = new Set()) => policy.matchThreatDomain(address, indexes, policy.threatSources, allow)
}

test('every list syntax matches the domain and its subdomains, not look-alikes', async () => {
  const match = await matcher(LIST)
  for (const host of ['bad.example', 'a.b.bad.example', 'hosts.example', 'abp.example', 'plain.example']) {
    assert.ok(match('https://' + host + '/x'), host)
  }
  for (const host of ['notbad.example', 'bad.example.org', 'example', 'good.example']) {
    assert.equal(match('https://' + host + '/'), undefined, host)
  }
  assert.equal(match('https://a.bad.example/').matchedRule, 'bad.example')
})

test('an allowed host or rule is not blocked, and an empty list blocks nothing', async () => {
  const match = await matcher(LIST)
  assert.equal(match('https://bad.example/', new Set(['bad.example'])), undefined)
  assert.equal(match('https://a.bad.example/', new Set(['bad.example'])), undefined)
  assert.equal((await matcher(''))('https://bad.example/'), undefined)
})

test('the index is sorted and finds every entry of a large list', async () => {
  const { buildThreatIndex, indexHasDomain } = await load()
  const domains = Array.from({ length: 20000 }, (_, i) => 'h' + i + '.list.example')
  const index = buildThreatIndex(domains.map(domain => '*.' + domain).join('\n'))
  assert.equal(index.length, domains.length)
  assert.ok(index.every((value, i) => i === 0 || index[i - 1] <= value))
  assert.ok(domains.every(domain => indexHasDomain(index, domain)))
  assert.equal(indexHasDomain(index, 'h20000.list.example'), false)
})

test('the downloaded list is what matching uses, and only its path goes to the worker', () => {
  const library = source('model/ThreatLibrary.ets')
  // taskpool 一次最多传 16MB，完整库比这大
  assert.doesNotMatch(library, /taskpool\.execute\([^)]*response\.result/)
  assert.match(library, /taskpool\.execute\(indexThreatFile, temporary\)/)
  const download = library.split('private async download(')[1].split('\n  }')[0]
  assert.match(download, /this\.lists\.set\(source\.id, index\)/)
  assert.doesNotMatch(download, /response/)
  assert.match(library.split('  match(address')[1].split('\n  }')[0], /this\.indexes\(\)/)
})

test('the app ships a usable threat list with its licence, and leaves well-known sites alone', async () => {
  const raw = name => readFileSync(new URL('../entry/src/main/resources/rawfile/' + name, import.meta.url), 'utf8')
  const list = raw('threat-hagezi-mini.txt')
  assert.match(list.slice(0, 1000), /HaGeZi/)
  assert.match(raw('threat-hagezi-license.txt'), /GNU GENERAL PUBLIC LICENSE/)
  const { buildThreatIndex } = await load()
  assert.ok(buildThreatIndex(list).length > 100000)
  const match = await matcher(list)
  for (const host of ['www.baidu.com', 'm.bilibili.com', 'weibo.com', 'www.zhihu.com', 'www.jd.com', 'www.taobao.com',
    'news.qq.com', 'www.huawei.com', 'github.com', 'www.bing.com', 'news.google.com', 'cdn.jsdelivr.net']) {
    assert.equal(match('https://' + host + '/'), undefined, host)
  }
})

test('the shipped list is used until a full list is downloaded, or when that copy cannot be read', () => {
  const library = source('model/ThreatLibrary.ets')
  assert.match(library, /getRawFileContent\('threat-hagezi-mini\.txt'\)/)
  const loadSelected = library.split('private async loadSelected(')[1].split('\n  }')[0]
  assert.match(loadSelected, /this\.hasFullCache\.delete\(source\.id\)/)
  assert.match(loadSelected, /this\.bundledIndex\(\)/)
})

test('the rule totals come from page state, so they follow an update or a switch', () => {
  const browser = source('components/Browser.ets')
  assert.doesNotMatch(browser, /totalDomains/)
  assert.match(browser, /private threatRuleTotal\(\): number \{\s*return this\.threatRules\.reduce\(/)
  assert.equal(browser.split('this.threatRuleTotal()').length - 1, 2)
})

test('the list has mirrors on more than one network', async () => {
  const { threatSources } = await load()
  const hosts = threatSources[0].addresses.map(address => new URL(address).host)
  assert.equal(hosts[0], 'cdn.jsdelivr.net')
  assert.ok(hosts.includes('fastly.jsdelivr.net') && hosts.some(host => !host.endsWith('jsdelivr.net')))
  assert.ok(threatSources[0].addresses.every(address => address.startsWith('https://') && address.endsWith('/tif.txt')))
})

test('a failed address falls through to the next one, and only all failing fails', async () => {
  const { tryAddresses } = await load()
  const asked = []
  const attempt = async address => {
    asked.push(address)
    if (address !== 'b') throw new Error('down ' + address)
    return 'list from ' + address
  }
  assert.equal(await tryAddresses(['a', 'b', 'c'], attempt), 'list from b')
  assert.deepEqual(asked, ['a', 'b'])
  await assert.rejects(tryAddresses(['a', 'c'], attempt), /down c/)
})

test('each failed mirror leaves no half-written file behind', () => {
  const library = source('model/ThreatLibrary.ets')
  assert.match(library, /tryAddresses\(source\.addresses/)
  assert.match(library.split('private async fetchIndex(')[1].split('\n  }')[0], /fileIo\.unlinkSync\(temporary\)/)
})

test('the confirm buttons on the warning page are not left under the floating toolbar', () => {
  const page = source('components/ThreatWarningPage.ets')
  assert.match(page, /\.contentEndOffset\(this\.getUIContext\(\)\.px2vp\(this\.navBarPx\) \+ this\.toolbarHeight\)/)
  assert.match(page, /this\.scroller\.scrollEdge\(Edge\.Bottom\)/)
  assert.match(source('components/Browser.ets'), /toolbarHeight: this\.floatingToolbar && !this\.wide \? WEB_TOOLBAR_MARGIN \+ WEB_TOOLBAR_HEIGHT \+ 8 : 0/)
})
