import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = name => readFileSync(new URL(name, ets), 'utf8')
const load = () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/PageTranslation.ets'))))

// 只实现脚本用到的那部分 DOM：每个文本节点记录自己能匹配上的跳过规则；observers 记录 MutationObserver
function page(entries) {
  const observers = []
  const log = []
  let next = 0
  const makeNode = ([text, options = {}]) => ({
    nodeValue: text,
    isConnected: true,
    parentElement: {
      closest: selector => options.inside && selector.split(',').includes(options.inside) ? {} : null,
      getClientRects: () => options.hidden ? [] : [1]
    }
  })
  const nodes = entries.map(makeNode)
  const context = {
    window: {},
    NodeFilter: { SHOW_TEXT: 4 },
    MutationObserver: class {
      constructor(callback) { this.callback = callback; this.disconnected = false; observers.push(this) }
      observe(target, options) { this.target = target; this.options = options }
      disconnect() { this.disconnected = true }
    },
    document: { body: {}, createTreeWalker: () => (next = 0, { nextNode: () => nodes[next++] ?? null }) }
  }
  const touch = () => observers.forEach(observer => { if (!observer.disconnected) observer.callback([]) })
  return {
    nodes,
    observers,
    log,
    run: script => { log.push(script); return runInNewContext(script, context) },
    window: context.window,
    // 页面新增一段文字，并像真实的 MutationObserver 一样通知
    add(text, options) { nodes.push(makeNode([text, options])); touch() },
    touch
  }
}

test('collect returns visible English text and leaves code, forms and Chinese alone', async () => {
  const { collectScript, parseCollected } = await load()
  const p = page([
    ['  Hello\n   world '],
    ['npm install', { inside: 'code' }],
    ['my draft', { inside: 'textarea' }],
    ['Brand', { inside: '[translate="no"]' }],
    ['Red', { inside: 'option:not([value])' }],
    ['hidden words', { hidden: true }],
    ['下载 App'],
    ['2026 — 12'],
    ['Sign in']
  ])

  const { items } = parseCollected(p.run(collectScript(10000)))

  assert.deepEqual(items.map(item => item.text), ['Hello world', 'Sign in'])
})

test('collect stops at the total size budget', async () => {
  const { collectScript, parseCollected } = await load()
  const p = page([['abcdefghij'], ['klmnopqrst'], ['uvwxyz']])

  const cut = parseCollected(p.run(collectScript(20)))
  assert.equal(cut.items.length, 2)
  assert.equal(cut.truncated, true)
  assert.equal(parseCollected(p.run(collectScript(26))).truncated, false)
})

test('collected result parses whether or not the web view quotes it again', async () => {
  const { parseCollected } = await load()
  const raw = JSON.stringify({ truncated: false, texts: [[0, 'Hi']] })
  const parsed = { items: [{ id: 0, text: 'Hi' }], truncated: false }

  assert.deepEqual(parseCollected(raw), parsed)
  assert.deepEqual(parseCollected(JSON.stringify(raw)), parsed)
  assert.deepEqual(parseCollected('null'), { items: [], truncated: false })
  assert.deepEqual(parseCollected('not json'), { items: [], truncated: false })
})

test('apply writes text only, keeps surrounding spaces and restore undoes it', async () => {
  const { collectScript, applyScript, restoreScript } = await load()
  const p = page([['  Hello '], ['Bye']])
  p.run(collectScript(10000))

  p.run(applyScript([0, 1], ['<b>你好</b>\u2028"', '再见']))
  assert.equal(p.nodes[0].nodeValue, '  <b>你好</b>\u2028" ')
  assert.equal(p.nodes[1].nodeValue, '再见')

  p.run(restoreScript())
  assert.deepEqual(p.nodes.map(node => node.nodeValue), ['  Hello ', 'Bye'])
})

test('apply and restore never overwrite text the page changed meanwhile', async () => {
  const { collectScript, applyScript, restoreScript } = await load()
  const p = page([['Loading'], ['Total']])
  p.run(collectScript(10000))
  p.nodes[0].nodeValue = 'Done'

  p.run(applyScript([0, 1], ['加载中', '总计']))
  assert.equal(p.nodes[0].nodeValue, 'Done')
  p.nodes[1].nodeValue = '42'
  p.run(restoreScript())
  assert.equal(p.nodes[1].nodeValue, '42')
})

