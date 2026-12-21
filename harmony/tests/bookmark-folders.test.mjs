import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const ets = new URL('../entry/src/main/ets/', import.meta.url)

test('folder choices contain the root and full paths, without treating bookmarks as folders', async () => {
  const src = readFileSync(new URL('model/BookmarkFolders.ets', ets), 'utf8')
  const { bookmarkFolders } = await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(src)))
  const folders = bookmarkFolders([
    { id: 'leaf', parent: 'middle', title: '三级', address: '' },
    { id: 'top', parent: '', title: '一级', address: '' },
    { id: 'link', parent: 'top', title: '网页', address: 'https://example.com' },
    { id: 'middle', parent: 'top', title: '二级', address: '' },
    { id: 'cycle', parent: 'cycle', title: '循环', address: '' }
  ])
  assert.deepEqual(folders.map(folder => [folder.title, folder.depth]), [['全部书签', 0], ['一级', 0], ['二级', 1], ['三级', 2]])
  assert.deepEqual(folders.map(folder => [folder.id, folder.label]), [
    ['', '全部书签'], ['top', '一级'], ['middle', '一级 / 二级'], ['leaf', '一级 / 二级 / 三级']
  ])
})

test('bookmark options open edit and move without reopening the website', () => {
  const browser = readFileSync(new URL('components/Browser.ets', ets), 'utf8')
  assert.match(browser, /bindContextMenu\(this\.bookmarkActions\(record\), ResponseType\.LongPress/)
  assert.match(browser, /MenuItem\(\{ content: '编辑书签' \}\)/)
  assert.match(browser, /MenuItem\(\{ content: '移动到文件夹' \}\)/)
  assert.match(browser, /创建位置/)
})

test('folder deletion can lift children intact or remove the entire subtree', async () => {
  const src = readFileSync(new URL('model/BookmarkFolders.ets', ets), 'utf8')
  const { removeBookmarkFolder } = await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(src)))
  const records = [
    { id: 'a', parent: '', title: 'A', address: '' },
    { id: 'b', parent: 'a', title: 'B', address: '' },
    { id: 'c', parent: 'b', title: 'C', address: '' },
    { id: 'x', parent: 'b', title: 'X', address: 'https://example.com', time: 42 },
    { id: 'y', parent: 'c', title: 'Y', address: 'https://example.org', time: 43 }
  ]
  const reparent = (record, parent) => ({ ...record, parent })
  const kept = removeBookmarkFolder(records, 'b', false, reparent)
  assert.deepEqual(kept.map(i => [i.id, i.parent]), [['a', ''], ['c', 'a'], ['x', 'a'], ['y', 'c']])
  assert.equal(kept.find(i => i.id === 'x').time, 42)
  assert.deepEqual(removeBookmarkFolder(records, 'b', true, reparent).map(i => i.id), ['a'])
  assert.equal(removeBookmarkFolder(records, 'x', true, reparent), records)
})
