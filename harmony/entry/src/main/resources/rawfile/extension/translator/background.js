// 决定什么时候翻译、送出多少，联网翻译。流程与应用内置的 model/PageTranslation.ets 相同。
//
// 网页有敌意，能冒充页面脚本：runtime.onMessage 只认“网页打开了”这一种消息，要不要翻译、翻成什么
// 由扩展自己的设置决定（网页改不了设置）；向网页要来的文字按上限检查。联网只访问 endpoint()。
'use strict'

// Edge 浏览器内部使用的翻译接口，非公开接口，可能随时变更或停用
// from 为空时由接口自己判断
const endpoint = (from, to) =>
  `https://edge.microsoft.com/translate/translatetext?from=${from}&to=${to}&isEnterpriseClient=false`
// 可选的语言，与 options.js 一致
const LANGUAGES = ['zh-Hans', 'zh-Hant', 'en', 'ko', 'ja', 'ru', 'fr', 'de']
const SAMPLE_CHARS = 5000
// 网页文字少于这么多时多半还没加载完，过一会儿再看
const SHORT_PAGE = 200
const AUTO_TRIES = 5
// 一个标签页每分钟最多自动翻译这么多次：网页能冒充页面脚本反复说“打开了”
const AUTO_RUNS = 10
const AUTO_WINDOW_MS = 60000
const MAX_ITEMS = 100
const MAX_CHARS = 5000
// 单页最多送出的字符数
const MAX_TOTAL = 100000
const PARALLEL = 3
const FOLLOW_TOTAL = 500000
// 连续这么多轮全部失败（多半是断网）就停止跟进
const FOLLOW_FAILED_PASSES = 3
const FOLLOW_MS = 1500
const TIMEOUT_MS = 28000

// 标签页编号 → 正在翻译或显示着译文的网页
const pages = new Map()
// 正在处理点击的标签页
const opening = new Set()
// 正在问话的自动翻译文档，和每个标签页最近几次自动翻译的时间
const arriving = new Set()
const recent = new Map()
// 标签页编号 → 叫醒因为切走而停下的跟进
const parked = new Map()

const report = (tabId, state) => {
  chrome.action.setTitle({ tabId, title: state }).catch(() => {})
}

// 自动翻译的状态带 auto: 前缀，译完时带上目标语言
const tell = (page, state) =>
  report(page.tabId, (page.auto ? 'auto:' : '') + state + (state === 'done' ? ':' + page.to : ''))

const settingsOf = value => ({
  auto: value?.auto === true,
  target: LANGUAGES.includes(value?.target) ? value.target : 'zh-Hans',
  sources: Array.isArray(value?.sources) ? LANGUAGES.filter(code => value.sources.includes(code)) : ['en']
})

const readSettings = async () => {
  try {
    return settingsOf((await chrome.storage.local.get('settings')).settings)
  } catch {
    return settingsOf(undefined)
  }
}

const isTraditional = tag => /^zh\b.*\b(hant|tw|hk|mo)\b/i.test(tag)

// 语言标记换成可选语言里的一个，不在里面的返回空
const languageOf = tag => {
  const main = String(tag ?? '').split(/[-_]/)[0].toLowerCase()
  if (main === 'zh') return isTraditional(tag) ? 'zh-Hant' : 'zh-Hans'
  return LANGUAGES.includes(main) ? main : ''
}

// 只发给点菜单时的那个网页文档，换了页就收不到
const send = (tabId, documentId, message) => chrome.tabs.sendMessage(tabId, message, { frameId: 0, documentId })

const isCurrent = page => pages.get(page.tabId) === page && !page.gone

const isActive = async page => (await chrome.tabs.get(page.tabId)).active === true

// 发给这个网页的内容脚本。网页换了或关了就记下 gone
const ask = async (page, message) => {
  try {
    const reply = await send(page.tabId, page.documentId, { ...message, token: page.token })
    if (reply && reply.token === page.token) return reply
  } catch {}
  page.gone = true
  throw new Error('The page is gone')
}

