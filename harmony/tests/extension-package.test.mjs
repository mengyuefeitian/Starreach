import { createHash, createPublicKey, generateKeyPairSync, sign, verify } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
import test from 'node:test'

const source = new URL('../entry/src/main/ets/model/extensions/CrxPackage.ets', import.meta.url)
const load = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(source, 'utf8'))))

const cat = (...parts) => new Uint8Array(Buffer.concat(parts.map(p => Buffer.from(p))))
const u32 = n => {
  const out = Buffer.alloc(4)
  out.writeUInt32LE(n)
  return out
}
const varint = n => {
  const out = []
  while (n >= 128) {
    out.push((n % 128) | 128)
    n = Math.floor(n / 128)
  }
  out.push(n)
  return out
}
const bytesField = (number, value) => cat(varint(number * 8 + 2), varint(value.length), value)
const crxOf = (header, zip) => cat(Buffer.from('Cr24'), u32(3), u32(header.length), header, zip)

const sha256 = data => createHash('sha256').update(data).digest()
const nodeCrypto = {
  sha256: async data => new Uint8Array(sha256(data)),
  verify: async (algorithm, publicKey, parts, signature) => {
    const key = createPublicKey({ key: Buffer.from(publicKey), format: 'der', type: 'spki' })
    assert.equal(key.asymmetricKeyType, algorithm === 'rsa' ? 'rsa' : 'ec')
    return verify('sha256', cat(...parts), key, signature)
  },
}

const idOf = der => [...sha256(der).subarray(0, 16)]
  .flatMap(b => [b >> 4, b & 15]).map(n => 'abcdefghijklmnop'[n]).join('')

const keyPair = (type, options) => {
  const pair = generateKeyPairSync(type, options)
  return { privateKey: pair.privateKey, der: pair.publicKey.export({ type: 'spki', format: 'der' }) }
}
const own = keyPair('rsa', { modulusLength: 2048 })
const store = keyPair('rsa', { modulusLength: 2048 })
const curve = keyPair('ec', { namedCurve: 'prime256v1' })
const wanted = idOf(own.der)
const zip = cat(Buffer.from('PK\x03\x04'), Buffer.from('archive bytes'))

// idKey decides the declared id; signers are [field, key] in header order.
const build = ({ idKey = own, signers = [[2, store], [2, own], [3, curve]], broken = -1 } = {}) => {
  const signedHeader = bytesField(1, sha256(idKey.der).subarray(0, 16))
  const message = cat(Buffer.from('CRX3 SignedData\x00'), u32(signedHeader.length), signedHeader, zip)
  const proofs = signers.map(([field, key], index) => {
    const signature = sign('sha256', message, key.privateKey)
    if (index === broken) signature[signature.length - 1] ^= 1
    return bytesField(field, cat(bytesField(1, key.der), bytesField(2, signature)))
  })
  // field 4 is unknown and has to be skipped
  return crxOf(cat(...proofs, bytesField(4, Buffer.from('later')), bytesField(10000, signedHeader)), zip)
}

const check = async (bytes, id = wanted, crypto = nodeCrypto) => {
  const { parseCrx, verifyCrx } = await load()
  return verifyCrx(parseCrx(bytes), bytes, id, crypto)
}

test('a package signed by the requested key is trusted', async () => {
  const { parseCrx } = await load()
  const bytes = build()
  const crx = parseCrx(bytes)
  assert.equal(crx.declaredId, wanted)
  assert.deepEqual(crx.proofs.map(p => p.algorithm), ['rsa', 'rsa', 'ecdsa'])
  assert.deepEqual(bytes.slice(crx.zipOffset), zip)
  assert.equal(await check(bytes), '')
})

test('the signed prefix and the id alphabet follow the CRX3 format', async () => {
  const { signedPrefix, idFromKeyHash } = await load()
  assert.deepEqual(signedPrefix(new Uint8Array([7, 8])),
    cat(Buffer.from('CRX3 SignedData\x00'), u32(2), [7, 8]))
  assert.equal(idFromKeyHash(new Uint8Array([0x01, 0x2f, ...new Array(30).fill(0xff)])), 'abcp' + 'p'.repeat(28))
  assert.equal(idFromKeyHash(new Uint8Array(15)), '')
})

