import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../entry/src/main/ets/model/', import.meta.url)
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(new URL('PasswordPolicy.ets', root), 'utf8'))))
const meta = origin => ({ id: origin, origin, username: 'u', updatedAt: 1 })

test('origin is the exact https scheme, host and port', async () => {
  const { originOf } = await load()
  assert.equal(originOf('HTTPS://Example.com:443/a?b'), 'https://example.com')
  assert.equal(originOf('https://example.com:8443/'), 'https://example.com:8443')
  assert.equal(originOf('https://example.com@evil.test/'), 'https://evil.test')
  assert.equal(originOf('https://example.com\\@evil.test/'), 'https://example.com')
  assert.equal(originOf('https://example.com./'), 'https://example.com')
  for (const url of ['http://example.com', 'about:blank', 'data:text/html,x', '', 'https://', 'https://exa mple.com'])
    assert.equal(originOf(url), '', url)
})

test('save mode falls back to local', async () => {
  const { parseSaveMode } = await load()
  assert.equal(parseSaveMode('system'), 'system')
  for (const raw of ['', 'arcane', 'local']) assert.equal(parseSaveMode(raw), 'local')
})

test('only the exact origin matches, sibling hosts are related', async () => {
  const { matchCredentials } = await load()
  const list = ['https://a.example.com', 'https://www.example.com', 'https://example.com.evil.test'].map(meta)
  const found = matchCredentials(list, 'https://www.example.com')
  assert.deepEqual(found.exact.map(c => c.origin), ['https://www.example.com'])
  assert.deepEqual(found.related.map(c => c.origin), ['https://a.example.com'])
})

test('shared suffixes, ports and IP addresses are never related', async () => {
  const { matchCredentials } = await load()
  const none = (stored, page) => {
    const found = matchCredentials([meta(stored)], page)
    assert.equal(found.exact.length + found.related.length, 0, `${stored} vs ${page}`)
  }
  none('https://a.github.io', 'https://b.github.io')
  none('https://a.com.cn', 'https://b.com.cn')
  none('https://example.com:8443', 'https://example.com')
  none('https://10.0.0.1', 'https://20.0.0.1')
  none('https://a.example.com', '')
})
