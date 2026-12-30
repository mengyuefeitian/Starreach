import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = (file) => readFileSync(new URL(file, root), 'utf8')

test('loading is monotonic within a navigation, and completion cannot be undone by a late progress event', async () => {
  const { mergeLoadProgress } = await import('data:text/javascript,' +
    encodeURIComponent(stripTypeScriptTypes(source('model/WebInteraction.ets'))))
  assert.equal(mergeLoadProgress(0, 18), 18)
  assert.equal(mergeLoadProgress(55, 33), 55)
  assert.equal(mergeLoadProgress(90, 100), 100)
  assert.equal(mergeLoadProgress(100, 90), 100)
})

test('short stationary taps are distinguished from swipes and long presses', async () => {
  const { WebTouchTracker } = await import('data:text/javascript,' +
    encodeURIComponent(stripTypeScriptTypes(source('model/WebInteraction.ets'))))
  const touch = new WebTouchTracker()
  touch.start(30, 50, 100)
  assert.equal(touch.finish(33, 54, 240), 'tap')
  touch.start(30, 50, 100)
  assert.equal(touch.finish(32, 85, 230), 'scroll')
  touch.start(30, 90, 100)
  assert.equal(touch.finish(32, 40, 230), 'scroll')
  touch.start(30, 50, 100)
  assert.equal(touch.finish(31, 51, 800), '')
  touch.start(30, 50, 100)
  touch.move(32, 84)
  assert.equal(touch.finish(31, 51, 240), 'scroll')
})

