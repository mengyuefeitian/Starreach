import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'

const source = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8')

test('the backdrop paints behind the status bar and the gesture area and sets the status bar ink', () => {
  const backdrop = source('components/SafeAreaBackdrop.ets')
  assert.match(backdrop, /expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.TOP, SafeAreaEdge\.BOTTOM\]\)/)
  assert.match(backdrop, /hitTestBehavior\(HitTestMode\.None\)/)
  assert.match(backdrop, /setWindowSystemBarProperties\(\{\s*statusBarContentColor:/)
})

test('browser, login and legal screens all use the backdrop', () => {
  for (const name of ['components/Browser.ets', 'pages/Index.ets', 'components/LegalDocumentView.ets']) {
    assert.match(source(name), /SafeAreaBackdrop\(\{/, name)
  }
})

test('the home wallpaper runs under the status bar while its title row keeps clear of it', () => {
  const home = source('components/Browser.ets').split('  home() {')[1].split('  @Builder')[0]
  assert.match(home, /top: this\.wide \? 20 : this\.statusInset\(\)/)
  // expandSafeArea 只扩大容器的绘制区域，子组件不会跟着上移
  assert.match(source('components/Browser.ets'),
    /\.ignoreLayoutSafeArea\(\[LayoutSafeAreaType\.SYSTEM\], this\.homeHeroImmersive\(\)\s*\? \[LayoutSafeAreaEdge\.TOP, LayoutSafeAreaEdge\.BOTTOM\] : \[LayoutSafeAreaEdge\.BOTTOM\]\)/)
  assert.match(source('entryability/EntryAbility.ets'), /AppStorage\.setOrCreate\('statusBarHeight'/)
})

test('panel scrims cover the whole screen', () => {
  const browser = source('components/Browser.ets')
  const scrims = browser.split("} else if (this.isSettingsPopup()) {")[1].split("if (this.panel === 'search')")[0]
  assert.equal(scrims.match(/SafeAreaEdge\.TOP, SafeAreaEdge\.BOTTOM/g)?.length, 2)
})

test('every vertical scroll container springs back at its edges even when the content is short', () => {
  for (const name of ['components/Browser.ets', 'components/IncognitoHome.ets', 'components/LegalDocumentView.ets',
    'components/PasswordLayer.ets', 'components/ThreatWarningPage.ets', 'pages/Index.ets']) {
    const text = source(name)
    const containers = text.match(/^\s*(Scroll|List|Grid)\(.*\{\s*$/gm)?.length ?? 0
    const springs = text.match(/\.edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: true \}\)/g)?.length ?? 0
    assert.equal(springs, containers, name)
  }
})

test('bottom sheets paint down to the screen edge', () => {
  assert.match(source('components/Browser.ets'),
    /'#140F172A' \}\)\s*(\/\/[^\n]*\n\s*)?\.expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.BOTTOM\]\)/)
})

test('opening a sheet over the home wallpaper keeps the status bar ink white', () => {
  const tone = source('components/Browser.ets').split('private lightStatusContent(): boolean {')[1].split('\n  }')[0]
  // 只有铺满浅色底的搜索页和书签目录才换成深色文字
  assert.match(tone, /const covered = \(this\.panel === 'search' && !this\.wide\) \|\| !!this\.bookmarkPickerTarget/)
  // 无痕首页和普通首页一样，被浅色层盖住后不能再强制白字
  assert.match(tone, /!covered && \(this\.incognitoHomeActive\(\) \|\|/)
  assert.doesNotMatch(tone, /!this\.panel\b/)
})

const luminance = hex => [1, 3, 5].map(at => parseInt(hex.slice(at, at + 2), 16) / 255)
  .map(c => c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4)
  .reduce((sum, c, i) => sum + c * [0.2126, 0.7152, 0.0722][i], 0)
const contrast = (a, b) => (Math.max(luminance(a), luminance(b)) + 0.05) / (Math.min(luminance(a), luminance(b)) + 0.05)

test('the home thumbnail search box in the tab list is readable', () => {
  const browser = source('components/Browser.ets')
  const preview = browser.split("Text('搜索或输入网址').fontSize(9)")
  const ink = preview[1].match(/^\.fontColor\('(#[0-9A-F]{6})'\)/i)?.[1]
  const glyph = preview[0].slice(-200).match(/fontColor\(\['(#[0-9A-F]{6})'\]\)/i)?.[1]
  // 搜索框是 90% 白叠在深色壁纸上，按最暗的底色算
  const box = '#E8E8EC'
  assert.ok(contrast(ink, box) >= 4.5, 'text ' + ink)
  assert.ok(contrast(glyph, box) >= 3, 'icon ' + glyph)
})

const count = (text, pattern) => text.match(pattern)?.length ?? 0

test('content runs under the navigation indicator instead of stopping above it', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /\[LayoutSafeAreaEdge\.TOP, LayoutSafeAreaEdge\.BOTTOM\] : \[LayoutSafeAreaEdge\.BOTTOM\]\)/)
  // 占位的空白块会在页面下方重新露出一条色带
  assert.doesNotMatch(browser, /Blank\(\)\.height\(74\)/)
  assert.match(source('entryability/EntryAbility.ets'), /AppStorage\.setOrCreate\('navigationBarHeight'/)
  assert.match(source('entryability/EntryAbility.ets'), /AvoidAreaType\.TYPE_NAVIGATION_INDICATOR/)
})

