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

const zipSource = new URL('../entry/src/main/ets/model/extensions/ZipEntries.ets', import.meta.url)
const loadZip = async () => import('data:text/javascript,' +
  encodeURIComponent(stripTypeScriptTypes(readFileSync(zipSource, 'utf8'))))

const u16 = n => {
  const out = Buffer.alloc(2)
  out.writeUInt16LE(n)
  return out
}
const EMPTY = Buffer.alloc(0)
// Builds stored entries with matching local headers; every field can be overridden to damage it.
const zipOf = (files, options = {}) => {
  const locals = []
  const centrals = []
  let offset = 0
  for (const file of files) {
    const name = Buffer.from(file.name)
    const data = Buffer.from(file.data ?? 'x')
    const flags = file.flags ?? 0
    const method = file.method ?? 0
    const sizes = [u32(file.crc ?? 7), u32(file.compressed ?? data.length), u32(file.size ?? data.length)]
    const streamed = (flags & 8) !== 0
    const localName = Buffer.from(file.localName ?? file.name)
    const localExtra = Buffer.from(file.localExtra ?? EMPTY)
    const extra = Buffer.from(file.extra ?? EMPTY)
    const local = cat(u32(0x04034b50), u16(20), u16(file.localFlags ?? flags), u16(file.localMethod ?? method), u32(0),
      ...(streamed ? [u32(0), u32(0), u32(0)] : file.localSizes?.map(u32) ?? sizes),
      u16(localName.length), u16(localExtra.length), localName, localExtra, data,
      file.descriptor ?? (streamed ? cat(u32(0x08074b50), ...sizes) : EMPTY), file.gap ?? EMPTY)
    centrals.push(cat(u32(0x02014b50), u16(20), u16(20), u16(flags), u16(method), u32(0), ...sizes,
      u16(name.length), u16(extra.length), u16(0), u16(file.disk ?? 0), u16(0), u16(0), u16(file.mode ?? 0),
      u32(file.offset ?? offset), name, extra))
    locals.push(local)
    offset += local.length
  }
  const directory = cat(EMPTY, ...centrals)
  const comment = Buffer.from(options.comment ?? EMPTY)
  const count = options.count ?? files.length
  return cat(options.prefix ?? EMPTY, ...locals, directory, u32(0x06054b50), u16(options.disk ?? 0), u16(0),
    u16(options.diskCount ?? count), u16(count), u32(options.directorySize ?? directory.length),
    u32(options.directoryOffset ?? offset), u16(options.commentLength ?? comment.length), comment)
}

const utf8 = bytes => new TextDecoder().decode(bytes)
const list = async (bytes, decode = utf8) => (await loadZip()).listEntries(bytes, decode)
const manifest = { name: 'manifest.json', data: '{}' }
const problemOf = async entries => (await loadZip()).entriesProblem(entries)
const problemWith = async (...files) => problemOf(await list(zipOf([manifest, ...files])))
const entry = (name, size = 0) => ({ name, size, unixMode: 0 })

test('a normal archive lists names and sizes', async () => {
  const bytes = zipOf([manifest, { name: 'js/', data: '' }, { name: 'js/a..b.js', data: 'abc', mode: 0o100644 },
    { name: 'z', method: 8, data: 'abcd', size: 90, flags: 0x802, extra: cat(u16(0x5455), u16(1), [0]) }])
  const entries = await list(bytes)
  assert.deepEqual(entries.map(e => [e.name, e.size, e.unixMode]),
    [['manifest.json', 2, 0], ['js/', 0, 0], ['js/a..b.js', 3, 0o100644], ['z', 90, 0]])
  assert.equal(await problemOf(entries), '')
  // the archive may be a view into a larger buffer, as it is inside a CRX
  assert.equal((await list(cat([1, 2, 3], bytes).subarray(3))).length, 4)
})

test('data descriptors are accepted only when they match the directory', async () => {
  const streamed = { name: 'a', data: 'abc', flags: 8 }
  const plain = cat(u32(7), u32(3), u32(3))
  assert.equal((await list(zipOf([streamed, manifest]))).length, 2)
  assert.equal((await list(zipOf([{ ...streamed, descriptor: plain }, manifest]))).length, 2)
  for (const descriptor of [EMPTY, cat(u32(7), u32(3), u32(4)), cat(u32(1), plain), cat(plain, [0, 0, 0, 0])]) {
    assert.equal(await list(zipOf([{ ...streamed, descriptor }, manifest])), undefined)
  }
})

