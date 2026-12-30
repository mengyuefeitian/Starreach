import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/', import.meta.url)
const source = path => readFileSync(new URL(path, root), 'utf8')

test('site badges distinguish verified HTTPS, plain HTTP, warnings and unknown HTTPS', async () => {
  const model = source('model/SiteConnection.ets').replace(/export enum (\w+) \{([^}]+)\}/g, (_, name, body) =>
    'export const ' + name + ' = ' + JSON.stringify(Object.fromEntries(body.trim().split(/,\s*/).map(
      (member, index) => [member, index]))));
  const { certificateRejected, siteConnection, ConnectionSignal, ConnectionState } =
    await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(model)))

  assert.equal(siteConnection('https://example.com', ConnectionSignal.Verified), ConnectionState.Encrypted)
  assert.equal(siteConnection('https://example.com', ConnectionSignal.Unconfirmed), ConnectionState.Unconfirmed)
  assert.equal(siteConnection('http://example.com', ConnectionSignal.Verified), ConnectionState.Plaintext)
  assert.equal(siteConnection('https://example.com', ConnectionSignal.Warning), ConnectionState.Warning)
  assert.equal(siteConnection('https://example.com', ConnectionSignal.Rejected), ConnectionState.Rejected)
  assert.equal(siteConnection('http://example.com', ConnectionSignal.Rejected), ConnectionState.Rejected)
  assert.equal(certificateRejected(-202), true)
  assert.equal(certificateRejected(-201), true)
  assert.equal(certificateRejected(-105), false)
  assert.equal(certificateRejected(-219), false)
})

test('address editing opens empty and tab management puts its search control in the header', () => {
  const browser = source('components/Browser.ets')
  assert.match(browser, /private search\(\): void \{\s*this.query = '';/)
  const tabs = browser.slice(browser.indexOf('  tabsPage()'), browser.indexOf('  profile()'))
  assert.match(tabs, /sys\.symbol\.magnifyingglass/)
  assert.match(browser.split("tabManagerActions() {")[1].split("@Builder")[0], /sys\.symbol\.plus/)
  assert.doesNotMatch(tabs, /filterInput\('搜索标签页'\)/)
})

// Node 只能去掉类型，enum 要先换成普通对象
const loadExceptions = async () => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(
  source('model/SiteConnection.ets').replace(/export enum (\w+) \{([^}]+)\}/g, 'export const $1 = {};'))))

test('an allowed certificate error covers that host, port, error and certificate only', async () => {
  const { CertificateExceptions, certificateReason } = await loadExceptions()
  const allowed = new CertificateExceptions()
  allowed.allow('https://Expired.Example.com/a?x=1', 2, 'cert-1')

  assert.equal(allowed.allows('https://expired.example.com/style.css', 2, 'cert-1'), true)
  assert.equal(allowed.allows('wss://expired.example.com:443/socket', 2, 'cert-1'), true)
  assert.equal(allowed.covers('https://user@expired.example.com/b'), true)
  assert.equal(allowed.allows('https://expired.example.com/', 3, 'cert-1'), false)
  assert.equal(allowed.allows('https://expired.example.com/', 2, 'cert-2'), false)
  assert.equal(allowed.allows('https://expired.example.com:8443/', 2, 'cert-1'), false)
  assert.equal(allowed.allows('https://other.example.com/', 2, 'cert-1'), false)
  assert.equal(allowed.covers('http://expired.example.com/'), false)

  allowed.allow('file:///data/a.html', 2, 'cert-1')
  assert.equal(allowed.covers('file:///data/a.html'), false)

  assert.match(certificateReason(2), /过期/)
  assert.match(certificateReason(1), /网址/)
  assert.match(certificateReason(3), /不受信任/)
  assert.notEqual(certificateReason(0), '')
})

