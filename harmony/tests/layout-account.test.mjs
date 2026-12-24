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

test('wide screens use one top chrome: square logo, left-aligned tabs, then navigation controls', () => {
  const browser = source('components/Browser.ets')
  const chrome = browser.split('  wideChrome() {')[1].split('  @Builder')[0]
  assert.ok(chrome.indexOf('home_brand') < chrome.indexOf('this.desktopTabs('))
  const home = browser.split('  homeButton() {')[1].split('  @Builder')[0]
  assert.match(home, /onClick\(\(\) => this\.createTab\(this\.selected\(\)\.privateMode\)\)/)
  const order = ['this.homeButton()', 'this.historyControls()', 'LoadAction(', 'this.bookmarkButton()',
    'this.addressBar()', 'this.moreButton()'].map(part => chrome.indexOf(part))
  assert.deepEqual(order.slice().sort((a, b) => a - b), order)
  assert.ok(order.every(index => index >= 0))
  const tabs = browser.split('  desktopTabs() {')[1].split('  @Builder')[0]
  assert.match(tabs, /\.scrollable\(ScrollDirection\.Horizontal\)[\s\S]*?\.align\(Alignment\.Start\)/)
  assert.match(tabs, /GlassAction\(\{[^}]*badge: this\.tabCountLabel\(\)[\s\S]*?this\.choose\('tabs'\)[\s\S]*?GlassAction\(\{[^}]*symbol: \$r\('sys\.symbol\.plus'\)/)
})

test('tablets have no bottom toolbar and no sidebar on any page', () => {
  const browser = source('components/Browser.ets')
  const build = browser.slice(browser.lastIndexOf('  build() {'))
  assert.match(build, /this\.screen === 'web' && this\.floatingToolbar &&[\s\S]*?if \(!this\.wide\) \{\s*Stack\(\) \{\s*GlassToolbar/)
  assert.match(build, /!this\.wide && this\.screen === 'web' && !this\.floatingToolbar[\s\S]*?this\.fixedBrowserControls\(\)/)
  assert.doesNotMatch(browser, /sidebar\(\)/)
})

test('wide top chrome stays readable on the incognito home and cannot bookmark a hidden page', () => {
  const browser = source('components/Browser.ets')
  const build = browser.slice(browser.lastIndexOf('  build() {'))
  assert.match(build, /this\.wideChrome\(\);\s*\}[\s\S]{0,160}?\.backgroundColor\(this\.palette\(\)\.toolbar\)/)
  const bookmark = browser.split('  bookmarkButton(glass: boolean = false) {')[1].split('  @Builder')[0]
  assert.match(bookmark, /\.enabled\(this\.screen === 'web'\)/)
})

test('the tablet layout follows the device type, not the window width', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /@State private wide: boolean = deviceInfo\.deviceType === 'tablet';/)
  assert.doesNotMatch(browser, /this\.wide = /)
})

test('the tablet logo sits in the tab row only and the address row spans the full width', () => {
  const browser = source('components/Browser.ets')
  const chrome = browser.split('  wideChrome() {')[1].split('  @Builder')[0]
  assert.match(chrome, /Column\(\) \{\s*Row\(\{ space: 8 \}\) \{[\s\S]*?home_brand[\s\S]*?\.width\(WIDE_TAB_ROW_HEIGHT\)\.height\(WIDE_TAB_ROW_HEIGHT\)[\s\S]*?this\.desktopTabs\(\);[\s\S]*?Row\(\{ space: 2 \}\) \{\s*this\.homeButton\(\)/)
})

test('tablet address input edits in place with suggestions anchored under the address bar', () => {
  const browser = source('components/Browser.ets')
  const bar = browser.split('  addressBar(editable: boolean = true) {')[1].split('  @Builder')[0]
  assert.match(bar, /if \(editable && this\.inlineSearch\(\)\) \{[\s\S]*?TextInput\(\{ placeholder: '搜索或输入网址', text: this\.query \}\)[\s\S]*?requestFocus\('address-input'\)[\s\S]*?this\.go\(this\.query\)/)
  assert.match(bar, /\.id\(editable \? 'address-bar'/)
  assert.match(browser, /private inlineSearch\(\): boolean \{\s*return this\.wide && this\.panel === 'search';/)
  const build = browser.slice(browser.lastIndexOf('  build() {'))
  assert.match(build, /else if \(this\.inlineSearch\(\)\) \{\s*this\.addressSuggestions\(\);/)
  const list = browser.split('  addressSuggestions() {')[1].split('  @Builder')[0]
  assert.match(list, /this\.matchingHistory\(\)[\s\S]*?this\.go\(item\.address\)/)
})

test('only the top address bar turns into an input and the typed suggestion stays current', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /Row\(\) \{ this\.addressBar\(false\); \}/)
  assert.match(browser, /addressBar\(editable: boolean = true\) \{[\s\S]*?if \(editable && this\.inlineSearch\(\)\)/)
  const row = browser.split('  searchSuggestion() {')[1].split('  @Builder')[0]
  assert.match(row, /ForEach\(\[this\.query\],[\s\S]*?'访问或搜索', value,[\s\S]*?\(value: string\) => value\)/)
  for (const name of ['addressSuggestions', 'searchOverlay']) {
    assert.match(browser.split(`  ${name}() {`)[1].split('  @Builder')[0].split('\n  private ')[0], /this\.searchSuggestion\(\);/)
  }
})

test('tablet chrome ignores the keyboard and the suggestion list follows the address bar', () => {
  const browser = source('components/Browser.ets')
  const build = browser.slice(browser.lastIndexOf('  build() {'))
  assert.match(build, /\(!this\.keyboardVisible \|\| this\.wide \|\| this\.settingsPopupVisible\('userAgent'\)\)/)
  assert.match(browser, /\(this\.keyboardVisible && !this\.wide\)/)
  const bar = browser.split('  addressBar(editable: boolean = true) {')[1].split('  @Builder')[0]
  assert.match(bar, /\.onAreaChange\(\(\) => \{\s*if \(editable && this\.inlineSearch\(\)\) \{\s*this\.measureAddressBar\(\);/)
  const navigate = browser.split('  private navigate(command: string): boolean {')[1].split('\n  private ')[0]
  assert.match(navigate, /if \(this\.inlineSearch\(\)\) \{\s*this\.panel = '';/)
})

test('the phone search page focuses its input when it appears so the keyboard opens', () => {
  const overlay = source('components/Browser.ets').split('  searchOverlay() {')[1].split('\n  private copyCurrentAddress')[0]
  assert.match(overlay, /\.id\('search-input'\)/)
  assert.match(overlay, /\.onAppear\(\(\) => \{ this\.getUIContext\(\)\.getFocusController\(\)\.requestFocus\('search-input'\); \}\)/)
})

test('the hidden floating toolbar stays in place, barely visible, so its glass keeps sampling the page', () => {
  const browser = source('components/Browser.ets')
  const toolbar = browser.slice(browser.indexOf('GlassToolbar({ dark'), browser.indexOf('PasswordLayer({'))
  assert.doesNotMatch(toolbar, /\.translate\(/)
  assert.match(toolbar, /\.opacity\(this\.chromeHidden && !this\.selected\(\)\.error \? HIDDEN_GLASS_OPACITY : 1\)/)
  assert.match(toolbar, /HitTestMode\.None/)
  // HitTestMode.None 不影响子组件，看不见的按钮必须整体禁用
  assert.match(toolbar, /\.enabled\(!\(this\.chromeHidden && !this\.selected\(\)\.error\)\)/)
  assert.match(browser, /const HIDDEN_GLASS_OPACITY = 0\.01;/)
})

test('the saved bookmark icon on the glass toolbar keeps a theme colour that material inversion cannot flip', () => {
  const browser = source('components/Browser.ets')
  const button = browser.slice(browser.indexOf('  bookmarkButton(glass'), browser.indexOf('  historyControls(glass'))
  assert.match(button, /glass && this\.isBookmarked\(\)[\s\S]*bookmark_fill[\s\S]*\.fontColor\(\[this\.palette\(\)\.text\]\)/)
})
