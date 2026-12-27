import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8')
const { adBlockSummary } = await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source('model/AdBlockStats.ets'))))

test('no blocked ads are only reported as none after the page has loaded', () => {
  assert.equal(adBlockSummary(0, 0, false), '正在统计拦截数 · 隐藏 0 个广告位')
  assert.equal(adBlockSummary(0, 2, false), '正在统计拦截数 · 隐藏 2 个广告位')
  assert.equal(adBlockSummary(0, 0, true), '拦截 0 条资源 · 隐藏 0 个广告位')
  for (const isReady of [false, true]) assert.equal(adBlockSummary(4, 1, isReady), '拦截 4 条资源 · 隐藏 1 个广告位')
})

test('the count is ready when the page has ended, failed or was stopped', () => {
  const pane = source('components/WebPane.ets')
  const part = (from, to) => pane.split(from)[1].split(to)[0]
  assert.match(part('.onPageBegin(', '.onProgressChange('), /this\.tab\.adReportReady = false;/)
  const end = part('.onPageEnd(', '.onNavigationEntryCommitted(')
  assert.match(end, /this\.isCurrentPage\(event\.url\)\)\) \{[^}]*this\.tab\.adReportReady = true;/)
  assert.ok(end.indexOf('adReportReady = true') < end.indexOf('this.onLoaded('))
  assert.doesNotMatch(part('.onLoadFinished(', '.onPageEnd('), /adReportReady/)
  assert.match(source('components/Browser.ets'), /adBlockSummary\(this\.selected\(\)\.adsBlocked, this\.selected\(\)\.adsHidden,\s*this\.selected\(\)\.adReportReady \|\| this\.selected\(\)\.loadStopped \|\| !!this\.selected\(\)\.error\)/)
})
