import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const manifest = arkts('core/NpuManifest', ['GENERAL', 'SHORT', 'Q8_GENERAL', 'Q8_SHORT'])

function setup() {
  const files = new Map(), LocalAsr = { modelRevision: 0 }
  const fileIo = {
    accessSync: p => files.has(p),
    unlinkSync: p => files.delete(p),
    statSync: p => ({ isFile: () => true, size: files.get(p).size })
  }
  const helpers = arkts('core/NpuFiles', ['directory', 'groupReady'], { ...manifest, fileIo })
  const { NpuPacks } = arkts('core/NpuPacks', ['NpuPacks'], { ...manifest, ...helpers, fileIo, LocalAsr })
  return { files, LocalAsr, NpuPacks, ...helpers }
}

test('legacy cleanup is explicit, selective and leaves built-in files alone', () => {
  const { files, NpuPacks, groupReady } = setup()
  const unrelated = ['app/om/other', 'app/om128/other', 'app/a.wav', 'kirin/sensevoice.q8']
  unrelated.forEach(name => files.set(name, {}))
  for (const [key, dir] of [['GENERAL', 'om'], ['SHORT', 'om128']]) {
    for (const [prefix, suffix] of [['Q8_', 'q8'], ['', 'om']]) {
      manifest[prefix + key].forEach((f, i) => files.set('app/' + dir + '/sv_chunk' + i + '.' + suffix, f))
    }
    files.set('app/' + dir + '/download.part', {})
  }
  assert.equal(groupReady('app', true, true), true)
  assert.equal(NpuPacks.remove('app', true), true)
  assert.equal(groupReady('app', false, true), true)
  assert.equal(groupReady('app', true, true), false)
  assert.equal(groupReady('app', true, false), false)
  assert.equal(NpuPacks.remove('app', false), true)
  assert.deepEqual([...files.keys()], unrelated)
  assert.equal(NpuPacks.install, undefined)
})

test('incomplete or mismatched legacy shards never qualify', () => {
  const { files, groupReady } = setup()
  manifest.Q8_GENERAL.forEach((f, i) => files.set('app/om/sv_chunk' + i + '.q8', f))
  files.set('app/om/sv_chunk6.q8', manifest.GENERAL[6])
  assert.equal(groupReady('app', false, true), false)
  assert.equal(groupReady('app', false, false), false)
})
