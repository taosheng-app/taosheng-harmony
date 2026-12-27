import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { GENERAL, SHORT } = arkts('core/NpuManifest', ['GENERAL', 'SHORT'])
function setup() {
  const files = new Map(), calls = [], LocalAsr = { modelRevision: 0 }
  const options = { corrupt: -1, free: 3e9, pause: -1 }
  const fileIo = {
    accessSync: p => files.has(p), mkdirSync() {}, unlinkSync: p => files.delete(p),
    statSync: p => ({ isFile: () => true, size: files.get(p).size }),
    renameSync(src, dst) { files.set(dst, files.get(src)); files.delete(src) }
  }
  const rcp = {
    Request: class { constructor(url) { this.url = url } },
    createSession: () => ({ close() {}, cancel() {}, async fetch(req) {
      calls.push(req.url)
      const [, short, index] = req.url.match(/\/npu_om(128)?\/sv_chunk(\d).om$/)
      const shard = (short ? SHORT : GENERAL)[index]
      files.set(req.destination.file, +index === options.corrupt ? { ...shard, sha: 'wrong' } : shard)
      if (+index === options.pause) NpuPacks.cancel()
      return { statusCode: 200 }
    } })
  }
  const { NpuPacks } = arkts('core/NpuPacks', ['NpuPacks'], {
    GENERAL, SHORT, fileIo, LocalAsr, rcp, statfs: { getFreeSize: async () => options.free },
    hash: { hash: async p => files.get(p).sha }
  })
  return { packs: NpuPacks, files, calls, options, LocalAsr }
}

test('independent verified groups, mandatory general first, reload on next decode', async () => {
  const { packs, calls, LocalAsr } = setup()
  await packs.install('app', true)
  assert.equal(calls.length, 0)
  await packs.install('app', false)
  assert.equal(packs.ready('app', false), true)
  assert.equal(packs.ready('app', true), false)
  await packs.install('app', true)
  assert.equal(packs.ready('app', true), true)
  assert.equal(calls.length, 14)
  assert.equal(LocalAsr.modelRevision, 2)
  assert.equal([...GENERAL, ...SHORT].reduce((n, s) => n + s.size, 0), 1874934884)
})

test('same-length corrupt response is not installed, retry keeps verified shards', async () => {
  const { packs, files, calls, options, LocalAsr } = setup()
  options.corrupt = 3
  await packs.install('app', false)
  assert.equal(packs.error, 'retry')
  assert.equal(files.size, 3)
  assert.equal(LocalAsr.modelRevision, 0)
  options.corrupt = -1
  await packs.install('app', false)
  assert.equal(calls.length, 8)
  assert.equal(files.size, 7)
  assert.equal(packs.ready('app', false), true)
})

test('insufficient space, pause and concurrent tap preserve previous work', async () => {
  const { packs, files, calls, options } = setup()
  options.free = 1e8
  await packs.install('app', false)
  assert.equal(packs.error, 'space')
  assert.equal(calls.length, 0)
  options.free = 3e9
  options.pause = 2
  await Promise.all([packs.install('app', false), packs.install('app', false)])
  assert.equal(files.size, 2)
  assert.equal(calls.length, 3)
  assert.equal(packs.busy, false)
  assert.equal(packs.error, '')
})

test('storage removal only clears requested shards, preserving bundled CPU and unrelated files', async () => {
  const { packs, files, LocalAsr } = setup()
  files.set('app/om/unrelated', {})
  files.set('app/segments/record.wav', {})
  await packs.install('app', false)
  await packs.install('app', true)
  assert.equal(packs.remove('app', true), true)
  assert.equal(packs.ready('app', true), false)
  assert.equal(packs.ready('app', false), true)
  assert.equal(packs.remove('app', false), true)
  assert.deepEqual([...files.keys()], ['app/om/unrelated', 'app/segments/record.wav'])
  assert.equal(LocalAsr.modelRevision, 4)
})
