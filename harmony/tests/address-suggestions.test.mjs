import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)
const source = readFileSync(new URL('model/AddressSuggestions.ets', ets), 'utf8')
const { suggestBookmarks, suggestHistory } =
  await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source)))
const page = (address, title = address) => ({ id: title + address, title, address })
const addresses = list => list.map(item => item.address)

test('matching bookmarks leave out folders, repeats and unrelated pages', () => {
  const bookmarks = [page('', 'Git folder'), page('https://github.com/', 'GitHub'),
    page('https://github.com/', 'GitHub again'), page('https://example.com/', 'Example')]
  assert.deepEqual(addresses(suggestBookmarks(bookmarks, ' GIT ')), ['https://github.com/'])
})

test('nothing typed suggests no bookmarks and the latest history', () => {
  const pages = [1, 2, 3, 4, 5, 6].map(n => page('https://site' + n + '.com/'))
  assert.deepEqual(suggestBookmarks(pages, '  '), [])
  assert.deepEqual(addresses(suggestHistory(pages, [], '')), addresses(pages.slice(0, 5)))
})

test('a site or title that starts with the input comes before one that only contains it', () => {
  const pages = [page('https://example.com/about-git', 'About'), page('https://www.gitee.com/', '码云'),
    page('https://docs.example.com/', 'Git 手册')]
  assert.deepEqual(addresses(suggestHistory(pages, [], 'git')),
    ['https://www.gitee.com/', 'https://docs.example.com/', 'https://example.com/about-git'])
})

test('a bookmarked page is not repeated under history', () => {
  const bookmarks = suggestBookmarks([page('https://github.com/', 'GitHub')], 'git')
  const history = [page('https://github.com/', 'GitHub'), page('https://github.com/openai', 'openai')]
  assert.deepEqual(addresses(suggestHistory(history, bookmarks, 'git')), ['https://github.com/openai'])
})

test('both address bar layouts list bookmarks above history, private tabs without history', () => {
  const browser = readFileSync(new URL('components/Browser.ets', ets), 'utf8')
  for (const name of ['addressSuggestions() {', 'searchOverlay() {']) {
    const body = browser.slice(browser.indexOf('  ' + name)).split('\n  @Builder')[0]
    assert.match(body, /this\.matchingBookmarks\(\)[\s\S]*!this\.selected\(\)\.privateMode[\s\S]*this\.matchingHistory\(\)/)
    assert.match(body, /listAction\('bookmark'/)
  }
})
