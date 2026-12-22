import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const loadUserBlocklist = async () => {
  const source = readFileSync(new URL('../entry/src/main/ets/model/UserBlocklist.ets', import.meta.url), 'utf8')
    .replace(/^import .*@kit\..*;\s*$/gm, '')
    .split('// Separate local JSON store')[0]
  return import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source)))
}

const loadCompat = async () => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(
  readFileSync(new URL('../entry/src/main/ets/model/BrowserCompatibility.ets', import.meta.url), 'utf8'))))

test('normalizes URLs and domains for custom blocklist and rejects invalid entries', async () => {
  const { normalizeBlockDomain } = await loadUserBlocklist()
  assert.equal(normalizeBlockDomain('https://Sub.Ads.Example/path?a=1'), 'sub.ads.example')
  assert.equal(normalizeBlockDomain('*.pop.example.'), 'pop.example')
  assert.equal(normalizeBlockDomain('ads.example:8443/go'), 'ads.example')
  assert.equal(normalizeBlockDomain('localhost'), '')
  assert.equal(normalizeBlockDomain('about:blank'), '')
  assert.equal(normalizeBlockDomain(''), '')
})

test('matches exact domains and subdomains against enabled user blocklist set', async () => {
  const { matchesUserBlocklist } = await loadUserBlocklist()
  const blocked = new Set(['ads.example', 'tracker.test'])
  assert.equal(matchesUserBlocklist(blocked, 'https://ads.example/landing'), 'ads.example')
  assert.equal(matchesUserBlocklist(blocked, 'https://pop.ads.example/click'), 'ads.example')
  assert.equal(matchesUserBlocklist(blocked, 'https://good.example/ads.example'), '')
  assert.equal(matchesUserBlocklist(blocked, 'https://sub.tracker.test/'), 'tracker.test')
})

test('parses and serializes user blocklist JSON cleanly with deduplication', async () => {
  const { parseUserBlocklist, serializeUserBlocklist, UserBlockRule } = await loadUserBlocklist()
  const raw = serializeUserBlocklist([
    new UserBlockRule('https://ads.example/path', 200, true),
    new UserBlockRule('ads.example', 100, false),
    new UserBlockRule('off.example', 150, false)
  ])
  const parsed = parseUserBlocklist(raw)
  assert.equal(parsed.length, 2)
  assert.equal(parsed[0].domain, 'ads.example')
  assert.equal(parsed[0].enabled, true)
  assert.equal(parsed[1].domain, 'off.example')
  assert.equal(parsed[1].enabled, false)
  assert.deepEqual(parseUserBlocklist('not json'), [])
})

test('applies short debounce only to transient HTTP 503 and recoverable network errors', async () => {
  const { transientErrorDelayMs } = await loadCompat()
  assert.equal(transientErrorDelayMs(true, 503), 450)
  assert.equal(transientErrorDelayMs(true, 404), 0)
  assert.equal(transientErrorDelayMs(false, -102), 250)
  assert.equal(transientErrorDelayMs(false, -101), 250)
  assert.equal(transientErrorDelayMs(false, -7), 250)
  assert.equal(transientErrorDelayMs(false, -105), 0)
})

test('suppresses native error overlay for Cloudflare challenge HTTP responses', async () => {
  const { isChallengeHttpError } = await loadCompat()
  assert.equal(isChallengeHttpError(403, [{ headerKey: 'cf-mitigated', headerValue: 'challenge' }], 'text/html'), true)
  assert.equal(isChallengeHttpError(429, [{ headerKey: 'CF-Mitigated', headerValue: 'challenge' }], 'text/html'), true)
  assert.equal(isChallengeHttpError(503, [{ headerKey: 'server', headerValue: 'cloudflare' }], 'text/html; charset=UTF-8'), true)
  assert.equal(isChallengeHttpError(403, [{ headerKey: 'cf-ray', headerValue: 'abc123-PDX' }], 'text/html'), true)
  assert.equal(isChallengeHttpError(403, [{ headerKey: 'server', headerValue: 'cloudflare' }], 'application/json'), false)
  assert.equal(isChallengeHttpError(403, [{ headerKey: 'server', headerValue: 'nginx' }], 'text/html'), false)
  assert.equal(isChallengeHttpError(404, [{ headerKey: 'server', headerValue: 'cloudflare' }], 'text/html'), false)
})
