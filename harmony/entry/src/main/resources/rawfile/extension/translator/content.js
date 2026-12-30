// 网页里的一半：只收集、写回和恢复文字，不联网，不主动发消息。什么时候做、送出多少由 background.js 决定。
// 与网页在同一个环境里，所以状态只放在这个闭包里，后台也不相信这里回过去的内容。
(() => {
  'use strict'
  const MAX_CHARS = 5000
  const WAIT_MS = 1500
  // option 没有 value 时提交的就是它的文字，改了会影响表单
  const SKIPPED = 'script,style,noscript,textarea,code,pre,[contenteditable]:not([contenteditable="false"]),' +
    '[translate="no"],.notranslate,option:not([value])'
  // 每个文档不同，后台用它认出网页已经换了
  const token = Date.now().toString(36) + Math.random().toString(36).slice(2)
  let items = []
  let ids = new WeakMap()
  let observer = null
  let dirty = false

  const collect = maxTotal => {
    const texts = []
    let total = 0
    let truncated = false
    if (!document.body) return { texts, truncated }
    if (!observer) {
      observer = new MutationObserver(() => { dirty = true })
      observer.observe(document.body, { childList: true, characterData: true, subtree: true,
        attributes: true, attributeFilter: ['class', 'style', 'hidden'] })
    }
    dirty = false
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const last = ids.get(node)
      if (last !== undefined && items[last].translated !== null && node.nodeValue === items[last].translated) continue
      const source = node.nodeValue
      const text = source.replace(/\s+/g, ' ').trim()
      if (!/[A-Za-z]{2}/.test(text) || /[\u3040-\u30ff\u3400-\u9fff]/.test(text)) continue
      const parent = node.parentElement
      if (!parent || parent.closest(SKIPPED) || !parent.getClientRects().length) continue
      if (text.length > MAX_CHARS) {
        truncated = true
        continue
      }
      total += text.length
      if (total > maxTotal) {
        truncated = true
        break
      }
      texts.push([items.length, text])
      ids.set(node, items.length)
      items.push({ node, source, translated: null })
    }
    return { texts, truncated }
  }

  const apply = (given, translations) => {
    given.forEach((id, index) => {
      const item = items[id]
      if (!item || !item.node.isConnected || item.node.nodeValue !== item.source) return
      item.translated = item.source.match(/^\s*/)[0] + translations[index] + item.source.match(/\s*$/)[0]
      item.node.nodeValue = item.translated
    })
  }

  const restore = () => {
    if (observer) observer.disconnect()
    observer = null
    dirty = false
    items.forEach(item => {
      if (item.translated !== null && item.node.nodeValue === item.translated) item.node.nodeValue = item.source
    })
    items = []
    ids = new WeakMap()
  }

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (message.type === 'hello') {
      respond({ token, shown: items.some(item => item.translated !== null) })
    } else if (message.token !== token) {
      respond({ token })
    } else if (message.type === 'collect') {
      try {
        const page = collect(message.max)
        respond({ token, truncated: page.truncated, texts: page.texts })
      } catch {
        // 网页改过 DOM 接口时照样回复，后台按失败处理
        respond({ token })
      }
    } else if (message.type === 'apply') {
      apply(message.ids, message.texts)
      respond({ token })
    } else if (message.type === 'restore') {
      restore()
      respond({ token })
    } else if (message.type === 'wait') {
      // 跟进的间隔在显示中的网页里计时：后台页面是隐藏的，计时器会被放慢
      setTimeout(() => respond({ token, dirty }), WAIT_MS)
      return true
    }
  })
})()
