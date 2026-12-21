import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, ets), 'utf8')

test('incognito home implements dark gradient, hero, search, exit, and status cards', () => {
  const incognito = source('components/IncognitoHome.ets')
  assert.match(incognito, /linearGradient\(\{[\s\S]*?#0C0D14[\s\S]*?#141524[\s\S]*?#0D0E17/)
  assert.match(incognito, /隐私会话已隔离/)
  assert.match(incognito, /this\.trackingProtection \? '追踪器拦截已启用' : '追踪器拦截已关闭'/)
  assert.match(incognito, /无痕浏览/)
  assert.match(incognito, /网站会话已隔离，历史和标签预览仅保留在本机/)
  assert.match(incognito, /onClick\(\(\) => this\.onSearch\(\)\)/)
  assert.match(incognito, /onClick\(\(\) => this\.onExit\(\)\)/)
  assert.match(incognito, /会话完全隔离/)
  assert.match(incognito, /Cookie 退出清除/)
  assert.match(incognito, /本地预览保留/)
  assert.match(incognito, /this\.trackingProtection \? '防追踪已开启' : '防追踪已关闭'/)
  assert.match(incognito, /this\.trackingProtection \? 4 : 3/)
  assert.doesNotMatch(incognito, /语音搜索|扫一扫/)
})

test('incognito home adapts status cards and boundary details by wide breakpoint', () => {
  const incognito = source('components/IncognitoHome.ets')
  assert.match(incognito, /if \(this\.wide\)[\s\S]*?Row\(\{ space: 14 \}\)/)
  assert.match(incognito, /Column\(\{ space: 10 \}\)[\s\S]*?Row\(\{ space: 10 \}\)/)
  assert.match(incognito, /了解无痕模式的隐私边界与说明/)
  assert.match(incognito, /不会保存的数据/)
  assert.match(incognito, /仍可能可见的信息/)
  assert.match(incognito, /minHeight: 48/)
  assert.match(incognito, /accessibilitySelected\(this\.infoExpanded\)/)
})

test('browser mounts IncognitoHome and keeps dark bottom navigation and safe area in light theme', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /import \{ IncognitoHome \} from '\.\/IncognitoHome'/)
  assert.match(browser, /IncognitoHome\(\{[\s\S]*?wide: this\.wide[\s\S]*?trackingProtection: this\.trackingProtection/)
  assert.match(browser, /onSearch: \(\) => this\.search\(\)/)
  assert.match(browser, /onExit: \(\) => this\.activate\(this\.ordinarySelection\(\)\)/)
  assert.match(browser, /onOpenPrivacy: \(\) => this\.choose\('privacy'\)/)
  assert.match(browser, /GlassSurface\(\{ dark: this\.incognitoHomeActive\(\) \|\| this\.palette\(\) === dark \}\)/)
  assert.match(browser, /this\.incognitoHomeActive\(\) \?\s*'#0C0D14'/)
})