// 网页能冒充内容脚本回复，超出上限或格式不对就整个不要
const collected = (reply, maxTotal) => {
  const items = []
  let total = 0
  if (!Array.isArray(reply.texts)) throw new Error('Unexpected reply')
  for (const pair of reply.texts) {
    const id = Array.isArray(pair) ? pair[0] : undefined
    const text = Array.isArray(pair) ? pair[1] : undefined
    if (!Number.isSafeInteger(id) || id < 0 || typeof text !== 'string' || text === '' || text.length > MAX_CHARS) {
      throw new Error('Unexpected reply')
    }
    total += text.length
    if (total > maxTotal) throw new Error('Too much text')
    items.push({ id, text })
  }
  return { items, truncated: reply.truncated === true }
}

const batches = items => {
  const result = []
  let current = []
  let size = 0
  for (const item of items) {
    if (current.length && (current.length >= MAX_ITEMS || size + item.text.length > MAX_CHARS)) {
      result.push(current)
      current = []
      size = 0
    }
    current.push(item)
    size += item.text.length
  }
  if (current.length) result.push(current)
  return result
}

const parseTranslations = (body, expected) => {
  const list = JSON.parse(body)
  if (!Array.isArray(list) || list.length !== expected) throw new Error('Unexpected response')
  return list.map(item => {
    const text = item?.translations?.[0]?.text
    if (typeof text !== 'string') throw new Error('Unexpected response')
    return text
  })
}

const translate = async (texts, page) => {
  const response = await fetch(endpoint(page.from, page.to), {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(texts),
    credentials: 'omit',
    redirect: 'error',
    signal: AbortSignal.timeout(TIMEOUT_MS)
  })
  if (!response.ok) throw new Error('Translation failed: ' + response.status)
  return parseTranslations(await response.text(), texts.length)
}

// 收集一次页面上尚未翻译的文字，分批送出并写回；canSend 为假时停止送出
const translatePass = async (page, canSend, maxTotal) => {
  const found = collected(await ask(page, { type: 'collect', max: maxTotal, from: page.from, to: page.to }), maxTotal)
  const pass = { found: found.items.length, truncated: found.truncated, failed: 0, succeeded: 0, stale: false }
  const groups = batches(found.items)
  for (let start = 0; start < groups.length; start += PARALLEL) {
    if (!await canSend()) {
      pass.stale = true
      return pass
    }
    const round = groups.slice(start, start + PARALLEL)
    const failedBefore = pass.failed
    await Promise.all(round.map(async group => {
      // 同一轮里前面的请求可能已经让页面停用，这一组就不再送出
      if (!await canSend()) return
      try {
        const source = group.map(item => item.text)
        page.sent += source.reduce((size, text) => size + text.length, 0)
        const texts = await translate(source, page)
        if (await canSend()) await ask(page, { type: 'apply', ids: group.map(item => item.id), texts })
        pass.succeeded++
      } catch {
        pass.failed++
      }
    }))
    // 整轮都失败多半是断网或接口停用，不再继续发送
    if (pass.failed - failedBefore === round.length) break
  }
  if (!await canSend()) pass.stale = true
  return pass
}

// 网页用的是什么语言。只在本机判断；length 是看到了多少文字
const look = async page => {
  const reply = await ask(page, { type: 'sample' })
  const sample = typeof reply.sample === 'string' ? reply.sample.slice(0, SAMPLE_CHARS) : ''
  const found = sample ? await chrome.i18n.detectLanguage(sample).catch(() => undefined) : undefined
  const guess = found?.isReliable ? found.languages?.[0]?.language : ''
  const declared = typeof reply.lang === 'string' ? reply.lang : ''
  let language = languageOf(guess || declared)
  if (language === 'zh-Hans' && isTraditional(declared)) language = 'zh-Hant'
  // reliable 为假时 language 只是网页自己声明的，不能凭它自动上传
  return { language, length: sample.length, reliable: Boolean(guess) }
}

