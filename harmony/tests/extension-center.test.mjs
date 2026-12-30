import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')
const load = name => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/extensions/' + name + '.ets'))))

const ID = 'amkbmndfnliijdhojkpoglbnaaahippg'
const OTHER = 'ifoakfbpdcdoeenechcleahebpibofpc'
const info = (version, permissions = []) =>
  ({ name: 'x', description: '', version, icon: '', permissions, hosts: [], minimumChrome: 0 })
const installed = (version, id = ID) => ({ id, info: info(version), enabled: true, incognito: false })
const ready = (id, version = '2.0', permissions = []) =>
  ({ id, stage: 'ready', folder: '/s/' + id, info: info(version, permissions), problem: '' })
const settle = () => new Promise(resolve => setTimeout(resolve, 0))

// 假的安装能力：state.list 是登记表，calls 记录有副作用的调用
const fixture = async (list = [], overrides = {}) => {
  const { InstallQueue } = await load('InstallQueue')
  const { withSwitch } = await load('Registry')
  const calls = []
  const state = { list }
  const record = (name, run) => (...args) => { calls.push([name, ...args]); return (overrides[name] ?? run)(...args) }
  const queue = new InstallQueue({
    readable: () => state.list,
    write: record('write', next => { state.list = next; return true }),
    withSwitch,
    ready: overrides.ready ?? (async () => {}),
    prepare: record('prepare', async id => ready(id)),
    finish: record('finish', async prepared => {
      state.list = state.list.filter(item => item.id !== prepared.id)
        .concat([{ ...installed('', prepared.id), info: prepared.info }])
      return true
    }),
    discard: record('discard', async () => {}),
    remove: record('remove', async id => { state.list = state.list.filter(item => item.id !== id); return true }),
    riskLines: next => next.hasPageScripts ? ['RISK'] : [],
    allAccess: next => ['all ' + next.permissions.join()],
    addedAccess: (before, after) => after.permissions.filter(name => !before.permissions.includes(name)),
  })
  const page = { changes: 0, texts: [], changed: () => { page.changes++ }, notice: text => { page.texts.push(text) } }
  queue.attach(page)
  const named = name => calls.filter(call => call[0] === name)
  return { queue, calls, state, page, named }
}

test('the download address carries the id', async () => {
  const { downloadAddress } = await load('StoreSource')
  assert.equal(downloadAddress(ID), 'https://edge.microsoft.com/extensionwebstorebase/v1/crx?response=redirect&x=' +
    'id%3Damkbmndfnliijdhojkpoglbnaaahippg%26installsource%3Dondemand%26uc')
  const installer = source('model/extensions/ExtensionInstaller.ets')
  assert.match(installer, /import \{ downloadAddress \} from '\.\/StoreSource'/)
  assert.doesNotMatch(installer, /edge\.microsoft\.com/)
})

test('the catalog lists the three verified extensions', async () => {
  const { catalog } = await load('StoreSource')
  assert.deepEqual(catalog(), [
    { id: ID, name: '沉浸式翻译', summary: '双语对照网页翻译', support: '可翻译网页、修改常用设置' },
    { id: OTHER, name: 'Dark Reader', summary: '为网站启用暗色模式', support: '暂不可运行' },
    { id: 'cimighlppcgcoapaliogpjjdehbnofhn', name: 'uBlock Origin Lite', summary: '拦截广告和跟踪器', support: '暂不可运行' },
  ])
})

