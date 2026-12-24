import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, ets), 'utf8')
test('uses an actual Toggle surface for immersive chrome', () => {
  assert.match(source('components/GlassChrome.ets'), /Toggle\(\{ type: ToggleType\.Button/)
})
test('management scroll containers align their content to the top', () => {
  const browser = source('components/Browser.ets')
  for (const [name, next] of [['library', 'tabsPage'], ['tabsPage', 'profile'], ['profile', 'settings']]) {
    assert.match(browser.slice(browser.indexOf('  '+name+'('), browser.indexOf('  '+next+'(')), /\.align\(Alignment\.Top\)/)
  }
})
test('persist and clear the Huawei return-login marker around successful account authorization', () => {
  const account = source('pages/Index.ets')
  assert.match(account, /restoreLogin\(/)
  assert.match(account, /write\(LOGIN_KEY, openId \? OPEN_ID_PREFIX \+ openId : 'authorized'\)/)
  assert.match(account, /write\(LOGIN_KEY, ''\)/)
  assert.match(account, /request\.forceLogin = interactive/)
})

test('home navigation uses the same glass surface as the browser toolbar', () => {
  const nav = source('components/Browser.ets').split('  floatingNavigation() {')[1].split('  build() {')[0]
  assert.match(nav, /GlassSurface\(/)
  assert.match(nav, /ForEach\(destinations/)
  assert.doesNotMatch(nav, /TabContent\(/)
})

test('immersive web chrome keeps the system top safe area', () => {
  assert.doesNotMatch(source('components/Browser.ets'), /setReadingWindow|ReadingWindow/)
  assert.match(source('components/WebPane.ets'), /expandSafeArea\(\[SafeAreaType.SYSTEM\], this.fullscreen \?\s*\[SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM/)
})

test('glass icon controls are true circles on a light-effect Toggle', () => {
  const glass = source('components/GlassChrome.ets').split('export struct GlassAction')[1]
  assert.match(glass, /Toggle\(\{ type: ToggleType\.Button/)
  assert.match(glass, /\.width\(48\)\.height\(48\)/)
  assert.match(glass, /\.borderRadius\(24\)/)
  assert.match(glass, /\.attributeModifier\(new GlassMaterial\(this\.dark\)\)/)
})

// border() without a radius resets the corners to the theme default (a squircle), so radius must be set after it.
test('glass shapes set their radius after the border so round ends stay round', () => {
  const blocks = source('components/GlassChrome.ets').split('export struct ').slice(1)
    .filter(block => block.includes('Toggle({'))
  assert.equal(blocks.length, 3)
  for (const block of blocks) {
    assert.ok(block.indexOf('.borderRadius(') > block.indexOf('.border('), block.split(' ')[0])
  }
})

test('account profile requires Account Kit profile scope and matches the signed-in OpenID', () => {
  const account = source('pages/Index.ets')
  assert.match(account, /createAuthorizationWithHuaweiIDRequest\(\)/)
  assert.match(account, /request\.scopes = \['profile', 'openid'\]/)
  assert.match(account, /result\.state !== state/)
  assert.match(account, /result\.data\?\.openID !== owner/)
})

test('browser settings group native rows and clear selected ArkWeb data independently', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /ListItemGroup\(/)
  assert.match(browser, /if \(this\.clearCache\)[\s\S]*?removeAllCache\(true\)/)
  assert.match(browser, /if \(this\.clearCookies\)[\s\S]*?clearAllCookiesSync\(false\)/)
  assert.match(browser, /if \(this\.clearSiteStorage\)[\s\S]*?deleteAllData\(false\)/)
})

test('cleanup and login separate compact checkbox visuals from full-row interaction', () => {
  const option = source('components/CompactCheckRow.ets')
  assert.match(option, /\.shape\(CheckBoxShape\.ROUNDED_SQUARE\)\.width\(20\)\.height\(20\)/)
  assert.match(option, /\.onClick\(\(\) => this\.onCheckedChange\(!this\.checked\)\)/)
  assert.match(source('pages/Index.ets'), /CompactCheckRow\(\{ label: '我已阅读并同意/)
  assert.match(source('components/Browser.ets'), /CompactCheckRow\(\{ label: '缓存的图片和文件'/)
})

test('cleanup confirms the chosen categories in a system dialog before deleting', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /showDialog\(\{\s*title: '清除所选数据？'/)
  assert.match(browser, /if \(choice\.index === 0 && this\.screen === 'clearData'\) \{\s*await this\.clearSelectedBrowsingData\(\)/)
})

test('tab overview floats light-effect glass controls over the scrolling tab grid', () => {
  const browser = source('components/Browser.ets')
  const tabs = browser.slice(browser.indexOf('  tabModeButton('), browser.indexOf('  private accountAvatarChanged'))
  // System material only takes effect on Toggle containers, never on a plain Button.
  const round = source('components/GlassChrome.ets')
    .split('export struct GlassAction')[1]
  assert.match(round, /Toggle\(\{ type: ToggleType\.Button/)
  assert.match(round, /\.attributeModifier\(new GlassMaterial\(this\.dark\)\)/)
  assert.match(tabs, /GlassAction\(\{[^}]*label: '搜索标签页'/)
  assert.match(tabs, /GlassSurface\(\{[^}]*\}\) \{\s*this\.tabModeSwitch\(\)/)
  // The header is drawn after the grid, so cards scroll underneath it.
  assert.ok(tabs.indexOf('this.tabsHeader()') > tabs.indexOf('Grid(this.tabScroller)'))
  assert.match(tabs, /\.contentStartOffset\(TABS_HEADER_HEIGHT\)/)
  assert.match(tabs, /hitTestBehavior\(HitTestMode\.None\)/)
})