test('batches respect both the item and the character limit', async () => {
  const { batches } = await load()
  const items = ['aaaa', 'bbbb', 'cc', 'dd', 'ee'].map((text, id) => ({ id, text }))

  assert.deepEqual(batches(items, 2, 8).map(batch => batch.map(item => item.id)), [[0, 1], [2, 3], [4]])
  assert.deepEqual(batches(items, 10, 6).map(batch => batch.map(item => item.id)), [[0], [1, 2], [3, 4]])
})

test('a response is used only when it answers every text', async () => {
  const { parseTranslations } = await load()
  const body = JSON.stringify([{ translations: [{ text: '首页' }] }])

  assert.deepEqual(parseTranslations(body, 1), ['首页'])
  assert.equal(parseTranslations(body, 2), undefined)
  assert.equal(parseTranslations('{"error":{}}', 1), undefined)
  assert.equal(parseTranslations('<html>', 1), undefined)
})

test('translating applies every batch and reports done, partial, failed, empty and stale', async () => {
  const { translatePage } = await load()
  const words = Array.from({ length: 250 }, (_, i) => ['Word number ' + i])
  const zh = async texts => texts.map(() => '词')

  const done = page(words)
  assert.equal(await translatePage(async s => done.run(s), zh, () => true), 'done')
  assert.ok(done.nodes.every(node => node.nodeValue === '词'))

  let calls = 0
  const partial = page(words)
  const flaky = async texts => { if (++calls === 2) throw new Error('offline'); return zh(texts) }
  assert.equal(await translatePage(async s => partial.run(s), flaky, () => true), 'partial')

  const down = page(words)
  const offline = async () => { throw new Error('offline') }
  assert.equal(await translatePage(async s => down.run(s), offline, () => true), 'failed')

  const chinese = page([['你好']])
  assert.equal(await translatePage(async s => chinese.run(s), zh, () => true), 'empty')

  let current = true
  const left = page(words)
  const slow = async texts => { current = false; return zh(texts) }
  assert.equal(await translatePage(async s => left.run(s), slow, () => current), 'stale')
  assert.equal(left.nodes[0].nodeValue, 'Word number 0')
})

test('requests send only the collected text to the Edge endpoint, over https', () => {
  const request = source('model/TranslationRequest.ets')

  assert.match(request, /https:\/\/edge\.microsoft\.com\/translate\/translatetext\?from=en&to=zh-Hans/)
  assert.match(request, /extraData: JSON\.stringify\(texts\)/)
  assert.doesNotMatch(request, /Cookie|Referer|getUrl/)
})

test('both web menus offer translating and showing the original', () => {
  const browser = source('components/Browser.ets')

  assert.equal(browser.match(/this\.translationLabel\(\)/g).length, 2)
  assert.equal(browser.match(/this\.toggleTranslation\(\)/g).length, 2)
  assert.match(browser, /'显示原文' : '翻译此页（必应）'/)
})

test('each tab keeps its own translation state', () => {
  const browser = source('components/Browser.ets')

  assert.match(browser, /translatedPages: string\[\]/)
  assert.match(browser, /this\.translatedPages\.includes\(this\.pageKey\(this\.selected\(\)\)\)/)
  assert.match(browser, /this\.translatingPages\.includes\(page\)/)
})

test('a page over the size budget is reported as only partly translated', async () => {
  const { translatePage } = await load()
  const long = page(Array.from({ length: 30 }, () => ['a'.repeat(4000)]))
  const zh = async texts => texts.map(() => '词')

  assert.equal(await translatePage(async s => long.run(s), zh, () => true), 'truncated')
  assert.equal(long.nodes[0].nodeValue, '词')
  assert.match(source('components/Browser.ets'), /页面内容过长，部分内容未翻译/)
})

test('closing the tab or going home stops the translation', () => {
  const browser = source('components/Browser.ets')

  assert.match(browser, /this\.tabs\.some\(item => item\.id === tab\.id\) && tab\.attached && tab\.controller === controller/)
})

test('nothing more is sent after a whole round of requests fails', async () => {
  const { translatePage } = await load()
  const long = page(Array.from({ length: 1000 }, (_, i) => ['Word number ' + i]))
  let calls = 0
  const offline = async () => { calls++; throw new Error('offline') }

  assert.equal(await translatePage(async s => long.run(s), offline, () => true), 'failed')
  assert.equal(calls, 3)
})