test('turning an extension on in incognito tabs shows what happens to their addresses, as long as it is on', async () => {
  const { incognitoLines } = await load('Manifest')
  assert.deepEqual(incognitoLines({ ...info('1.0'), hasPageScripts: true }), ['此扩展可能会保存无痕标签里打开的网址，网页也可能读到'])
  assert.deepEqual(incognitoLines(info('1.0')), [])
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /if \(item\.incognito && incognitoLines\(item\.info\)\.length > 0\) \{\s*Text\(incognitoLines\(item\.info\)\.join/)
})

test('a new extension waits for the user before it is installed', async () => {
  const { queue, page, named, state } = await fixture()
  await queue.start(ID)
  assert.deepEqual(queue.next(), { id: ID, name: 'x', version: '2.0', update: false, moreAccess: false, lines: ['all '] })
  assert.equal(queue.isBusy(ID), true)
  assert.deepEqual(named('finish'), [])
  await queue.confirm(ID)
  assert.equal(state.list[0].info.version, '2.0')
  assert.equal(queue.isBusy(ID), false)
  assert.equal(queue.next(), undefined)
  assert.deepEqual(page.texts, ['安装完成'])
})

test('a second tap while installing is ignored', async () => {
  const { queue, named } = await fixture()
  const first = queue.start(ID)
  assert.equal(queue.isBusy(ID), true)
  await Promise.all([first, queue.start(ID)])
  await queue.start(ID)
  assert.equal(named('prepare').length, 1)
  await Promise.all([queue.confirm(ID), queue.confirm(ID), queue.start(ID)])
  assert.equal(named('finish').length, 1)
  assert.equal(named('prepare').length, 1)
})

test('an install waits for the clean-up at app start', async () => {
  let release
  const { queue, named, state } = await fixture([installed('1.0')], {
    ready: () => new Promise(resolve => { release = resolve })
  })
  const running = queue.start(ID)
  await settle()
  assert.equal(queue.isBusy(ID), true)
  assert.deepEqual(named('prepare'), [])
  // 清理可能补存了新版本的登记信息，之后要按新的登记表判断
  state.list = [installed('2.0')]
  release()
  await running
  assert.equal(named('prepare').length, 1)
  assert.deepEqual(named('finish'), [])
  assert.equal(queue.isBusy(ID), false)
})

test('the clean-up runs once, after startup, in debug builds only', () => {
  const shared = source('model/extensions/SharedQueuePlatform.ets')
  assert.match(shared, /recovered\(\): Promise<void> \{\s*if \(this\.recovery === undefined\) \{\s*this\.recovery = this\.installer\.cleanUp\(\)\.then\(\(\): Promise<void> => this\.installBuiltin\(\)\);\s*\}\s*return this\.recovery;/)
  assert.match(shared, /ready: \(\): Promise<void> => this\.recovered\(\)/)
  const all = ['components/Browser.ets', 'components/extensions/ExtensionCenter.ets',
    'components/extensions/StoreInstallBar.ets', 'components/extensions/InstallPrompt.ets'].map(source).join('')
  assert.doesNotMatch(all, /cleanUp\(/)
  const start = source('components/Browser.ets').split('  aboutToAppear(): void {')[1].split('\n  }')[0]
  assert.match(start, /if \(BuildProfile\.DEBUG\) \{\s*(\/\/.*\s*)*setTimeout\(\(\) => \{ void sharedExtensions\([^;]*\)\.recovered\(\); \}, \d+\);/)
  // 读取浏览数据出错时也要清理
  assert.ok(start.indexOf('.recovered()') < start.indexOf('try {'))
  // 删旧文件可能很慢，不能让安装等着
  const installer = source('model/extensions/ExtensionInstaller.ets')
  const clean = installer.split('async cleanUp(): Promise<void> {')[1].split('\n  }')[0]
  assert.doesNotMatch(clean, /await/)
})

test('cancelling discards the package once and never installs it', async () => {
  const { queue, named, page } = await fixture()
  await queue.start(ID)
  await Promise.all([queue.cancel(ID), queue.cancel(ID), queue.confirm(ID)])
  assert.equal(named('discard').length, 1)
  assert.equal(named('discard')[0][1].folder, '/s/' + ID)
  assert.deepEqual(named('finish'), [])
  assert.equal(queue.isBusy(ID), false)
  assert.deepEqual(page.texts, [])
})

test('two extensions ready together are confirmed one after the other', async () => {
  const { queue, state } = await fixture()
  await Promise.all([queue.start(ID), queue.start(OTHER)])
  assert.equal(queue.next().id, ID)
  await queue.confirm(ID)
  assert.equal(queue.next().id, OTHER)
  await queue.confirm(OTHER)
  assert.deepEqual(state.list.map(item => item.id), [ID, OTHER])
})

test('the same version is thrown away and reported', async () => {
  const { queue, named, page } = await fixture([installed('2.0')])
  await queue.start(ID)
  assert.equal(named('discard').length, 1)
  assert.deepEqual(named('finish'), [])
  assert.equal(queue.isBusy(ID), false)
  assert.deepEqual(page.texts, ['已是最新版本'])
})

test('an update asks again only when it wants more access', async () => {
  const quiet = await fixture([installed('1.0')])
  await quiet.queue.start(ID)
  assert.equal(quiet.state.list[0].info.version, '2.0')
  assert.deepEqual(quiet.page.texts, ['更新完成'])

  const more = await fixture([installed('1.0')], { prepare: async id => ready(id, '2.0', ['tabs']) })
  await more.queue.start(ID)
  assert.deepEqual(more.named('finish'), [])
  assert.deepEqual(more.queue.next(), { id: ID, name: 'x', version: '2.0', update: true, moreAccess: true, lines: ['tabs'] })
})

test('an unreadable list stops the install without writing', async () => {
  const before = await fixture(undefined)
  before.state.list = undefined
  await before.queue.start(ID)
  assert.deepEqual(before.calls, [])
  assert.deepEqual(before.page.texts, ['无法读取扩展列表，请重试'])

  const during = await fixture()
  const running = during.queue.start(ID)
  during.state.list = undefined
  await running
  assert.equal(during.named('discard').length, 1)
  assert.deepEqual(during.named('finish'), [])
  assert.equal(during.queue.isBusy(ID), false)
  assert.equal(during.queue.setSwitch(ID, 'enabled', false), false)
  assert.deepEqual(during.named('write'), [])
})

test('each failure has its own message and frees the id', async () => {
  const cases = [
    ['download', 'error', '下载失败'],
    ['download', 'space', '存储空间不足'],
    ['verify', 'signature', '安装包校验未通过'],
    ['verify', 'space', '存储空间不足'],
    ['unpack', 'error', '解压失败（请检查存储空间）'],
    ['manifest', 'mv2', '此扩展暂不支持'],
  ]
  for (const [stage, problem, message] of cases) {
    const { queue, page } = await fixture([], { prepare: async id => ({ id, stage, folder: '', problem }) })
    await queue.start(ID)
    assert.deepEqual(page.texts, [message])
    assert.equal(queue.isBusy(ID), false)
  }
  const thrown = await fixture([], { prepare: async () => { throw new Error('x') } })
  await thrown.queue.start(ID)
  assert.deepEqual(thrown.page.texts, ['下载失败'])
  assert.equal(thrown.queue.isBusy(ID), false)
})

test('an install that is not saved says so', async () => {
  for (const finish of [async () => false, async () => { throw new Error('io') }]) {
    const { queue, page } = await fixture([], { finish })
    await queue.start(ID)
    await queue.confirm(ID)
    assert.deepEqual(page.texts, ['没有保存成功，请重试'])
    assert.equal(queue.isBusy(ID), false)
  }
})

test('leaving the page keeps the install, its question and its messages', async () => {
  const { queue, page, named } = await fixture([], {
    prepare: async id => id === ID ? ready(id) : { id, stage: 'download', folder: '', problem: 'error' }
  })
  const running = Promise.all([queue.start(ID), queue.start(OTHER)])
  queue.detach(page)
  await running
  assert.equal(queue.isBusy(ID), true)
  assert.deepEqual(named('discard'), [])
  const reopened = { texts: [], changed: () => {}, notice: text => { reopened.texts.push(text) } }
  queue.attach(reopened)
  assert.deepEqual([page.texts, reopened.texts], [[], ['下载失败']])
  assert.equal(queue.next().id, ID)
  // 旧页面晚于新页面销毁，不能把新页面摘掉
  queue.detach(page)
  await queue.confirm(ID)
  assert.deepEqual(reopened.texts, ['下载失败', '安装完成'])
})

test('a switch that is not saved keeps the old state', async () => {
  const good = await fixture([installed('1.0'), installed('1.0', OTHER)])
  assert.equal(good.queue.setSwitch(ID, 'incognito', true), true)
  assert.deepEqual(good.state.list.map(item => item.incognito), [true, false])
  // 界面重建开关时可能再报一次相同的值
  assert.equal(good.queue.setSwitch(ID, 'incognito', true), true)
  assert.equal(good.named('write').length, 1)

  const bad = await fixture([installed('1.0')], { write: () => false })
  assert.equal(bad.queue.setSwitch(ID, 'enabled', false), false)
  assert.equal(bad.state.list[0].enabled, true)
  assert.deepEqual(bad.page.texts, ['没有保存成功，请重试'])
})

test('an extension is not removed while it is being updated', async () => {
  const { queue, named, page, state } = await fixture([installed('1.0')],
    { prepare: async id => ready(id, '2.0', ['tabs']) })
  await queue.start(ID)
  await queue.remove(ID)
  assert.deepEqual(named('remove'), [])
  await queue.cancel(ID)
  await queue.remove(ID)
  assert.deepEqual(state.list, [])
  assert.deepEqual(page.texts, ['正在更新，请稍后再试', '已删除，刷新网页后生效'])
})

test('a removal that is not saved says so', async () => {
  const { queue, page, state } = await fixture([installed('1.0')], { remove: async () => false })
  await queue.remove(ID)
  assert.equal(state.list.length, 1)
  assert.deepEqual(page.texts, ['没有保存成功，请重试'])
  await settle()
})

test('the queue and the store source have no runtime imports', () => {
  for (const name of ['InstallQueue', 'StoreSource']) {
    assert.doesNotMatch(source('model/extensions/' + name + '.ets'), /^import (?!type )/m)
  }
})

test('release builds keep the unavailable page', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /import BuildProfile from 'BuildProfile'/)
  assert.equal(browser.match(/ExtensionCenter\(\{/g).length, 1)
  const page = browser.split("this.screen === 'extensions') {")[1].split("this.screen === 'legal'")[0]
  assert.match(page, /if \(BuildProfile\.DEBUG\) \{\s*ExtensionCenter\(\{[\s\S]*\} else \{\s*this\.empty\('extension', '扩展暂不可用', '当前版本未接入浏览器扩展'\)/)
})

test('incognito is off unless switched on and removal is confirmed', async () => {
  const { upsert } = await load('Registry')
  assert.equal(upsert([], ID, info('1.0'))[0].incognito, false)
  const page = source('components/extensions/ExtensionCenter.ets')
  assert.match(page, /'无痕标签中启用', item\.incognito/)
  // 只有确认框里的按钮会真的删除
  assert.equal(page.match(/\.remove\(/g).length, 1)
  assert.match(page.split('private confirmRemove(')[1].split('\n  }')[0], /showAlertDialog\([\s\S]*value: '取消'[\s\S]*value: '删除'[\s\S]*queue\.remove\(/)
})

test('the page asks before installing and survives being closed', () => {
  const page = source('components/extensions/ExtensionCenter.ets')
  for (const text of ["'获取'", "'安装中…'", "'已安装'", "'检查更新'"]) {
    assert.ok(page.includes(text), text)
  }
  assert.match(page, /shared\.recovered\(\)\.then\(\(\) => this\.refresh\(\)\)/)
  assert.equal(page.match(/InstallPrompt\(\{/g).length, 1)
  const prompt = source('components/extensions/InstallPrompt.ets')
  for (const text of ["Button('取消')", "Button('安装')"]) {
    assert.ok(prompt.includes(text), text)
  }
  assert.match(prompt, /ForEach\(this\.asking\.lines/)
  assert.match(prompt, /\.scrollBar\(BarState\.On\)/)
  assert.match(prompt, /aboutToDisappear\(\): void \{\s*this\.shared\?\.queue\.detach\(this\.page\);\s*this\.mounted = false;/)
  // 页面销毁也会触发 onDisappear，不能在那里当作用户取消
  assert.doesNotMatch(prompt.split('onDisappear:')[1].split('}')[0], /cancel/)
  assert.match(prompt.split('onWillDismiss:')[1].split('onDisappear:')[0], /cancel/)
})

test('an edge add-on page gives its id', async () => {
  const { storeIdFromAddress } = await load('StoreSource')
  const base = 'https://microsoftedge.microsoft.com'
  for (const address of [
    `${base}/addons/detail/dark-reader/${OTHER}`,
    `${base}/addons/detail/${OTHER}`,
    `${base}/addons/detail/dark-reader/${OTHER}/`,
    `${base}/addons/detail/dark-reader/${OTHER}?hl=zh-CN&gl=US`,
    `${base}/addons/detail/dark-reader/${OTHER}#reviews`,
    `${base}/addons/detail/%E6%B2%89%E6%B5%B8/${OTHER}`,
    `${base}/zh-cn/addons/detail/dark-reader/${OTHER}`,
    `${base}/addons/detail/zh-CN/dark-reader/${OTHER}`,
    `${base}:443/addons/detail/dark-reader/${OTHER}`,
    `  ${base}/addons/detail/dark-reader/${OTHER}\n`,
  ]) {
    assert.equal(storeIdFromAddress(address), OTHER, address)
  }
})

test('other sites and look-alike hosts give nothing', async () => {
  const { storeIdFromAddress } = await load('StoreSource')
  const host = 'microsoftedge.microsoft.com'
  const path = `/addons/detail/dark-reader/${OTHER}`
  for (const address of [
    '',
    `http://${host}${path}`,
    `https://${host}.evil.test${path}`,
    `https://evil.test/${host}${path}`,
    `https://evil.test/?u=https://${host}${path}`,
    `https://${host}@evil.test${path}`,
    `https://user@${host}${path}`,
    `https://${host}:8443${path}`,
    `https://${host}\\@evil.test${path}`,
    `https://microsoftedgeXmicrosoft.com${path}`,
    `https://${host}/addons/search/${OTHER}`,
    `https://${host}/addons/detail/dark-reader`,
    `https://${host}/addons/detail/dark-reader?id=${OTHER}`,
    `https://${host}/addons/detail/dark-reader#/${OTHER}`,
    `https://${host}/addons/detail/dark-reader/${OTHER.slice(1)}`,
    `https://${host}/addons/detail/dark-reader/${OTHER}a`,
    `https://${host}/addons/detail/dark-reader/${OTHER.slice(1)}z`,
    `https://${host}${path}/reviews`,
    `view-source:https://${host}${path}`,
  ]) {
    assert.equal(storeIdFromAddress(address), '', address)
  }
})

test('the install bar shows only on store pages in debug builds', () => {
  const browser = source('components/Browser.ets')
  assert.equal(browser.match(/StoreInstallBar\(\{/g).length, 1)
  // 确认框的宿主在整个网页界面都在，和扩展页面不会同时挂载
  assert.match(browser, /if \(BuildProfile\.DEBUG && this\.screen === 'web'\) \{\s*StoreInstallBar\(\{/)
  const call = browser.split('StoreInstallBar({')[1].split('});')[0]
  assert.match(call, /address: this\.pageAddress\(\)/)
  for (const condition of ['this.fullscreenTab === 0', '!this.panel', '!this.selected().error',
    '!this.selected().blockedThreatUrl', '!this.keyboardVisible', '!this.externalLinkVisible()']) {
    assert.ok(call.includes(condition), condition)
  }
  // 站内跳转不触发页面开始事件，要问内核当前地址
  assert.match(browser.split('private pageAddress(): string {')[1].split('\n  }')[0], /controller\.getUrl\(\)/)
  const bar = source('components/extensions/StoreInstallBar.ets')
  assert.match(bar, /if \(this\.barVisible && storeIdFromAddress\(this\.address\) !== ''\)/)
  for (const text of ["'安装到星域'", "'安装中…'", "'已安装'"]) {
    assert.ok(bar.includes(text), text)
  }
  assert.match(bar, /@Prop @Watch\('refresh'\) address/)
  assert.match(bar, /\.enabled\(!this\.installed && !this\.busy\)/)
  assert.match(bar, /queue\.start\(/)
  assert.match(bar, /InstallPrompt\(\{/)
})

test('a pasted store link goes through the same confirmation', () => {
  const page = source('components/extensions/ExtensionCenter.ets')
  assert.ok(page.includes("'粘贴商店链接安装'"))
  const install = page.split('private installLink(')[1].split('\n  }')[0]
  assert.match(install, /storeIdFromAddress\(this\.link\)/)
  assert.match(install, /isInstalled\(id\)[\s\S]*this\.start\(id\)/)
})

test('the menu entry says unavailable only in release builds', () => {
  const browser = source('components/Browser.ets')
  const row = browser.split("label: '扩展中心',")[1].split('icon:')[0]
  assert.match(row, /detail: BuildProfile\.DEBUG \? '管理浏览器扩展' : '暂不可用'/)
})

test('the paste field stays above the scrolling list, clear of the keyboard', () => {
  const page = source('components/extensions/ExtensionCenter.ets')
  const body = page.split('private pageBody() {')[1]
  assert.ok(body.indexOf('this.linkCard()') >= 0)
  assert.ok(body.indexOf('this.linkCard()') < body.indexOf('Scroll()'))
  assert.equal(body.match(/this\.linkCard\(\)/g).length, 1)
  assert.match(body, /\.layoutWeight\(1\)/)
})

const risky = (version, permissions) => ({ ...info(version, permissions), hasPageScripts: true })
const riskyReady = (id, version = '2.0', permissions = []) => ({ ...ready(id), info: risky(version, permissions) })

test('an extension that runs in pages is installed only with the risk shown, and then may run', async () => {
  const { queue, state } = await fixture([], { prepare: async id => riskyReady(id) })
  await queue.start(ID)
  assert.deepEqual(queue.next().lines, ['all ', 'RISK'])
  await queue.confirm(ID)
  assert.equal(state.list[0].riskAccepted, true)
  // 没有存进去时按没有同意处理
  const failed = await fixture([], { prepare: async id => riskyReady(id), write: () => false })
  await failed.queue.start(ID)
  await failed.queue.confirm(ID)
  assert.notEqual(failed.state.list[0].riskAccepted, true)
})

test('an update shows the risk to those who have not accepted it, even without new access', async () => {
  const old = { ...installed('1.0'), info: risky('1.0'), riskAccepted: false }
  const first = await fixture([old], { prepare: async id => riskyReady(id) })
  await first.queue.start(ID)
  assert.deepEqual(first.queue.next(), { id: ID, name: 'x', version: '2.0', update: true, moreAccess: false, lines: ['RISK'] })
  await first.queue.cancel(ID)
  assert.equal(first.state.list[0].riskAccepted, false)
  const quiet = await fixture([{ ...old, riskAccepted: true }], { prepare: async id => riskyReady(id) })
  await quiet.queue.start(ID)
  assert.equal(quiet.queue.next(), undefined)
  assert.equal(quiet.named('finish').length, 1)
  const wider = await fixture([{ ...old, riskAccepted: true }], { prepare: async id => riskyReady(id, '2.0', ['tabs']) })
  await wider.queue.start(ID)
  assert.deepEqual(wider.queue.next().lines, ['tabs', 'RISK'])
})

test('an older version from the store is not installed as an update', async () => {
  for (const [have, found, isNewer] of [['1.10', '1.9', false], ['1.9', '1.10', true], ['1.0.0', '1.0', false], ['1.0', '1.0.0.1', true], ['2', '10', true], ['2.0.1', '2', false]]) {
    const { queue, page, named } = await fixture([installed(have)], { prepare: async id => ready(id, found) })
    await queue.start(ID)
    assert.equal(named('finish').length, isNewer ? 1 : 0, have + ' ' + found)
    assert.equal(named('discard').length, isNewer ? 0 : 1)
    assert.equal(queue.isBusy(ID), false)
    assert.deepEqual(page.texts, [isNewer ? '更新完成' : have === '1.0.0' ? '已是最新版本' : '商店里的版本比已安装的旧，没有更新'])
  }
})

test('an extension that still waits for consent says so instead of asking for a refresh', async () => {
  const pending = '还没有运行，请到扩展页面查看风险说明'
  const old = { ...installed('1.0'), info: risky('1.0'), enabled: false, riskAccepted: false }
  const first = await fixture([old])
  first.queue.setSwitch(ID, 'enabled', true)
  first.queue.setSwitch(ID, 'enabled', false)
  assert.deepEqual(first.page.texts, [pending])
  // 装好了，但是同意没有记下来
  const unsaved = await fixture([], { prepare: async id => riskyReady(id), write: () => false })
  await unsaved.queue.start(ID)
  await unsaved.queue.confirm(ID)
  assert.deepEqual(unsaved.page.texts, ['安装完成，' + pending])
})

test('switching an extension that runs in pages tells that open pages need a refresh', async () => {
  const { queue, page, state } = await fixture([{ ...installed('1.0'), info: risky('1.0'), riskAccepted: false }])
  queue.setSwitch(ID, 'riskAccepted', true)
  queue.setSwitch(ID, 'enabled', false)
  assert.deepEqual(page.texts, ['刷新网页后生效', '刷新网页后生效'])
  assert.deepEqual([state.list[0].riskAccepted, state.list[0].enabled], [true, false])
})

test('an installed extension is shown as a card with its own details', async () => {
  const { cardFromInstalled } = await load('ExtensionCard')
  const item = { id: ID, info: { ...info('1.2'), name: '沉浸式翻译', description: '双语对照网页翻译' }, enabled: true, incognito: false }
  const card = cardFromInstalled(item, 'file:///icon.png', { id: ID, name: '沉浸式翻译', summary: '', support: '可翻译网页' })
  assert.deepEqual(card, {
    id: ID, name: '沉浸式翻译', developer: '', version: '1.2', summary: '双语对照网页翻译',
    description: '双语对照网页翻译', iconUri: 'file:///icon.png', support: '已验证', builtin: false,
  })
})

test('a catalog entry is shown with its support value and no unknown developer or version', async () => {
  const { cardFromCatalog } = await load('ExtensionCard')
  const verified = cardFromCatalog({ id: ID, name: '沉浸式翻译', summary: '双语对照网页翻译', support: '可翻译网页、修改常用设置' })
  assert.deepEqual(verified, {
    id: ID, name: '沉浸式翻译', developer: '', version: '', summary: '双语对照网页翻译',
    description: '双语对照网页翻译', iconUri: '', support: '已验证', builtin: false,
  })
  const known = cardFromCatalog({ id: OTHER, name: 'Dark Reader', summary: '为网站启用暗色模式', support: '暂不可运行' })
  assert.equal(known.support, '暂不可运行')
  const other = cardFromCatalog({ id: 'cimighlppcgcoapaliogpjjdehbnofhn', name: 'uBlock Origin Lite', summary: '拦截广告和跟踪器', support: '暂不可运行' })
  assert.equal(other.support, '暂不可运行')
})

test('a catalog entry without a known problem is not yet verified', async () => {
  const { cardFromCatalog } = await load('ExtensionCard')
  const card = cardFromCatalog({ id: OTHER, name: 'Dark Reader', summary: '暗色', support: '可以运行' })
  assert.equal(card.support, '未验证')
})

test('an installed extension the app knows cannot run is marked so, and an unknown one is unverified', async () => {
  const { cardFromInstalled } = await load('ExtensionCard')
  const item = { id: OTHER, info: info('1.0'), enabled: true, incognito: false }
  assert.equal(cardFromInstalled(item, '').support, '未验证')
  assert.equal(cardFromInstalled(item, '', { id: OTHER, name: 'x', summary: '', support: '暂不可运行' }).support, '暂不可运行')
  const verified = { id: ID, info: info('1.0'), enabled: true, incognito: false }
  assert.equal(cardFromInstalled(verified, '').support, '已验证')
})

test('an unknown version or name in the manifest stays blank', async () => {
  const { cardFromInstalled } = await load('ExtensionCard')
  const item = { id: OTHER, info: { ...info(''), name: '' }, enabled: true, incognito: false }
  const card = cardFromInstalled(item, '')
  assert.equal(card.version, '')
  assert.equal(card.developer, '')
  assert.equal(card.description, '')
})

test('the detail page opens from installed and recommended rows and closes first on back', () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /@Link detailOpen: boolean/)
  assert.match(center, /detailId/)
  assert.match(center, /ExtensionDetail\(\{/)
  const installedRow = center.split('private installedCard(')[1].split('@Builder')[0]
  assert.match(installedRow, /onTap: \(\) => this\.openDetail\(/)
  const catalogRow = center.split('private catalogCard()')[1].split('@Builder')[0]
  assert.match(catalogRow, /onTap: \(\) => this\.openDetail\(/)
  assert.match(center, /aboutToAppear\(\): void \{\s*(\/\/.*\s*)*this\.detailOpen = false;/)
  const browser = source('components/Browser.ets')
  assert.match(browser, /@State private extensionDetailOpen: boolean = false;/)
  assert.match(browser, /ExtensionCenter\(\{[\s\S]*detailOpen: \$extensionDetailOpen/)
  const back = browser.split('private back(): void {')[1].split('\n  }')[0]
  assert.match(back, /else if \(this\.screen === 'extensions' && this\.extensionDetailOpen\) \{\s*this\.extensionDetailOpen = false;/)
  assert.ok(back.indexOf('extensionDetailOpen') < back.indexOf('this.returnViews.length'))
})

test('the detail page shows permissions for installed extensions only, and hides unknown rows', () => {
  const detail = source('components/extensions/ExtensionDetail.ets')
  assert.ok(detail.includes('安装时会列出权限'))
  assert.match(detail, /permissionLines\(/)
  assert.match(detail, /riskLines\(/)
  assert.match(detail, /if \(this\.card\.developer !== ''\)/)
  assert.match(detail, /if \(this\.card\.version !== ''\)/)
  assert.match(detail, /navBarPx/)
  assert.match(detail, /borderRadius\(20\)/)
  assert.match(detail, /this\.card\.support/)
})

test('the detail shows only while the back state says it is open', () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  // Browser 的返回键只改 detailOpen，列表要跟着它回来
  const body = center.split('private pageBody() {')[1].split('\n  }')[0]
  assert.match(body, /if \(this\.detailOpen && this\.detailCard\(\) !== undefined\)/)
})

test('the detail page offers install, enable and remove for the extension it shows', () => {
  const detail = source('components/extensions/ExtensionDetail.ets')
  for (const text of ["'获取'", "'安装中…'", "'启用'", "'停用'", "'删除'"]) {
    assert.ok(detail.includes(text), text)
  }
  assert.match(detail, /onInstall: \(\) => void/)
  assert.match(detail, /onToggle: \(value: boolean\) => void/)
  assert.match(detail, /onRemove: \(\) => void/)
  assert.match(detail, /Button\('删除'\)[\s\S]*?\.enabled\(!this\.busy\)/)
  assert.match(detail, /Button\(this\.busy \? '安装中…' : '获取'\)[\s\S]*?\.enabled\(!this\.busy\)/)
})

test('the center wires the detail actions to its own install, switch and removal', () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  const call = center.split('ExtensionDetail({')[1].split('})')[0]
  assert.match(call, /onInstall: \(\) => this\.start\(this\.detailId\)/)
  assert.match(call, /onToggle: \(value: boolean\) => this\.setSwitch\(this\.detailId, 'enabled', value\)/)
  assert.match(call, /onRemove: \(\) => this\.confirmDetailRemove\(\)/)
  // 删除仍然只能经过确认框
  assert.equal(center.match(/\.remove\(/g).length, 1)
})

test('the detail redraws when the list changes while it is open', () => {
  const detail = source('components/extensions/ExtensionDetail.ets')
  assert.match(detail, /@Prop card: ExtensionCard/)
  assert.match(detail, /@Prop installed\?: InstalledExtension/)
  assert.match(detail, /@Prop busy: boolean/)
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /@State private detailBusy: boolean = false;/)
  assert.match(center, /this\.detailBusy = this\.isBusy\(this\.detailId\);/)
  assert.match(center, /private openDetail\(id: string\): void \{\s*this\.detailId = id;\s*this\.detailBusy = this\.isBusy\(id\);/)
})

test('the detail state is reset when the center appears, before any early return', () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  assert.match(center, /aboutToAppear\(\): void \{\s*(\/\/.*\s*)*this\.detailOpen = false;/)
  assert.doesNotMatch(center, /aboutToDisappear/)
})

test('the summary on the detail page is shown in full', () => {
  const detail = source('components/extensions/ExtensionDetail.ets')
  assert.doesNotMatch(detail, /Text\(this\.card\.summary\)[^;]*maxLines/)
})

test('only Immersive Translate gets the advice to use it without keys', async () => {
  const { noKeyAdvice } = await load('ExtensionCard')
  const text = '建议不填密钥、不登录付费账号使用：恶意网页有可能读到扩展里保存的 API 密钥和账号登录信息。'
  assert.equal(noKeyAdvice(ID), text)
  assert.equal(noKeyAdvice(OTHER), '')
  assert.equal(noKeyAdvice('cimighlppcgcoapaliogpjjdehbnofhn'), '')
  assert.equal(noKeyAdvice(''), '')
})

test('the detail page shows the no-key advice near the top, in the card style', () => {
  const detail = source('components/extensions/ExtensionDetail.ets')
  assert.match(detail, /import \{ ExtensionCard, noKeyAdvice \} from '\.\.\/\.\.\/model\/extensions\/ExtensionCard';/)
  const body = detail.split('  build() {')[1]
  const advice = body.indexOf('this.keyAdvice()')
  const summary = body.indexOf('this.summaryCard()')
  assert.ok(advice >= 0 && advice < summary)
  const builder = detail.split('  private keyAdvice()')[1].split('\n  }')[0]
  assert.match(builder, /if \(noKeyAdvice\(this\.card\.id\) !== ''\)/)
  assert.match(builder, /Text\(noKeyAdvice\(this\.card\.id\)\)/)
  assert.match(builder, /backgroundColor\(this\.palette\.surface\)/)
  assert.match(builder, /border\(\{ width: 0\.5, color: this\.cardBorder\(\) \}\)/)
  // 深色和浅色用已有的警告色
  assert.match(detail, /private noticeColor\(\): string \{\s*return this\.dark \? '#FF8FA3' : '#D93055';/)
})

test('the install prompt shows the no-key advice for the same extension', () => {
  const prompt = source('components/extensions/InstallPrompt.ets')
  assert.match(prompt, /import \{ noKeyAdvice \} from '\.\.\/\.\.\/model\/extensions\/ExtensionCard';/)
  const sheet = prompt.split('  private accessSheet()')[1].split('  private answer(')[0]
  assert.match(sheet, /if \(noKeyAdvice\(this\.asking\.id\) !== ''\) \{\s*Text\(noKeyAdvice\(this\.asking\.id\)\)/)
})

test('the extension pages have one way back: the title bar, named after the page', () => {
  for (const file of ['ExtensionDetail', 'ExtensionSettings']) {
    assert.doesNotMatch(source('components/extensions/' + file + '.ets'), /Button\('返回'\)/, file)
  }
  const browser = source('components/Browser.ets')
  assert.match(browser, /if \(this\.extensionSettingsOpen\) \{\s*this\.titleBar\('扩展设置'\);\s*\} else if \(this\.extensionDetailOpen\) \{\s*this\.titleBar\('扩展详情'\);\s*\} else \{\s*this\.titleBar\('扩展中心'\);/)
})

test('the list stays in place under an open detail, so it comes back where it was', () => {
  const center = source('components/extensions/ExtensionCenter.ets')
  const body = center.split('private pageBody() {')[1].split('\n  }')[0]
  // 列表不在任何 if/else 分支里，只是被藏起来
  assert.ok(body.indexOf('this.extensionList()') < body.indexOf('if ('))
  assert.match(body, /\.visibility\(this\.detailOpen && this\.detailCard\(\) !== undefined \? Visibility\.Hidden : Visibility\.Visible\)/)
})