test('paths that climb out, start at root or use backslashes are rejected', async () => {
  for (const name of ['../a', 'a/../../b', '..', '/etc/x', 'a\\b', 'a//b', './a', 'a/.', 'a\x00b', '', 'a//']) {
    assert.equal(await problemWith({ name }), 'path', JSON.stringify(name))
  }
})

test('symbolic links are rejected', async () => {
  for (const mode of [0o120000, 0o120777, 0o010644, 0o020000, 0o140000]) {
    assert.equal(await problemWith({ name: 'a', mode }), 'link', mode.toString(8))
  }
  assert.equal(await problemWith({ name: 'd/', mode: 0o040755 }), '')
})

test('too many entries or too much data are rejected', async () => {
  const many = n => Array.from({ length: n }, (_, i) => entry(String(i)))
  assert.equal(await problemOf([entry('manifest.json'), ...many(4999)]), '')
  assert.equal(await problemOf(many(5001)), 'count')
  const limit = 200 * 1024 * 1024
  assert.equal(await problemOf([entry('manifest.json'), entry('a', limit)]), '')
  assert.equal(await problemOf([entry('a', limit), entry('b', 1)]), 'size')
})

test('an archive without a top level manifest is rejected', async () => {
  for (const name of ['a/manifest.json', 'Manifest.json', 'manifest.json/']) {
    assert.equal(await problemOf([entry(name)]), 'manifest', name)
  }
  assert.equal(await problemOf(await list(zipOf([]))), 'manifest')
})

test('the largest real package fits', async () => {
  const entries = Array.from({ length: 939 }, (_, i) => entry('f' + i, 58000))
  assert.equal(await problemOf([entry('manifest.json', 2000), ...entries]), '')
})

test('a missing end record does not parse', async () => {
  const good = zipOf([manifest, { name: 'a', flags: 8 }])
  for (let end = 0; end < good.length; end++) assert.equal(await list(good.slice(0, end)), undefined, String(end))
})

test('a directory that disagrees with the end record or the file does not parse', async () => {
  const files = [manifest, { name: 'a' }]
  const directorySize = 46 * 2 + 'manifest.json'.length + 1
  const locator = cat(u32(0x07064b50), new Uint8Array(16))
  const record = zipOf([])
  const bad = {
    'count too low': { count: 1 },
    'count too high': { count: 3 },
    'counts differ': { diskCount: 1 },
    'zip64 count': { count: 0xffff },
    'zip64 size': { directorySize: 0xffffffff },
    'zip64 offset': { directoryOffset: 0xffffffff },
    'directory too small': { directorySize: directorySize - 1 },
    'directory too large': { directorySize: directorySize + 1 },
    'second disk': { disk: 1 },
    'prefixed bytes': { prefix: Buffer.from('junk') },
    'comment too long': { commentLength: 1 },
    'trailing bytes': { comment: 'abc', commentLength: 0 },
    'end record in the comment': { comment: cat(record, [0]) },
    'zip64 locator in the comment': { comment: locator },
  }
  assert.ok(await list(zipOf(files)))
  assert.ok(await list(zipOf(files, { comment: 'hello' })))
  for (const [name, options] of Object.entries(bad)) assert.equal(await list(zipOf(files, options)), undefined, name)
})

