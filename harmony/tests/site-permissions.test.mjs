import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const model = async () => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(
  readFileSync(new URL('../entry/src/main/ets/model/SitePermissions.ets', import.meta.url), 'utf8'))))

test('site decisions remain independent by origin and capability', async () => {
  const { SitePermission, upsertSitePermission, findSiteDecision } = await model()
  let rules = upsertSitePermission([], new SitePermission('https://a.example', 'camera', 'ask'))
  rules = upsertSitePermission(rules, new SitePermission('https://a.example', 'camera', 'allow'))
  rules = upsertSitePermission(rules, new SitePermission('https://a.example', 'microphone', 'block'))
  assert.equal(rules.length, 2)
  assert.equal(findSiteDecision(rules, 'https://a.example', 'camera'), 'allow')
  assert.equal(findSiteDecision(rules, 'https://a.example', 'microphone'), 'block')
  assert.equal(findSiteDecision(rules, 'https://a.example:8443', 'camera'), 'ask')
  assert.equal(findSiteDecision(rules.filter(item => item.kind !== 'camera'), 'https://a.example', 'camera'), 'ask')
})

test('visible site permissions update after edits, filter changes and deletion', async () => {
  const { SitePermission, upsertSitePermission, filterSitePermissions } = await model()
  const site = 'https://a.example'
  let rules = [
    new SitePermission(site, 'sensor', 'ask'),
    new SitePermission(site, 'upload', 'block'),
    new SitePermission('https://b.example', 'camera', 'allow')
  ]
  assert.deepEqual(filterSitePermissions(rules, 'site', 'all'), rules)
  assert.equal(filterSitePermissions(rules, 'sensor', 'ask').length, 1)
  rules = upsertSitePermission(rules, new SitePermission(site, 'sensor', 'allow'))
  assert.equal(filterSitePermissions(rules, 'sensor', 'ask').length, 0)
  assert.equal(filterSitePermissions(rules, 'sensor', 'allow')[0].origin, site)
  rules = rules.filter(rule => rule.kind !== 'sensor')
  assert.equal(filterSitePermissions(rules, 'sensor', 'all').length, 0)
})

test('content defaults and exact site exceptions are independent', async () => {
  const { SitePermission, siteContentAllowed } = await model()
  const site = 'https://shop.example'
  const rules = [new SitePermission(site, 'javascript', 'block'), new SitePermission(site, 'popup', 'allow')]
  assert.equal(siteContentAllowed([], site, 'javascript'), true)
  for (const kind of ['popup', 'ads', 'insecure']) assert.equal(siteContentAllowed([], site, kind), false)
  assert.equal(siteContentAllowed(rules, site, 'javascript'), false)
  assert.equal(siteContentAllowed(rules, site, 'popup'), true)
  assert.equal(siteContentAllowed(rules, 'https://sub.shop.example', 'javascript'), true)
})

test('navigation policy allows HTTP redirects and user gestures, blocks unsolicited cross-host downgrade', async () => {
  const { blockSiteNavigation } = await model()
  const from = 'https://shop.example/pay'
  const callback = 'https://accounts.example/callback'
  const downgrade = 'http://other.example/path'
  assert.equal(blockSiteNavigation(from, callback, false, true, false), false)
  assert.equal(blockSiteNavigation(from, downgrade, false, true, false), false)
  assert.equal(blockSiteNavigation(from, downgrade, true, false, false), false)
  assert.equal(blockSiteNavigation(from, downgrade, false, false, false), true)
  assert.equal(blockSiteNavigation(from, downgrade, false, false, true), false)
})

test('popup policy blocks threat, ad and repeated cross-site popups while keeping same-site links open', async () => {
  const { isCrossSitePopup, isLikelyAdPopup, blockSitePopup } = await model()
  const video = 'https://video.example/watch/1'
  assert.equal(isCrossSitePopup(video, 'https://cdn.video.example/player'), false)
  assert.equal(isCrossSitePopup(video, 'https://other.example/ad'), true)
  assert.equal(isCrossSitePopup(video, 'about:blank'), true)
  assert.equal(isLikelyAdPopup('https://ads.popads.example/popunder'), true)
  assert.equal(isLikelyAdPopup('https://other.example/go?clickid=123'), true)
  assert.equal(isLikelyAdPopup('https://docs.example/guide'), false)
  // Threat match always blocks even with user gesture or site allowlist
  assert.equal(blockSitePopup(video, 'https://bad.example/', true, true, true, true, 0), true)
  // Non-user-triggered popup blocks unless site explicitly allows popups
  assert.equal(blockSitePopup(video, 'https://other.example/', false, false, false, false, 0), true)
  assert.equal(blockSitePopup(video, 'https://other.example/', false, true, true, false, 0), false)
  // Same-site user-triggered new window remains allowed
  assert.equal(blockSitePopup(video, 'https://cdn.video.example/full', true, false, true, false, 3), false)
  // Cross-site ad popup blocks immediately on first click when ad blocking is enabled
  assert.equal(blockSitePopup(video, 'https://other.example/popunder', true, false, true, false, 0), true)
  // Repeated cross-site popup within burst window blocks on 2nd+ click
  assert.equal(blockSitePopup(video, 'https://other.example/landing', true, false, true, false, 0), false)
  assert.equal(blockSitePopup(video, 'https://other.example/landing', true, false, true, false, 1), true)
})
