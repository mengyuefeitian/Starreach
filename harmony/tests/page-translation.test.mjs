import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = name => readFileSync(new URL(name, ets), 'utf8')
const load = () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(source('model/PageTranslation.ets'))))

// 只实现脚本用到的那部分 DOM：每个文本节点记录自己能匹配上的跳过规则
function page(entries) {
  const nodes = entries.map(([text, options = {}]) => ({
    nodeValue: text,
    isConnected: true,
    parentElement: {
      closest: selector => options.inside && selector.split(',').includes(options.inside) ? {} : null,
      getClientRects: () => options.hidden ? [] : [1]
    }
  }))
  let next = 0
  const context = {
    window: {},
    NodeFilter: { SHOW_TEXT: 4 },
    document: { body: {}, createTreeWalker: () => (next = 0, { nextNode: () => nodes[next++] ?? null }) }
  }
  return { nodes, run: script => runInNewContext(script, context) }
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
