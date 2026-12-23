import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const root = new URL('../', import.meta.url)
const read = name => readFileSync(new URL(name, root), 'utf8')

// 用内存版资产库跑真实的 PasswordVault；每次调用都让出一轮事件循环，好暴露先查后写的竞态
const FAKE = `
export const records = []
const tick = () => new Promise(resolve => setTimeout(resolve, 0))
const str = value => new TextDecoder().decode(value)
const asset = {
  Tag: new Proxy({}, { get: (_, key) => key }),
  ReturnType: { ALL: 1, ATTRIBUTES: 2 },
  ErrorCode: { NOT_FOUND: 24000002 },
  async add(map) { await tick(); records.push(new Map(map)) },
  async update(query, map) {
    await tick()
    const hit = records.find(r => str(r.get('ALIAS')) === str(query.get('ALIAS')))
    map.forEach((v, k) => hit.set(k, v))
  },
  async query(query) {
    await tick()
    const alias = query.get('ALIAS')
    const found = alias ? records.filter(r => str(r.get('ALIAS')) === str(alias)) : records.slice(query.get('RETURN_OFFSET'), query.get('RETURN_OFFSET') + query.get('RETURN_LIMIT'))
    return found.map(r => new Map(r))
  },
  async remove() {}
}
const util = {
  TextEncoder: class { encodeInto(value) { return new TextEncoder().encode(value) } },
  TextDecoder: { create: () => ({ decodeToString: value => new TextDecoder().decode(value) }) },
  generateRandomUUID: () => crypto.randomUUID()
}
`
let instance = 0
const loadVault = async () => {
  const source = read('entry/src/main/ets/model/PasswordVault.ets').replace(/^import .*$/gm, '')
  return import('data:text/javascript,' + encodeURIComponent(FAKE + stripTypeScriptTypes(source) + `\n// ${instance++}`))
}

test('saving the same account twice at once keeps a single record', async () => {
  const vault = await loadVault()
  const submitted = { username: 'a', password: 'p' }
  await Promise.all([
    vault.saveCredential('https://x.example', submitted),
    vault.saveCredential('https://x.example', submitted)
  ])
  assert.equal((await vault.listCredentials()).length, 1)
})

test('a failed write does not block the writes after it', async () => {
  const vault = await loadVault()
  await assert.rejects(vault.updateCredential('missing', 'https://x.example', { username: 'a', password: 'p' }))
  await vault.saveCredential('https://x.example', { username: 'a', password: 'p' })
  assert.equal((await vault.listCredentials()).length, 1)
})

test('renaming a record onto another account of the same site is refused', async () => {
  const vault = await loadVault()
  await vault.saveCredential('https://x.example', { username: 'a', password: '1' })
  await vault.saveCredential('https://x.example', { username: 'b', password: '2' })
  const second = (await vault.listCredentials()).find(item => item.username === 'b')
  assert.equal(await vault.updateCredential(second.id, 'https://x.example', { username: 'a', password: '3' }), false)
  assert.equal(await vault.updateCredential(second.id, 'https://x.example', { username: 'b', password: '3' }), true)
  assert.equal((await vault.readSecret(second.id)).password, '3')
})

test('save buttons ignore a second tap and never close a newer prompt', () => {
  const layer = read('entry/src/main/ets/components/PasswordLayer.ets')
  assert.match(layer, /if \(!current \|\| this\.saving\)/)
  assert.match(layer, /if \(this\.prompt === current\) \{\s*this\.dismiss\(\);/)
  assert.equal(layer.match(/this\.saving = false;/g).length, 3)
})

test('manual add is prefilled from the current ordinary tab even though settings is on screen', () => {
  const browser = read('entry/src/main/ets/components/Browser.ets')
  assert.match(browser, /pageOrigin: this\.selected\(\)\.privateMode \? '' : originOf\(this\.selected\(\)\.address\)/)
})

test('every copy of the privacy policy and user agreement carries the effective date', () => {
  for (const name of ['privacy-policy', 'user-agreement']) {
    for (const path of [`entry/src/main/resources/rawfile/${name}.md`, `../docs/${name}.md`, `../docs/${name}.html`]) {
      assert.match(read(path), /生效日期：2026年12月21日/, path)
    }
  }
})

test('a record that already has a same-named twin can still have its password changed', async () => {
  const vault = await loadVault()
  const record = id => new Map([['ALIAS', id], ['DATA_LABEL_NORMAL_1', 'https://x.example'], ['DATA_LABEL_NORMAL_2', 'a'],
    ['DATA_LABEL_NORMAL_3', '1'], ['SECRET', JSON.stringify({ username: 'a', password: 'old' })]]
    .map(([key, value]) => [key, new TextEncoder().encode(value)]))
  vault.records.push(record('first'), record('second'))
  assert.equal(await vault.updateCredential('second', 'https://x.example', { username: 'a', password: 'new' }), true)
  assert.equal((await vault.readSecret('second')).password, 'new')
})

test('listing pages past digest entries and leaves them out', async () => {
  const vault = await loadVault()
  const bytes = value => new TextEncoder().encode(value)
  for (let i = 0; i < 90; i++) {
    vault.records.push(new Map([['ALIAS', bytes(i % 2 ? `digest_${i}` : `id_${i}`)],
      ['DATA_LABEL_NORMAL_1', bytes('https://a.com')], ['DATA_LABEL_NORMAL_2', bytes(`u${i}`)]]))
  }
  const found = await vault.listCredentials()
  assert.equal(found.length, 45)
  assert.ok(found.every(item => item.id.startsWith('id_')))
})