test('chrome supports address long press and a quick home entry', () => {
  const browser = source('components/Browser.ets')
  assert.doesNotMatch(browser, /bottomChromeHidden/)
  assert.match(browser, /LongPressGesture\([\s\S]*copyCurrentAddress/)
  assert.match(browser, /MenuItem\(\{ content: '主页' \}\)/)
})

test('loading marker is inside the address capsule and has no separate track or visual label', () => {
  const browser = source('components/Browser.ets')
  const address = browser.split('addressBar(editable: boolean = true) {')[1].split('@Builder')[0]
  assert.match(address, /Stack\(\{ alignContent: Alignment\.BottomStart \}\)/)
  assert.match(address, /LoadIndicator\(/)
  assert.equal((browser.match(/LoadIndicator\(/g) ?? []).length, 1)
  const indicator = source('components/LoadIndicator.ets').split('export struct LoadAction')[0]
  assert.doesNotMatch(indicator, /\b(?:Text|Progress)\(/)
  assert.match(indicator, /\.translate\(/)
  assert.match(indicator, /HitTestMode.None/)
  assert.doesNotMatch(browser.split("webTopInset(): number {")[1].split("private restoreSession")[0], /progress/)
})

test('toolbar bookmark toggles the current URL and persists removal', () => {
  const browser = source('components/Browser.ets')
  const toggle = browser.slice(browser.indexOf('  private toggleBookmark()'), browser.indexOf('  private matches('))
  assert.match(browser, /accessibilityText\(this\.isBookmarked\(\) \? '取消收藏' : '添加书签'\)/)
  assert.match(browser, /\.onClick\(\(\) => this\.toggleBookmark\(\)\)/)
  assert.match(toggle, /\.filter\(item => item\.address !== tab\.address\)[\s\S]*?this\.save\('bookmarks', JSON\.stringify\(this\.bookmarks\)\)[\s\S]*?this\.toast\('已取消收藏'\)/)
})

test('vertical drag crosses the threshold before release and resets when cancelled', async () => {
  const { WebTouchTracker } = await import('data:text/javascript,' +
    encodeURIComponent(stripTypeScriptTypes(source('model/WebInteraction.ets'))))
  const touch = new WebTouchTracker()
  touch.start(20, 80, 0)
  assert.equal(touch.move(22, 65), false)
  assert.equal(touch.move(22, 44), true)
  assert.equal(touch.move(22, 80), true)
  assert.equal(touch.finish(22, 80, 100), 'scroll')
  touch.start(20, 80, 110)
  assert.equal(touch.move(23, 120), true)
  touch.cancel()
  assert.equal(touch.move(23, 135), false)
})

test('link menu has its own anchored overlay', () => {
  const browser = source('components/Browser.ets')
  assert.doesNotMatch(browser.split('private trackWebScroll')[1].split('private tabCount')[0], /setBottomChromeHidden/)
  assert.match(browser, /this\.linkContextMenu\(\)/)
  assert.match(browser, /\.position\(\{ x: this\.linkMenuX, y: this\.linkMenuY \}\)/)
  assert.match(source('components/WebPane.ets'), /event\.param\.y\(\)/)
})

test('floating toolbar samples the web backdrop instead of a reserved blank row', () => {
  const browser = source('components/Browser.ets')
  assert.doesNotMatch(browser, /Blank\(\)\.height\(WEB_TOOLBAR_HEIGHT/)
  assert.match(browser, /\.height\(WEB_TOOLBAR_HEIGHT\).*\.margin\(\{ bottom: WEB_TOOLBAR_MARGIN \}\)/)
})

test('ArkWeb fullscreen owns the active tab, follows rotation and restores the window', () => {
  const pane = source('components/WebPane.ets')
  const browser = source('components/Browser.ets')
  assert.match(pane, /\.onFullScreenEnter\(/)
  assert.match(pane, /\.onFullScreenExit\(/)
  assert.match(browser, /private back\(\): void \{\s*if \(this\.fullscreenHandler\)/)
  assert.match(browser, /setPreferredOrientation\(window\.Orientation\.AUTO_ROTATION\)/)
  assert.match(browser, /setPreferredOrientation\(previousOrientation\)/)
})

test('loading fill keeps advancing below the end and completes only when ArkWeb is done', async () => {
  const { advanceDisplayProgress } = await import('data:text/javascript,' +
    encodeURIComponent(stripTypeScriptTypes(source('model/WebInteraction.ets'))))
  assert.ok(advanceDisplayProgress(20, 20) > 20)
  assert.equal(advanceDisplayProgress(20, 70), 70)
  assert.equal(advanceDisplayProgress(94, 40), 94)
  assert.equal(advanceDisplayProgress(99, 50), 99)
  assert.equal(advanceDisplayProgress(99, 100), 100)
})

test('tab manager uses a cached web surface preview when one is available', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /createPixelMapFromSurface\(surfaceId\)/)
  assert.match(browser, /Image\(this\.tabPreviewUri\(tab\)\)/)
  assert.match(browser, /this\.captureVisibleTab\(\)/)
})

test('settings persist fixed or floating web navigation, with hiding in floating mode only', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /this\.save\('toolbar_mode',/)
  assert.match(browser, /fixedBrowserControls\(\)/)
  assert.match(browser, /opacity\(this\.chromeHidden[^\n]+HIDDEN_GLASS_OPACITY/)
  assert.match(browser, /'页面导航菜单'/)
})

test('ArkWeb adopts the browser palette and supports optional adaptive dark mode', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /pageDark: this\.palette\(\) === dark, forceDark: this\.forceDarkWeb && this\.palette\(\) === dark/)
  assert.match(browser, /@State private forceDarkWeb: boolean = false;/)
  assert.match(browser, /read\('force_dark_web', 'false'\)/)
  assert.match(browser, /save\('force_dark_web', value\.toString\(\)\)/)
  assert.match(browser, /'自适应网页深色'/)
  assert.match(source('components/WebPane.ets'), /\.darkMode\(this\.pageDark \? WebDarkMode\.On : WebDarkMode\.Off\)/)
  assert.match(source('components/WebPane.ets'), /\.forceDarkAccess\(this\.pageDark && this\.forceDark\)/)
})

test('ordinary frame commits enable browser history before page end', () => {
  const pane = source('components/WebPane.ets')
  const committed = pane.split('.onNavigationEntryCommitted')[1].split('.onTitleReceive')[0]
  assert.match(source('components/Browser.ets'), /\.enabled\(this\.webCanGoBack\)/)
  assert.match(committed, /if \(event.isMainFrame\) \{\s*this.updateNavigation\(\)/)
})

test('web details return to their source and both toolbar styles use the same controls', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /this\.returnViews\.push\(this\.screen\)/)
  assert.match(browser, /this\.screen = this\.returnViews\.pop\(\)/)
  assert.match(browser, /fixedBrowserControls\(\) \{[\s\S]*?this\.browserControls\(\)/)
  assert.match(browser, /GlassToolbar\(\{ dark: this\.palette\(\) === dark \}\) \{\s*this\.browserControls\(true\)/)
})

test('regular browsing paints through the bottom safe area without taking over the status bar', () => {
  const web = source('components/WebPane.ets')
  assert.match(web, /this\.fullscreen \?\s*\[SafeAreaEdge\.TOP, SafeAreaEdge\.BOTTOM, SafeAreaEdge\.START, SafeAreaEdge\.END\]\s*:\s*\[SafeAreaEdge\.BOTTOM\]/)
  assert.doesNotMatch(source('entryability/EntryAbility.ets'), /setWindowLayoutFullScreen\(true\)/)
})

test('mutable settings summaries use reactive props and the fixed toolbar extends only its background', () => {
  const browser = source('components/Browser.ets')
  const settings = browser.split('  settings() {')[1].split('  private recordBlockedAds(')[0]
  assert.match(settings, /PreferenceChoice\(\{ label: '页面导航菜单', detail: this\.floatingToolbar/)
  assert.match(settings, /PreferenceChoice\(\{ label: '外观主题',\s*detail: this\.theme/)
  const fixed = browser.split('  fixedBrowserControls() {')[1].split('  @Builder')[0]
  assert.match(fixed, /\.height\('100%'\)\s*\.backgroundColor[\s\S]*?\.expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.BOTTOM\]\)/)
  assert.match(fixed, /\.height\(48\)/)
  assert.match(browser, /const WEB_TOOLBAR_MARGIN = 4;/)
})

test('floating web toolbar opts into material color inversion and both modes share the top actions', () => {
  const browser = source('components/Browser.ets')
  const material = source('components/GlassChrome.ets')
  assert.match(browser, /GlassToolbar\(\{ dark: this\.palette\(\) === dark \}\) \{\s*this\.browserControls\(true\)/)
  assert.match(material, /export struct GlassToolbar[\s\S]*?\.attributeModifier\(material\)/)
  assert.doesNotMatch(browser, /fixedAddress\(/)
})

test('tab manager uses an independent compact action bar with bottom safe-area paint', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /this\.tabManagerActions\(\)/)
  assert.match(browser, /tabManagerActions\(\)[\s\S]*?\.expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.BOTTOM\]\)/)
  assert.match(browser, /this\.screen === 'home' \|\| this\.screen === 'profile'\) && !this\.panel/)
})

test('settings choices and confirmations use anchored light-sensing popups rather than bottom sheets', () => {
  const browser = source('components/Browser.ets')
  for (const key of ['theme', 'toolbar', 'engine', 'userAgent', 'signOut']) {
    assert.match(browser, new RegExp("\\.bindPopup\\(this\\.settingsPopupVisible\\('" + key + "'\\)"))
  }
  assert.match(browser, /this\.choose\('sitePermissions'\)/)
  const sheet = browser.split('  sheetContents() {')[1].split('  private setTheme')[0]
  assert.doesNotMatch(sheet, /this\.panel === '(theme|toolbar|engine|userAgent|customUA|permissions|signOut)'/)
  assert.match(browser, /systemMaterial: settingsGlass/)
  assert.match(browser, /\.fontColor\(\$r\('sys.color.font_primary'\)\)/)
})

test('UA editors reuse the in-app editor card instead of a system dialog', () => {
  const browser = source('components/Browser.ets')
  assert.doesNotMatch(browser, /openCustomDialog/)
  assert.match(browser, /this\.inUaEditor\(\)\) \{\s*this\.uaEditor\(\);/)
  const card = browser.split('  uaEditor() {')[1].split('  @Builder')[0]
  assert.match(card, /iconButton\('close', '关闭'/)
  assert.match(card, /maxWidth: 440/)
  assert.doesNotMatch(card, /backdropBlur/)
  // 键盘弹出时卡片上移，保存按钮不能被挡住
  assert.match(card, /this\.keyboardVisible \? Alignment\.Top : Alignment\.Center/)
})

test('the WebView host may read the system network status for navigator.onLine', () => {
  const manifest = readFileSync(new URL('../entry/src/main/module.json5', import.meta.url), 'utf8')
  assert.match(manifest, /"name":\s*"ohos\.permission\.GET_NETWORK_INFO"/)
})

test('WebPane permits pinch zoom even when the page restricts viewport scaling', () => {
  const pane = source('components/WebPane.ets')
  assert.match(pane, /\.zoomAccess\(true\)/)
  assert.match(pane, /\.forceEnableZoom\(true\)/)
})

test('WebPane gates native autofill and applies content protection with persisted browser preferences', () => {
  const pane = source('components/WebPane.ets')
  const browser = source('components/Browser.ets')
  assert.match(pane, /\.enableAutoFill\(this\.passwordMode === 'system' && !this\.tab\.privateMode &&\s*!this\.tab\.certificateExcepted && !certificateExceptions\.covers\(this\.tab\.privateMode, this\.tab\.address\)\)/)
  assert.match(pane, /\.enableIntelligentTrackingPrevention\(this\.trackingProtection\)/)
  assert.match(pane, /\.enableAdsBlock\(this\.adBlocking\)/)
  assert.match(browser, /read\('tracking_protection', 'true'\)/)
  assert.match(browser, /read\('ad_blocking', 'true'\)/)
})

test('website access requests are routed through the browser permission policy', () => {
  const pane = source('components/WebPane.ets')
  const browser = source('components/Browser.ets')
  assert.match(pane, /\.onPermissionRequest\([^\n]+handleMediaAccess/)
  assert.match(browser, /currentOrigin === requestedOrigin/)
  assert.match(browser, /requestPermissionsFromUser/)
})

test('ArkWeb downloads are managed and exported through the system file picker', () => {
  const pane = source('components/WebPane.ets')
  const browser = source('components/Browser.ets')
  assert.match(pane, /\.setDownloadDelegate\(/)
  assert.match(browser, /new picker\.DocumentViewPicker\(/)
  assert.doesNotMatch(browser, /当前版本暂不支持下载文件/)
})

test('login restores the current agreement before consulting Huawei Account Kit', () => {
  const index = source('pages/Index.ets')
  assert.ok(index.indexOf('this.local.read(CONSENT_KEY') < index.indexOf('.getHuaweiIDState('))
  assert.match(index, /if \(!this\.consentStored\) \{\s*return;/)
  assert.match(index, /if \(this\.signedIn && this\.consentStored\)/)
  for (const file of ['privacy-policy.md', 'user-agreement.md']) {
    assert.equal(readFileSync(new URL('../entry/src/main/resources/rawfile/' + file, import.meta.url), 'utf8'),
      readFileSync(new URL('../../docs/' + file, import.meta.url), 'utf8'))
  }
})

test('home displays up to five recent browsing records', () => {
  assert.match(source('components/Browser.ets'), /this\.history\.slice\(0, 5\)/)
})

test('privacy settings have one home and the saved cookie policy is applied before restoring tabs', () => {
  const browser = source('components/Browser.ets')
  const settings = browser.split('  settings() {')[1].split('  private recordBlockedAds(')[0]
  const privacy = browser.split('  privacySettings() {')[1]?.split('  secondaryPage() {')[0] ?? ''
  assert.doesNotMatch(settings, /隐私与数据|阻止跟踪|广告拦截|网站权限|清除浏览数据/)
  assert.match(privacy, /Cookie 安全/)
  for (const title of ['阻止跟踪', '广告拦截', '网站设置', '清除浏览数据']) {
    assert.ok(privacy.includes(title), 'Privacy screen should contain ' + title)
  }
  assert.match(browser, /read\('cookie_policy', 'thirdParty'\)/)
  assert.ok(browser.indexOf('this.applyCookiePolicy(this.cookiePolicy)') < browser.indexOf('this.restoreSession()'))
  assert.match(browser, /putAcceptCookieEnabled\(policy !== 'all'\)/)
  assert.match(browser, /putAcceptThirdPartyCookieEnabled\(policy === 'none'\)/)
})

test('web error background paints the system gesture area without expanding error controls', () => {
  const browser = source('components/Browser.ets')
  const error = browser.split('  webError() {')[1].split('  searchOverlay() {')[0]
  assert.match(error, /backgroundColor\(this\.palette\(\)\.background\)\s*\.expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.BOTTOM\]\)/)
})

test('bookmarks are saved from editable name, URL and folder values and remember the selected folder', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /read\('last_bookmark_folder', ''\)/)
  assert.match(browser, /this\.save\('last_bookmark_folder', parent\)/)
  assert.match(browser, /new PageRecord\(address, title, Date\.now\(\), util\.generateRandomUUID\(\), parent\)/)
  assert.match(browser, /this\.panel = 'addBookmark'/)
  assert.doesNotMatch(browser, /Select\(this\.bookmarkFolderOptions\(\)\)/)
  assert.match(browser, /this\.bookmarkFolderPicker\(\)/)
})

test('native ad block reports persist lifetime totals across all categories including incognito', () => {
  const pane = source('components/WebPane.ets')
  const browser = source('components/Browser.ets')
  const data = source('model/BrowserData.ets')
  assert.match(pane, /\.onAdsBlocked\(/)
  assert.match(pane, /shouldAcceptAdBlockReport\(/)
  assert.doesNotMatch(pane, /blockedResources/)
  assert.match(browser, /details\.adsBlocked\.length/)
  assert.match(browser, /this\.choose\('adReport'\)/)
  assert.match(browser, /累计已拦截次数/)
  assert.match(browser, /ad_block_stats/)
  assert.match(data, /ad_block_stats/)
})

test('site information opens from the address bar and bypasses the bottom sheet', () => {
  const browser = source('components/Browser.ets')
  const address = browser.split('  addressBar(editable: boolean = true) {')[1].split('  @Builder')[0]
  const sheet = browser.split('  sheetContents() {')[1].split('  private setTheme(')[0]
  assert.match(address, /bindPopup\(this\.panel === 'site', this\.sitePopupOptions\(\)\)/)
  assert.match(browser, /options\.placement = Placement\.BottomLeft/)
  assert.doesNotMatch(sheet, /this\.panel === 'site'/)
  assert.match(browser, /this\.panel && this\.panel !== 'webMenu' && this\.panel !== 'site'/)
})

test('bundled EasyList and site-scoped rules are wired into ArkWeb before filtering', () => {
  const rules = readFileSync(new URL('../entry/src/main/resources/rawfile/ad-easylist.txt', import.meta.url), 'utf8')
  assert.match(rules, /^! Title: EasyList$/m)
  const local = readFileSync(new URL('../entry/src/main/resources/rawfile/ad-local.txt', import.meta.url), 'utf8')
  assert.match(local, /^\|\|api\.123169\.xyz\/api\/ads\^\$xmlhttprequest,domain=ippure\.com$/m)
  assert.match(source('model/AdRuleLibrary.ets'), /AdsBlockManager\.setAdsBlockRules/)
  assert.match(source('components/Browser.ets'), /this.adRuleLibrary.apply\(\)/)
})

test('ad reports distinguish blocked resources and hidden slots and reject stale web results', () => {
  const pane = source('components/WebPane.ets')
  const browser = source('components/Browser.ets')
  assert.match(source('model/AdProtection.ets'), /\.ippure-ads/)
  assert.match(pane, /navigationVersion !== version/)
  assert.match(browser, /item\.requests/)
  assert.match(browser, /item\.slots/)
  assert.match(browser, /this\.selected\(\)\.adsHidden/)
})

test('site permission filters refresh their visible rows on every selection and rule edit', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /@State private visiblePermissionRules/)
  assert.match(browser, /selectPermissionFilter\([\s\S]*?refreshPermissionRows\(\)/)
  assert.match(browser, /ForEach\(this\.visiblePermissionRules/)
  assert.match(browser, /this\.permissionFilter === filter/)
})

test('motion sensors and file selection have real ArkWeb policy hooks', () => {
  const browser = source('components/Browser.ets')
  const pane = source('components/WebPane.ets')
  assert.match(browser, /ProtectedResourceType\.SENSOR/)
  assert.match(browser, /ohos\.permission\.ACCELEROMETER/)
  assert.match(browser, /handleFileList\(\[\]\)/)
  assert.match(pane, /\.onShowFileSelector\(/)
})

test('website permission categories open the browser permission detail screen', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /choose\('sitePermissionDetail'\)/)
  assert.match(browser, /this\.screen === 'sitePermissionDetail'\) \{\s*this\.sitePermissionDetail\(\)/)
})

test('default browser registration receives external web links through cold and warm launches', () => {
  const manifest = readFileSync(new URL('../entry/src/main/module.json5', import.meta.url), 'utf8')
  const ability = source('entryability/EntryAbility.ets')
  const browser = source('components/Browser.ets')
  assert.match(manifest, /entity\.system\.browsable[\s\S]*ohos\.want\.action\.viewData[\s\S]*"scheme": "http"[\s\S]*"scheme": "https"/)
  assert.match(ability, /onCreate\(want: Want\)[\s\S]*onNewWant\(want: Want\)/)
  assert.match(ability, /isWebAddress\(address\)/)
  assert.match(browser, /@Watch\('openPendingBrowserLink'\)/)
  assert.match(browser, /isDefaultApplication\(defaultAppManager.ApplicationType.BROWSER\)/)
})

test('pages opened from a blank home tab keep Back enabled and return to home at stack start', () => {
  const data = source('model/BrowserData.ets')
  const browser = source('components/Browser.ets')
  assert.match(data, /openedFromHome: boolean = false;/)
  assert.match(browser, /if \(openingBlank\) \{\s*tab\.openedFromHome = true;\s*this\.webCanGoBack = true;/)
  assert.match(browser, /this\.webCanGoBack = tab\.canBack \|\| \(tab\.openedFromHome && !!tab\.address\);/)
  assert.match(browser, /this\.webCanGoBack = canBack \|\| \(current\.openedFromHome && !!current\.source\);/)
  assert.match(browser, /private returnTabToHome\(tab: BrowserTab\): void \{[\s\S]*?tab\.source = '';[\s\S]*?tab\.openedFromHome = false;[\s\S]*?this\.screen = 'home';/)
  assert.match(browser, /if \(command === 'back' && tab\.openedFromHome\) \{\s*this\.returnTabToHome\(tab\);\s*return true;/)
})
