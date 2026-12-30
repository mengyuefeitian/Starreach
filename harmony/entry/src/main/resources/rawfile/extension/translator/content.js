// 网页里的一半：只收集、写回和恢复文字，不联网。什么时候做、送出多少由 background.js 决定。
// 主动发的消息只有一种：开了自动翻译时，告诉后台这个网页已经打开并且看得见。
// 与网页在同一个环境里，所以状态只放在这个闭包里，后台也不相信这里回过去的内容。
(() => {
  'use strict'
  const MAX_CHARS = 5000
  const WAIT_MS = 1500
  const SAMPLE_CHARS = 5000
  const HAN = /\p{Script=Han}/u
  const KANA = /[\p{Script=Hiragana}\p{Script=Katakana}]/u
  const HANGUL = /\p{Script=Hangul}/u
  const CYRILLIC = /\p{Script=Cyrillic}{2}/u
  const isChinese = text => HAN.test(text) && !KANA.test(text) && !HANGUL.test(text)
  const isLatin = text => /\p{Script=Latin}{2}/u.test(text) && !HAN.test(text) && !KANA.test(text) && !HANGUL.test(text)
  // 各语言的文字长什么样
  const WRITTEN = {
    __proto__: null,
    'zh-Hans': isChinese,
    'zh-Hant': isChinese,
    ja: text => KANA.test(text) || (HAN.test(text) && !HANGUL.test(text)),
    ko: text => HANGUL.test(text),
    ru: text => CYRILLIC.test(text),
    en: isLatin,
    fr: isLatin,
    de: isLatin
  }
  // 不知道网页语言时，一眼看得出已经是目标语言的文字不送。拉丁字母分不出语种，照送
  const ALREADY = {
    __proto__: null,
    'zh-Hans': isChinese,
    'zh-Hant': isChinese,
    ja: text => KANA.test(text),
    ko: WRITTEN.ko,
    ru: WRITTEN.ru
  }
  const wanted = (text, from, to) => {
    if (WRITTEN[from]) return WRITTEN[from](text)
    if (!/\p{L}{2}/u.test(text) && !HAN.test(text) && !KANA.test(text) && !HANGUL.test(text)) return false
    return !(ALREADY[to] && ALREADY[to](text))
  }
  // option 没有 value 时提交的就是它的文字，改了会影响表单
  const SKIPPED = 'script,style,noscript,textarea,code,pre,[contenteditable]:not([contenteditable="false"]),' +
    '[translate="no"],.notranslate,option:not([value])'
  // 每个文档不同，后台用它认出网页已经换了
  const token = Date.now().toString(36) + Math.random().toString(36).slice(2)
  let items = []
  let ids = new WeakMap()
  let observer = null
  let dirty = false
  // 用户在这个网页上点过“显示原文”，之后不再自动翻译它
  let kept = false
  let asked = false

  const readable = node => {
    const parent = node.parentElement
    return parent && !parent.closest(SKIPPED) && parent.getClientRects().length > 0
  }

  // 给后台判断网页语言用，只在本机处理
  const sample = () => {
    let text = ''
    if (!document.body) return text
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node && text.length < SAMPLE_CHARS; node = walker.nextNode()) {
      const words = node.nodeValue.replace(/\s+/g, ' ').trim()
      if (words && readable(node)) text += words + ' '
    }
    return text.slice(0, SAMPLE_CHARS)
  }

  const announce = async () => {
    if (asked || document.visibilityState !== 'visible') return
    asked = true
    try {
      const { settings } = await chrome.storage.local.get('settings')
      const reply = settings?.auto === true ? await chrome.runtime.sendMessage({ type: 'ready' }) : undefined
      if (reply?.done !== true) asked = false
    } catch {
      asked = false
    }
  }

  const collect = (maxTotal, from, to) => {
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
      if (!wanted(text, from, to) || !readable(node)) continue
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
      respond({ token, kept, shown: items.some(item => item.translated !== null) })
    } else if (message.token !== token) {
      respond({ token })
    } else if (message.type === 'sample') {
      try {
        respond({ token, sample: sample(), lang: String(document.documentElement?.lang ?? '').slice(0, 35) })
      } catch {
        respond({ token })
      }
    } else if (message.type === 'collect') {
      try {
        const page = collect(message.max, message.from, message.to)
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
      kept = true
      respond({ token })
    } else if (message.type === 'wait') {
      // 跟进的间隔在显示中的网页里计时：后台页面是隐藏的，计时器会被放慢
      setTimeout(() => respond({ token, dirty }), WAIT_MS)
      return true
    }
  })

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', announce)
  else announce()
  document.addEventListener('visibilitychange', announce)
})()
