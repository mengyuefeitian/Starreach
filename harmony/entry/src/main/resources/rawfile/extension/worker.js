// 后台页面里补上 service worker 才有的对象，在垫片之后、扩展脚本之前运行。约定见 BackgroundPage.ets。
// script：后台脚本的地址；scope：扩展根地址；imported：已经提前加载的地址；
// isNew：首次安装或刚更新，要触发 install、activate；isModule：后台是 module。
// fetch、push 等事件可以监听，不会触发。
(function (options) {
  'use strict'
  const { script, scope, imported, isNew, isModule } = options
  const W = window
  const refused = name => () => Promise.reject(new TypeError(name + ' is not supported.'))

  W.importScripts = (...names) => {
    if (isModule) throw new TypeError('Module scripts do not support importScripts().')
    for (const name of names) {
      const address = new URL(name, script).href
      if (!imported.includes(address)) throw new DOMException('The script at ' + address + ' could not be loaded.', 'NetworkError')
    }
  }
  W.skipWaiting = () => Promise.resolve()
  W.serviceWorker = { scriptURL: script, state: 'activated', addEventListener() {}, removeEventListener() {} }
  W.clients = {
    claim: () => Promise.resolve(),
    get: () => Promise.resolve(undefined),
    matchAll: () => Promise.resolve([]),
    openWindow: url => W.chrome.tabs.create({ url: String(url) }).then(() => null)
  }
  W.registration = {
    scope, active: W.serviceWorker, installing: null, waiting: null,
    getNotifications: () => Promise.resolve([]), showNotification: refused('showNotification'),
    update: () => Promise.resolve(W.registration), unregister: () => Promise.resolve(false),
    addEventListener() {}, removeEventListener() {}
  }

  // 等 waitUntil 的结果，失败也继续：没有别的版本可以退回
  const run = type => {
    const waits = []
    const event = new Event(type)
    event.waitUntil = wait => { waits.push(wait) }
    try {
      if (typeof W['on' + type] === 'function') W['on' + type](event)
    } catch (error) { setTimeout(() => { throw error }) }
    W.dispatchEvent(event)
    return Promise.allSettled(waits)
  }
  if (isNew) W.addEventListener('DOMContentLoaded', () => { run('install').then(() => run('activate')) }, { once: true })
})