test('an oversized visible block is reported instead of silently skipped', async () => {
  const { translatePage } = await load()
  const zh = async texts => texts.map(() => '词')
  const big = 'word '.repeat(1600)

  const mixed = page([['Title'], [big]])
  assert.equal(await translatePage(async s => mixed.run(s), zh, () => true), 'truncated')
  const only = page([[big]])
  assert.equal(await translatePage(async s => only.run(s), zh, () => true), 'toolong')
  const hidden = page([['Title'], [big, { hidden: true }]])
  assert.equal(await translatePage(async s => hidden.run(s), zh, () => true), 'done')
})

// 每轮循环前等待一次；超过 rounds 轮后停止，模拟用户一直开着翻译
function followFor(rounds) {
  let waits = 0
  let on = true
  return {
    wait: async () => { if (++waits > rounds) on = false },
    isOn: () => on,
    stop: () => { on = false }
  }
}

const translateTag = async texts => texts.map(text => '译:' + text)

test('text the page loads later is translated while the page stays translated', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['Alpha one'], ['Beta two']])
  const sent = { chars: 0 }
  assert.equal(await translatePage(async s => p.run(s), translateTag, () => true, sent), 'done')

  p.add('Gamma three')
  const sentLater = []
  const { wait, isOn } = followFor(1)
  await followPage(async s => p.run(s), async texts => { sentLater.push(...texts); return translateTag(texts) },
    () => true, isOn, () => true, wait, sent)

  assert.deepEqual(sentLater, ['Gamma three'])
  assert.equal(p.nodes[2].nodeValue, '译:Gamma three')
})

test('text already translated is not sent again', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['Alpha one']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  const { wait, isOn } = followFor(2)
  let calls = 0
  p.touch()
  await followPage(async s => p.run(s), async texts => { calls++; return translateTag(texts) },
    () => true, isOn, () => true, wait, sent)

  assert.equal(calls, 0)
  assert.equal(p.nodes[0].nodeValue, '译:Alpha one')
})

test('a node the page replaced is translated again and restores to the newest original', async () => {
  const { translatePage, followPage, restoreScript } = await load()
  const p = page([['Loading']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  p.nodes[0].nodeValue = 'Done now'
  p.touch()
  const { wait, isOn } = followFor(1)
  await followPage(async s => p.run(s), translateTag, () => true, isOn, () => true, wait, sent)
  assert.equal(p.nodes[0].nodeValue, '译:Done now')

  p.run(restoreScript())
  assert.equal(p.nodes[0].nodeValue, 'Done now')
})

test('text that stays English after translation is not sent again', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['NYT']])
  const sent = { chars: 0 }
  const keepEnglish = async texts => texts
  assert.equal(await translatePage(async s => p.run(s), keepEnglish, () => true, sent), 'done')

  p.touch()
  let calls = 0
  const { wait, isOn } = followFor(2)
  await followPage(async s => p.run(s), async texts => { calls++; return keepEnglish(texts) },
    () => true, isOn, () => true, wait, sent)
  assert.equal(calls, 0)
})

test('restore stops the follow loop, disconnects the observer and clears the state', async () => {
  const { translatePage, followPage, restoreScript } = await load()
  const p = page([['Alpha one']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)
  const { wait, isOn, stop } = followFor(5)

  p.add('Late words')
  let calls = 0
  await followPage(async s => p.run(s), async texts => {
    calls++
    p.run(restoreScript())
    stop()
    return translateTag(texts)
  }, () => true, isOn, () => true, wait, sent)

  assert.equal(calls, 1)
  assert.equal(p.observers[0].disconnected, true)
  assert.equal(p.window.__starreachTranslation.length, 0)
  assert.equal(p.nodes[1].nodeValue, 'Late words')
})

test('three passes in a row where every request fails stop the loop', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['Alpha one']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  p.add('Fresh line')
  const sentTexts = []
  const { wait, isOn } = followFor(10)
  await followPage(async s => p.run(s), async texts => { sentTexts.push(texts[0]); throw new Error('offline') },
    () => true, isOn, () => true, wait, sent)

  assert.deepEqual(sentTexts, ['Fresh line', 'Fresh line', 'Fresh line'])
})