const translatePage = async page => {
  if (!page.auto) {
    const { language } = await look(page)
    if (!isCurrent(page)) return 'stale'
    page.from = language === page.to ? '' : language
  }
  // 自动翻译只在看得见时送出：切走了停在这里，回来接着送没送完的
  const canSend = async () => isCurrent(page) && (!page.auto || await isActive(page))
  const pass = { found: 0, failed: 0, succeeded: 0, truncated: false, stale: false }
  while (true) {
    const round = await translatePass(page, canSend, MAX_TOTAL)
    pass.found += round.found
    pass.failed += round.failed
    pass.succeeded += round.succeeded
    pass.truncated = round.truncated
    pass.stale = round.stale
    if (!round.stale || !page.auto || !isCurrent(page)) break
    await untilShown(page)
    if (!isCurrent(page)) break
  }
  if (pass.stale) return 'stale'
  if (pass.found === 0) return pass.truncated ? 'toolong' : 'empty'
  if (pass.failed > 0) return pass.succeeded === 0 ? 'failed' : 'partial'
  return pass.truncated ? 'truncated' : 'done'
}

const wake = tabId => {
  const resume = parked.get(tabId)
  parked.delete(tabId)
  if (resume) resume()
}

// 切走的标签页停在这里，不向网页发任何消息，切回来（或关闭）时继续
const untilShown = async page => {
  while (isCurrent(page)) {
    // 先登记再查询，中间切回来的事件不会漏掉
    const resumed = new Promise(resolve => parked.set(page.tabId, resolve))
    if (await isActive(page)) return
    await resumed
  }
}

// 页面显示译文期间，网页新增或改动的英文继续翻译；每轮前先等待，仅在页面有变化时收集。
// 切到了别的标签时暂停：不收集也不发请求，回来后补上没送完的部分
const followPage = async page => {
  let failedPasses = 0
  let retry = false
  const canSend = async () => isCurrent(page) && await isActive(page)
  while (true) {
    await untilShown(page)
    if (!isCurrent(page)) return
    const asked = Date.now()
    const { dirty } = await ask(page, { type: 'wait' })
    // 马上就回来的是网页冒充的回复，自己再等一次，免得空转
    if (Date.now() - asked < FOLLOW_MS / 2) await new Promise(resolve => setTimeout(resolve, FOLLOW_MS))
    if (!isCurrent(page) || page.sent >= FOLLOW_TOTAL) return
    if (!await isActive(page)) continue
    if (!retry && dirty !== true) continue
    // 关掉自动翻译或去掉这种语言后，自动翻译的网页不再继续送出
    if (page.auto) {
      const settings = await readSettings()
      if (!settings.auto || !settings.sources.includes(page.from)) return
    }
    retry = false
    const pass = await translatePass(page, canSend, Math.min(MAX_TOTAL, FOLLOW_TOTAL - page.sent))
    if (!isCurrent(page)) return
    if (pass.stale) {
      // 只可能是中途切走了标签：没送完的留到回来再收集
      retry = true
      continue
    }
    if (pass.failed > 0 && pass.succeeded === 0) {
      failedPasses++
      if (failedPasses >= FOLLOW_FAILED_PASSES) return
    } else {
      failedPasses = 0
    }
    // 失败的或因长度限制没收完的，下一轮即使页面没变也再收集一次
    retry = pass.failed > 0 || (pass.truncated && pass.found > 0)
  }
}

// 中途断了：放掉这个标签页，下次点击重新开始。网页还是原来那个就告诉用户，换了页的不提示
const abandon = async page => {
  if (pages.get(page.tabId) !== page) return
  pages.delete(page.tabId)
  const hello = await send(page.tabId, page.documentId, { type: 'hello' }).catch(() => undefined)
  if (hello?.token === page.token && !pages.has(page.tabId)) tell(page, 'error')
}

const run = async page => {
  tell(page, 'translating')
  let result
  try {
    result = await translatePage(page)
  } catch {
    result = isCurrent(page) ? 'error' : 'stale'
  }
  // 自动翻译的结果按标签页记到应用里，报之前确认网页还是原来那个
  if (page.auto && result !== 'stale') {
    const hello = await send(page.tabId, page.documentId, { type: 'hello' }).catch(() => undefined)
    if (hello?.token !== page.token) result = 'stale'
  }
  if (result === 'stale') {
    await abandon(page)
    return
  }
  if (result !== 'done' && result !== 'truncated' && result !== 'partial') {
    pages.delete(page.tabId)
    tell(page, result)
    return
  }
  page.shown = true
  page.running = false
  tell(page, result)
  // 网页已关闭或换掉时静默结束
  await followPage(page).catch(() => {})
}

