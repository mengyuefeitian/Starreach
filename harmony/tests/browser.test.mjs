import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const file = new URL('../entry/src/main/ets/model/BrowserPolicy.ets', import.meta.url)
const policy = await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(readFileSync(file, 'utf8').replace(
  "import { url } from '@kit.ArkTS';",
  'const url = { URL: { parseURL: (value) => new URL(value) } };'
))))

test('routes valid addresses and encodes search text', () => {
  assert.equal(policy.resolveAddress(' example.com/a ', 'bing'), 'https://example.com/a')
  assert.equal(policy.resolveAddress('localhost:8080', 'bing'), 'https://localhost:8080')
  assert.equal(policy.resolveAddress('星域 浏览器', 'bing'), 'https://www.bing.com/search?q=%E6%98%9F%E5%9F%9F%20%E6%B5%8F%E8%A7%88%E5%99%A8')
})

test('rejects unsafe and misleading addresses', () => {
  for (const input of ['javascript:alert(1)', 'data:text/html', 'file:///etc', 'https://x:y@example.com', 'https://', 'https://example.com\\@other.com', 'https://[invalid]', 'https://example.com:99999', '']) {
    assert.equal(policy.resolveAddress(input, 'bing'), '', input)
  }
})

test('only a matching nonempty Huawei authorization response opens the session', () => {
  assert.equal(policy.authorized('nonce', 'nonce', 'code'), true)
  assert.equal(policy.authorized('nonce', 'wrong', 'code'), false)
  assert.equal(policy.authorized('', '', 'code'), false)
  assert.equal(policy.authorized('nonce', 'nonce', undefined), false)
})