test('the total character budget for a page is never exceeded and stops the loop', async () => {
  const { followPage } = await load()
  const near = page([['Alpha one']])
  const nearSent = { chars: 499990 }
  near.add('Hello there world')
  let calls = 0
  const translateNear = async texts => { calls++; return translateTag(texts) }
  const first = followFor(3)
  await followPage(async s => near.run(s), translateNear, () => true, first.isOn, () => true, first.wait, nearSent)
  assert.equal(calls, 0)
  assert.equal(nearSent.chars, 499990)

  const full = page([['Alpha one']])
  const fullSent = { chars: 500000 }
  full.add('Hello')
  calls = 0
  const second = followFor(3)
  await followPage(async s => full.run(s), async texts => { calls++; return translateTag(texts) },
    () => true, second.isOn, () => true, second.wait, fullSent)
  assert.equal(calls, 0)
})

test('a clean page sends nothing and does not collect again', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['Alpha one'], ['Beta two']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  const before = p.log.length
  const { wait, isOn } = followFor(3)
  let calls = 0
  await followPage(async s => p.run(s), async texts => { calls++; return translateTag(texts) },
    () => true, isOn, () => true, wait, sent)

  assert.equal(calls, 0)
  assert.equal(p.log.slice(before).some(script => script.includes('createTreeWalker')), false)
  assert.equal(p.observers.length, 1)
})

test('a follow pass does nothing when the tab is no longer current', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['Alpha one']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  p.add('Not for this tab')
  let calls = 0
  const { wait, isOn } = followFor(3)
  await followPage(async s => p.run(s), async texts => { calls++; return translateTag(texts) },
    () => false, isOn, () => true, wait, sent)
  assert.equal(calls, 0)
})

test('the browser runs a follow loop with a 1.5 second wait and stops it when the original is shown', () => {
  const browser = source('components/Browser.ets')

  assert.match(browser, /followPage\(/)
  assert.match(browser, /1500/)
  assert.match(browser, /\(\): boolean => this\.selected\(\)\.id === tab\.id/)
  assert.match(browser, /this\.translatedPages\.includes\(page\)\)/)
  assert.match(browser, /if \(this\.translatedPages\.includes\(page\)\) \{\n\s+await run\(restoreScript\(\)\)/)
})

test('switching away pauses following without ending it, and content added meanwhile is translated on return', async () => {
  const { translatePage, followPage, restoreScript } = await load()
  const p = page([['Alpha one']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  let active = false
  let waits = 0
  let on = true
  const sentTexts = []
  let sentWhileInactive = -1
  p.add('Late words')
  await followPage(async s => p.run(s), async texts => { sentTexts.push(...texts); return translateTag(texts) },
    () => true, () => on, () => active,
    async () => {
      waits++
      if (waits === 2) {
        sentWhileInactive = sentTexts.length
        active = true
      }
      if (waits > 4) on = false
    }, sent)

  assert.equal(sentWhileInactive, 0)
  assert.deepEqual(sentTexts, ['Late words'])
  assert.equal(p.nodes[1].nodeValue, '译:Late words')
})

test('a pass interrupted by switching away sends nothing more and resumes the rest on return', async () => {
  const { translatePage, followPage } = await load()
  const p = page([['Alpha one']])
  const sent = { chars: 0 }
  await translatePage(async s => p.run(s), translateTag, () => true, sent)

  for (let i = 0; i < 1000; i++) p.add('Word number ' + i)
  let active = true
  let waits = 0
  let on = true
  let callsWhileInactive = 0
  let calls = 0
  const translateOnce = async texts => {
    calls++
    if (calls === 1) {
      // 第一组已经送出，之后切走标签
      active = false
      return translateTag(texts)
    }
    if (!active) callsWhileInactive++
    return translateTag(texts)
  }
  await followPage(async s => p.run(s), translateOnce, () => true, () => on, () => active,
    async () => {
      waits++
      if (!active && waits > 2) active = true
      if (waits > 40) on = false
    }, sent)

  assert.equal(callsWhileInactive, 0)
  assert.ok(calls > 1)
  assert.ok(p.nodes.slice(1).every(node => node.nodeValue.startsWith('译:Word number ')))
})