test('full page lists scroll their last item clear of the navigation indicator', () => {
  const browser = source('components/Browser.ets')
  for (const page of ['home', 'library', 'profile', 'settings', 'userBlocklistPage', 'threatRuleSettings', 'adRuleSettings',
    'adReport', 'privacySettings', 'aboutPage', 'secondaryPage', 'sitePermissionsPage', 'sitePermissionDetail',
    'searchOverlay', 'defaultBrowserPage']) {
    const body = browser.split(new RegExp('\\n  ' + page + '\\('))[1].split('\n  @Builder')[0]
    assert.match(body, /\.contentEndOffset\((\d+ \+ )?this\.navInset\(\)\)/, page)
  }
  for (const name of ['components/IncognitoHome.ets', 'components/ThreatWarningPage.ets',
    'components/LegalDocumentView.ets', 'pages/Index.ets']) {
    assert.match(source(name), /\.contentEndOffset\(/, name)
  }
})

test('bottom bars paint to the screen edge and keep their buttons above the indicator', () => {
  const browser = source('components/Browser.ets')
  for (const bar of ['tabManagerActions', 'fixedBrowserControls']) {
    const body = browser.split('\n  ' + bar + '() {')[1].split('\n  @Builder')[0]
    assert.match(body, /\.height\(48 \+ this\.navInset\(\)\)/, bar)
  }
  const clear = browser.split('\n  clearDataPage() {')[1].split('\n  @Builder')[0]
  assert.match(clear, /bottom: 18 \+ this\.navInset\(\)/)
})

test('overlays outside the main column reach the bottom edge themselves', () => {
  for (const name of ['components/LegalDocumentView.ets', 'pages/Index.ets']) {
    assert.ok(count(source(name), /\.ignoreLayoutSafeArea\(\[LayoutSafeAreaType\.SYSTEM\], \[LayoutSafeAreaEdge\.BOTTOM\]\)/g) >= 1, name)
  }
  const overlay = source('components/Browser.ets').split('\n  searchOverlay() {')[1].split('\n  private copyCurrentAddress')[0]
  assert.match(overlay, /\.ignoreLayoutSafeArea\(\[LayoutSafeAreaType\.SYSTEM\], \[LayoutSafeAreaEdge\.BOTTOM\]\)/)
})

test('no full page container keeps a bottom padding that would clip the list above the screen edge', () => {
  const browser = source('components/Browser.ets')
  for (const [page, gap] of [['settings', 24], ['privacySettings', 24], ['sitePermissionsPage', 16],
    ['sitePermissionDetail', 16], ['library', 12], ['searchOverlay', 12]]) {
    const body = browser.split(new RegExp('\\n  ' + page + '\\('))[1].split('\n  @Builder')[0]
    assert.match(body, new RegExp('\\.contentEndOffset\\(' + gap + ' \\+ this\\.navInset\\(\\)\\)'), page)
    // 容器自己的底部留白会把滚动内容切在屏幕底边之上
    assert.doesNotMatch(body, new RegExp('^      (\\S.*)?\\.padding\\(\\{[^}]*bottom: ' + gap + ' \\}\\)', 'm'), page)
  }
})

test('the bottom inset also covers a three-button navigation bar, which is reported as a system area', () => {
  const ability = source('entryability/EntryAbility.ets')
  assert.match(ability, /Math\.max\(this\.indicatorHeight, this\.navigationBarHeight\)/)
  // 启动时和系统区域变化时都要读系统区域的底部
  assert.equal(ability.match(/this\.navigationBarHeight = [^\n]*bottomRect\.height/g)?.length, 2)
})