// 菜单点击：没有译文时翻译，有译文时显示原文
const clicked = async (tabId, documentId) => {
  let hello
  try {
    hello = await send(tabId, documentId, { type: 'hello' })
  } catch {}
  if (!hello || typeof hello.token !== 'string') {
    // 启用扩展之前打开的网页里没有内容脚本
    pages.delete(tabId)
    report(tabId, 'unready')
    return
  }
  const { target } = await readSettings()
  const known = pages.get(tabId)
  const same = known !== undefined && known.token === hello.token
  // 自动翻译还在看网页语言时，点菜单直接改为手动翻译
  if (same && known.running && !known.probing) {
    report(tabId, 'busy')
    return
  }
  if (hello.shown === true || (same && known.shown)) {
    pages.delete(tabId)
    await send(tabId, documentId, { type: 'restore', token: hello.token })
    report(tabId, 'restored')
    return
  }
  const page = newPage(tabId, documentId, hello.token, target)
  pages.set(tabId, page)
  run(page)
}

const newPage = (tabId, documentId, token, to) =>
  ({ tabId, documentId, token, to, from: '', auto: false, probing: false, running: true, shown: false, gone: false, sent: 0 })

// 自动翻译：网页语言在所选语言里才翻译。刚打开时文字可能还不全，隔一会儿再看几次
const probe = async (page, sources) => {
  try {
    for (let i = 0; i < AUTO_TRIES; i++) {
      if (i > 0) await ask(page, { type: 'wait' })
      await untilShown(page)
      if (!isCurrent(page)) break
      const { language, length, reliable } = await look(page)
      if (!isCurrent(page)) break
      if (reliable && language !== page.to && sources.includes(language)) {
        page.from = language
        page.probing = false
        await run(page)
        return
      }
      if (reliable && length >= SHORT_PAGE) break
    }
  } catch {}
  if (pages.get(page.tabId) === page) pages.delete(page.tabId)
}

const allowedAgain = tabId => {
  const now = Date.now()
  const times = (recent.get(tabId) ?? []).filter(time => now - time < AUTO_WINDOW_MS)
  const allowed = times.length < AUTO_RUNS
  recent.set(tabId, allowed ? [...times, now] : times)
  return allowed
}

// 内容脚本说网页打开了
const arrived = async (tabId, documentId) => {
  const settings = await readSettings()
  if (!settings.auto || arriving.has(documentId)) return
  arriving.add(documentId)
  try {
    const hello = await send(tabId, documentId, { type: 'hello' })
    if (typeof hello?.token !== 'string' || hello.shown === true || hello.kept === true) return
    // 问话期间点了菜单的，交给菜单
    if (opening.has(tabId) || pages.get(tabId)?.token === hello.token || !allowedAgain(tabId)) return
    const page = { ...newPage(tabId, documentId, hello.token, settings.target), auto: true, probing: true }
    pages.set(tabId, page)
    probe(page, settings.sources)
  } finally {
    arriving.delete(documentId)
  }
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (message?.type !== 'ready' || sender.frameId !== 0 || !sender.tab || typeof sender.documentId !== 'string') return
  arrived(sender.tab.id, sender.documentId).catch(() => {}).then(() => respond({ done: true }))
  return true
})

chrome.action.onClicked.addListener(async tab => {
  if (opening.has(tab.id)) return
  opening.add(tab.id)
  try {
    await clicked(tab.id, tab.documentId)
  } catch {
    report(tab.id, 'error')
  } finally {
    opening.delete(tab.id)
  }
})

chrome.tabs.onActivated.addListener(info => wake(info.tabId))
chrome.tabs.onRemoved.addListener(tabId => {
  pages.delete(tabId)
  recent.delete(tabId)
  wake(tabId)
})