// 引擎的无痕记录清不掉，会一直留到应用退出，所以无痕里从不放行
test('private tabs never accept a bad certificate', () => {
  const pane = source('components/WebPane.ets')
  const handler = pane.split('.onSslErrorEvent(')[1].split('.onRenderExited(')[0]
  assert.match(handler, /!this\.tab\.privateMode &&[\s\S]*certificateExceptions\.allows\([\s\S]*handleConfirm\(\)/)
  assert.match(handler, /this\.tab\.certificateUrl = certificate && !this\.tab\.privateMode \? event\.url : '';/)
  assert.match(source('components/Browser.ets'), /无痕标签不能继续访问/)
})

test('a rejected certificate can be let through only from the warning, and never fills passwords', () => {
  const source = path => readFileSync(new URL('../entry/src/main/ets/' + path, import.meta.url), 'utf8')
  const pane = source('components/WebPane.ets')
  const handler = pane.split('.onSslErrorEvent(')[1].split('.onRenderExited(')[0]
  assert.match(handler, /if \(this\.isStale\(\)\) \{\s*event\.handler\.handleCancel\(\);\s*return;/)
  assert.match(handler, /certificateExceptions\.allows\([\s\S]*?\)\) \{\s*event\.handler\.handleConfirm\(\);/)
  assert.equal(pane.split('handleConfirm()').length - 1, 1)
  assert.match(pane.split('private injectPasswordScript(')[1].split('\n  }')[0], /certificateExceptions\.covers\(/)
  assert.match(pane, /\.enableAutoFill\([^\n]*\n?[^\n]*certificateExceptions\.covers\(/)
  assert.match(pane.split('private updateConnection(')[1].split('\n  }')[0], /certificateExceptions\.covers\(/)
  const browser = source('components/Browser.ets')
  assert.match(browser, /仍要访问（仅本次）/)
  assert.match(browser.split('private proceedPastCertificate(')[1].split('\n  }')[0], /certificateExceptions\.allow\([\s\S]*this\.go\(url\)/)
  assert.doesNotMatch(browser, /证书错误始终阻止/)
})

test('the certificate details outlive the error page\'s own page-begin and network error', () => {
  const pane = source('components/WebPane.ets')
  // 系统的顺序：证书错误回调、页面开始、网络错误回调
  assert.doesNotMatch(pane.split('.onPageBegin(')[1].split('.onPageEnd(')[0], /certificate/i)
  const failed = pane.split('.onErrorReceive(')[1].split('.onHttpErrorReceive(')[0]
  assert.match(failed, /if \(!rejected \|\| this\.tab\.certificateUrl !== event\.request\.getRequestUrl\(\)\) \{\s*this\.tab\.certificateUrl = '';/)
  assert.doesNotMatch(pane.split('private schedulePageError(')[1].split('\n  }')[0], /certificateUrl/)
})

test('an allowance only follows the page the user is actually on', async () => {
  const { sameSecureOrigin } = await loadExceptions()
  assert.equal(sameSecureOrigin('https://bad.example/a', 'https://BAD.example:443/x.js'), true)
  assert.equal(sameSecureOrigin('https://bad.example/a', 'wss://bad.example/socket'), true)
  assert.equal(sameSecureOrigin('https://other.example/', 'https://bad.example/x.js'), false)
  assert.equal(sameSecureOrigin('https://bad.example:8443/', 'https://bad.example/x.js'), false)
  assert.equal(sameSecureOrigin('http://bad.example/', 'https://bad.example/x.js'), false)
  assert.equal(sameSecureOrigin('', ''), false)
  const pane = source('components/WebPane.ets')
  assert.match(pane, /\(event\.isMainFrame \|\| sameSecureOrigin\(this\.tab\.address, event\.url\)\) &&\s*certificateExceptions\.allows\(/)
})

test('autofill is turned off by observed tab state before the excepted page loads', () => {
  assert.match(source('model/BrowserData.ets'), /certificateExcepted: boolean = false;/)
  assert.match(source('components/WebPane.ets'), /\.enableAutoFill\([^\n]*\n?[^\n]*!this\.tab\.certificateExcepted/)
  const proceed = source('components/Browser.ets').split('private proceedPastCertificate()')[1].split('\n  }')[0]
  assert.match(proceed, /tab\.certificateExcepted = true;[\s\S]*this\.go\(url\)/)
})

test('the second confirmation does not carry over to another tab or certificate', () => {
  assert.match(source('components/Browser.ets'), /private certificateKey\(\)[\s\S]{0,200}tab\.id[\s\S]{0,80}tab\.certificate\b/)
})

test('the engine is not left remembering an accepted certificate', () => {
  // ArkWeb 按主机记住放行，不分端口，也不分是哪个页面引用的
  const pane = source('components/WebPane.ets')
  assert.match(pane, /event\.handler\.handleConfirm\(\);\s*this\.forgetEngineCertificates\(\);/)
  assert.match(pane.split('private forgetEngineCertificates()')[1].split('\n  }')[0], /clearSslCache\(\)/)
  assert.match(pane.split('.onPageEnd(')[1].split('.on')[0], /this\.forgetEngineCertificates\(\)/)
})

test('an accepted page shows as insecure while it is still loading', () => {
  const derived = source('components/Browser.ets').split('private currentConnection()')[1].split('\n  }')[0]
  assert.match(derived, /!tab\.privateMode && certificateExceptions\.covers\(tab\.address\)[\s\S]*ConnectionSignal\.Rejected/)
})