test('entries the directory does not describe exactly do not parse', async () => {
  const hidden = zipOf([{ name: '../evil' }]).slice(0, 30 + 7 + 1)
  const unicodePath = cat(u16(0x7075), u16(1), [1])
  const bad = {
    'local name differs': [{ name: 'a', localName: 'b' }],
    'local name longer': [{ name: 'a', localName: 'ab' }],
    'local method differs': [{ name: 'a', localMethod: 8 }],
    'local flags differ': [{ name: 'a', localFlags: 8 }],
    'local sizes differ': [{ name: 'a', localSizes: [7, 2, 1] }],
    'stored sizes differ': [{ name: 'a', size: 2 }],
    'unknown method': [{ name: 'a', method: 12 }],
    'encrypted': [{ name: 'a', flags: 1 }],
    'other disk': [{ name: 'a', disk: 1 }],
    'data past the directory': [{ name: 'a', compressed: 1000, size: 1000 }],
    'hidden entry in a gap': [{ name: 'a', gap: hidden }],
    'hidden entry before the directory': [{ name: 'b' }, { name: 'a', gap: hidden }],
    'overlapping entries': [{ name: 'a' }, { name: 'a2', offset: 0 }],
    'offset past the file': [{ name: 'a', offset: 0xfffffff0 }],
    'duplicate names': [{ name: 'a' }, { name: 'a' }],
    'unicode path extra': [{ name: 'a', extra: unicodePath }],
    'local unicode path extra': [{ name: 'a', localExtra: unicodePath }],
    'broken extra': [{ name: 'a', extra: cat(u16(1), u16(9)) }],
  }
  for (const [name, files] of Object.entries(bad)) {
    assert.equal(await list(zipOf([manifest, ...files])), undefined, name)
  }
})

test('damaged bytes and a failing decoder never throw', async () => {
  const good = zipOf([manifest, { name: 'd/a', flags: 8 }])
  const { listEntries, entriesProblem } = await loadZip()
  for (let at = 0; at < good.length; at++) {
    for (const value of [0, 1, 0x7f, 0xff, good[at] ^ 8]) {
      const bytes = good.slice()
      bytes[at] = value
      const entries = listEntries(bytes, utf8)
      if (entries !== undefined) entriesProblem(entries)
    }
  }
  assert.equal(await list(good, () => { throw new Error('bad text') }), undefined)
})

test('zip64 markers in entries and a locator just before the end record do not parse', async () => {
  assert.equal(await list(zipOf([manifest, { name: 'a', method: 8, size: 0xffffffff }])), undefined)
  // with the longest comment the locator sits outside the comment search window
  const locator = cat(u32(0x07064b50), new Uint8Array(16))
  const last = { name: 'a', extra: cat(u16(0x9999), u16(20), locator) }
  assert.equal(await list(zipOf([manifest, last], { comment: new Uint8Array(65535) })), undefined)
})

test('names longer than the unpacker reads do not parse', async () => {
  // the system unpacker keeps only the first 255 bytes of a name
  assert.equal((await list(zipOf([manifest, { name: 'a'.repeat(255) }]))).length, 2)
  assert.equal(await list(zipOf([manifest, { name: 'a'.repeat(256) }])), undefined)
  assert.equal(await list(zipOf([manifest, { name: 'a'.repeat(252) + '/..b' }])), undefined)
  // the limit counts bytes, not characters: 86 characters here are 258 bytes
  assert.equal(await list(zipOf([manifest, { name: '星'.repeat(86) }])), undefined)
})

test('the key type is read from the public key itself', async () => {
  const { keyAlgorithm } = await load()
  for (const modulusLength of [1024, 2048, 3072, 4096]) {
    assert.equal(keyAlgorithm('rsa', keyPair('rsa', { modulusLength }).der), 'RSA' + modulusLength)
  }
  assert.equal(keyAlgorithm('ecdsa', curve.der), 'ECC256')
})

test('mismatched, oversized and damaged public keys have no key type', async () => {
  const { keyAlgorithm } = await load()
  const other = keyPair('ec', { namedCurve: 'secp256k1' }).der
  const wide = keyPair('ec', { namedCurve: 'secp384r1' }).der
  const pss = keyPair('rsa-pss', { modulusLength: 2048 }).der
  const refused = [
    ['rsa', curve.der], ['ecdsa', own.der], ['ecdsa', other], ['ecdsa', wide], ['rsa', pss], ['dsa', own.der],
    ['rsa', new Uint8Array(0)], ['rsa', cat(own.der, [0])], ['rsa', own.der.subarray(0, 293)],
    ['rsa', new Uint8Array(200000)], ['ecdsa', cat(curve.der, [0])],
    ['rsa', keyPair('rsa', { modulusLength: 8192, publicExponent: 65537 }).der],
  ]
  for (const [index, [algorithm, der]] of refused.entries()) {
    assert.equal(keyAlgorithm(algorithm, der), '', String(index))
  }
})
