import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/model/', import.meta.url)
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(new URL('AdRulePolicy.ets', root), 'utf8'))))

test('rule lists can be selected independently and acceptable ads default off', async () => {
  const { ruleSources, compileRules } = await load()
  assert.equal(ruleSources.find(rule => rule.id === 'acceptable').enabled, false)
  const china = '[Adblock Plus 2.0]\n||cn-ad.example^\n'
  const easy = '[Adblock Plus 2.0]\n||base-ad.example^\n'
  assert.match(compileRules([china], '', ''), /cn-ad/)
  assert.doesNotMatch(compileRules([china], '', ''), /base-ad/)
  assert.match(compileRules([china, easy], '', ''), /base-ad/)
})

test('supplementary lists retain standard filtering and omit extension-specific syntax', async () => {
  const { compileRules, readRuleMetadata } = await load()
  const anti = 'ads.example##.overlay\n||ads.example^$script\nfoo.example#$#abort-on-property-read foo\n||ads.example^$rewrite=abp-resource:blank-js'
  const allow = '@@||ads.example^$image\nexample.org#@#.sponsor\nexample.org##.another-slot'
  const rules = compileRules([], anti, allow)
  assert.match(rules, /ads\.example##\.overlay/)
  assert.match(rules, /@@\|\|ads\.example/)
  assert.match(rules, /#@#\.sponsor/)
  assert.doesNotMatch(rules, /abort-on|rewrite=|another-slot/)
  assert.throws(() => readRuleMetadata('<html>not a list</html>'))
  assert.equal(readRuleMetadata('[Adblock Plus 2.0]\n! Version: 202612200522\n||ads.example^\n').updated,
    '2026-12-20 05:22 UTC')
})

test('ABP cosmetic rules leave YouTube playback and skip controls visible', async () => {
  const { compileRules } = await load()
  const anti = 'youtube.com##.video-ads .ytp-ad-player-overlay\nm.youtube.com##.video-ads.ytp-ad-module\nyoutube.com##div #player-ads\nwww.youtube.com##ytlr-ad-skip-or-preview\nyoutube.com##.masthead-ad\n||ads.example^$script'
  const rules = compileRules([], anti, '')
  assert.doesNotMatch(rules, /player-overlay|ytp-ad-module|#player-ads|ytlr-ad-skip/)
  assert.match(rules, /masthead-ad/)
  assert.match(rules, /ads\.example/)
})
