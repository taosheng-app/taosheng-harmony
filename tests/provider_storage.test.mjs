import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { test } from 'node:test'
import { arkts } from './arkts.mjs'

const ctx = { filesDir: 'app' }
const file = 'app/providers.json'
const rec = { id: 'a', name: '示例', baseUrl: 'https://example.invalid', model: 'm', apiKey: 'fixture-key', enabled: true }

function setup() {
  const store = new Map(), files = new Map(), fail = {}
  const alias = attrs => new TextDecoder().decode(attrs.get('a'))
  const asset = {
    Tag: { ALIAS: 'a', SECRET: 's', ACCESSIBILITY: 'p', RETURN_TYPE: 'r' },
    Accessibility: { DEVICE_FIRST_UNLOCKED: 1 }, ReturnType: { ALL: 0 },
    addSync(attrs) {
      assert.equal(attrs.get('p'), 1)
      if (fail.add) throw Error('locked')
      store.set(alias(attrs), attrs)
    },
    querySync(q) { return store.has(alias(q)) ? [store.get(alias(q))] : [] },
    removeSync(q) { store.delete(alias(q)) }
  }
  const fileIo = { accessSync: p => files.has(p), unlinkSync: p => files.delete(p) }
  const AtomicFile = {
    recover() {}, encodeUtf8: s => new TextEncoder().encode(s).buffer,
    decodeUtf8: buf => new TextDecoder().decode(buf),
    readText(p) { if (fail.read) throw Error('short'); return files.get(p) },
    writeText(p, s) { if (fail.write) throw Error('full'); files.set(p, s) }
  }
  const { ProviderStorage } = arkts('core/ProviderStorage', ['ProviderStorage'], {
    asset, util: { generateRandomUUID: () => randomUUID() }, fileIo, AtomicFile, Uint8Array
  })
  const { Providers } = arkts('core/Providers', ['Providers'], {
    ProviderStorage, hilog: { info() {} }, LocalSecrets: { load: () => ({ minimax: { baseUrl: '' }, ark: { baseUrl: '' } }) }
  })
  return { ProviderStorage, Providers, files, store, fail }
}

test('模型清单不写入密钥。仅加密备份可生成可迁移的快照', () => {
  const { ProviderStorage, Providers, files, store } = setup()
  assert.equal(Providers.upsert(ctx, rec), true)
  assert.equal(Providers.primary, rec.id)
  assert.ok(!files.get(file).includes(rec.apiKey))
  assert.equal(store.size, 1)
  assert.equal(ProviderStorage.read(file).items[0].apiKey, rec.apiKey)
  assert.throws(() => ProviderStorage.stageEncryptedBackup(file, 'export', false))
  assert.equal(files.has('export'), false)
  ProviderStorage.stageEncryptedBackup(file, 'portable', true)
  const portable = JSON.parse(files.get('portable'))
  assert.equal(portable.items[0].apiKey, rec.apiKey)
  assert.equal(portable.items[0].keyRef, undefined)
  assert.equal(Providers.remove(ctx, rec.id), true)
  assert.equal(store.size, 0)
})

test('旧版迁移与新配置在写入失败时保留旧值，切换主用无需重建密钥', () => {
  const { Providers, files, store, fail } = setup()
  files.set(file, JSON.stringify({ items: [rec], primary: rec.id }))
  fail.add = true
  Providers.load(ctx)
  assert.equal(Providers.ordered()[0].apiKey, rec.apiKey)
  assert.ok(files.get(file).includes(rec.apiKey))
  fail.add = false
  Providers.loaded = false
  Providers.load(ctx)
  assert.ok(!files.get(file).includes(rec.apiKey))
  const original = files.get(file)
  fail.write = true
  assert.equal(Providers.upsert(ctx, { ...rec, apiKey: 'changed' }), false)
  assert.equal(Providers.remove(ctx, 'a'), false)
  assert.equal(store.size, 1)
  assert.equal(files.get(file), original)
  assert.equal(Providers.byId('a').apiKey, rec.apiKey)
  fail.write = false
  assert.equal(Providers.upsert(ctx, { ...rec, id: 'b' }), true)
  const refs = [...store.keys()]
  assert.equal(Providers.setPrimary(ctx, 'b'), true)
  assert.deepEqual([...store.keys()], refs)
})

test('原始文件损坏或读取不全时不覆盖、不回退到空配置', () => {
  for (const bad of ['{', '{"broken":[]}', '{"items":[{}]}', '']) {
    const { Providers, files } = setup()
    files.set(file, bad)
    Providers.load(ctx)
    assert.equal(Providers.readFailed, true)
    assert.equal(Providers.upsert(ctx, rec), false)
    assert.equal(files.get(file), bad)
  }
  const { Providers, files, fail } = setup()
  files.set(file, JSON.stringify({ items: [rec] }))
  fail.read = true
  assert.equal(Providers.upsert(ctx, rec), false)
  assert.ok(files.get(file).includes(rec.apiKey))
})

test('引用与服务商和地址绑定，修改清单不能让已有密钥发往新域名', () => {
  const { ProviderStorage, Providers, files } = setup()
  Providers.upsert(ctx, rec)
  files.set(file, files.get(file).replace('example.invalid', 'other.invalid'))
  assert.throws(() => ProviderStorage.read(file), /wrong_key_binding/)
})