test('any changed byte in the archive is rejected', async () => {
  for (let back = 1; back <= zip.length; back++) {
    const bytes = build()
    bytes[bytes.length - back] ^= 1
    assert.equal(await check(bytes), 'signature')
  }
  assert.equal(await check(cat(build(), [0])), 'signature')
})

test('a package whose key does not produce the id is rejected', async () => {
  assert.equal(await check(build(), idOf(store.der)), 'id')
  assert.equal(await check(build({ signers: [[2, store], [3, curve]] })), 'id')
  assert.equal(await check(build({ idKey: curve, signers: [[2, store], [3, curve]] }), idOf(curve.der)), 'id')
  for (const bad of ['', 'a', wanted.toUpperCase(), wanted + 'a']) assert.equal(await check(build(), bad), 'id')
})

test('every proof must verify, not only the matching one', async () => {
  for (let broken = 0; broken < 3; broken++) assert.equal(await check(build({ broken })), 'signature')
})

test('a crypto failure never reads as trusted', async () => {
  const fail = async () => { throw new Error('no') }
  assert.equal(await check(build(), wanted, { sha256: fail, verify: nodeCrypto.verify }), 'id')
  assert.equal(await check(build(), wanted, { sha256: nodeCrypto.sha256, verify: fail }), 'signature')
})

test('truncated or non-CRX3 bytes do not parse', async () => {
  const { parseCrx } = await load()
  const good = build()
  const { zipOffset } = parseCrx(good)
  for (let end = 0; end < zipOffset; end++) assert.equal(parseCrx(good.slice(0, end)), undefined, String(end))
  const version2 = good.slice()
  version2[4] = 2
  const magic = good.slice()
  magic[0] ^= 1
  const huge = good.slice()
  huge.set([255, 255, 255, 255], 8)
  for (const bad of [new Uint8Array(0), zip, version2, magic, huge]) assert.equal(parseCrx(bad), undefined)
})

test('a malformed header does not parse', async () => {
  const { parseCrx } = await load()
  const id = bytesField(1, new Uint8Array(16))
  const signed = bytesField(10000, id)
  const key = bytesField(1, [1])
  const signature = bytesField(2, [2])
  const proof = bytesField(2, cat(key, signature))
  assert.ok(parseCrx(crxOf(cat(proof, signed), zip)))
  const bad = {
    'no signed header': proof,
    'two signed headers': cat(proof, signed, signed),
    'no id': cat(proof, bytesField(10000, bytesField(9, [1]))),
    'two ids': cat(proof, bytesField(10000, cat(id, id))),
    'short id': cat(proof, bytesField(10000, bytesField(1, new Uint8Array(15)))),
    'long id': cat(proof, bytesField(10000, bytesField(1, new Uint8Array(17)))),
    'no key': cat(bytesField(2, signature), signed),
    'no signature': cat(bytesField(2, key), signed),
    'empty key': cat(bytesField(2, cat(bytesField(1, []), signature)), signed),
    'empty signature': cat(bytesField(2, cat(key, bytesField(2, []))), signed),
    'two keys': cat(bytesField(2, cat(key, key, signature)), signed),
    'two signatures': cat(bytesField(2, cat(key, signature, signature)), signed),
    'too many proofs': cat(...new Array(17).fill(proof), signed),
    'proof that is a number': cat([2 * 8, 1], signed),
    'unterminated varint': cat(proof, signed, [0x80]),
    'overlong varint': cat(proof, signed, [4 * 8, ...new Array(11).fill(0x80), 1]),
    'field number zero': cat(proof, signed, [0, 0]),
    'group wire type': cat(proof, signed, [4 * 8 + 3]),
    'length past the header': cat(proof, signed, [4 * 8 + 2, 5, 1]),
    'length past its parent': cat(bytesField(2, [1 * 8 + 2, 9, 1]), signed, bytesField(4, new Uint8Array(16))),
    'short fixed field': cat(proof, signed, [4 * 8 + 1, 0]),
    'oversized header': cat(proof, signed, bytesField(4, new Uint8Array(1 << 18))),
  }
  for (const [name, header] of Object.entries(bad)) assert.equal(parseCrx(crxOf(header, zip)), undefined, name)
  assert.ok(parseCrx(crxOf(cat(proof, signed, [4 * 8 + 1], new Uint8Array(8), [5 * 8 + 5], new Uint8Array(4), [6 * 8, 1]), zip)))
})
