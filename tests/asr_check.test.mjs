import assert from 'node:assert/strict'
import { test } from 'node:test'
import { arkts } from './arkts.mjs'

function setup(res) {
  const calls = []
  const ctx = { cacheDir: 'cache', resourceManager: { getRawFileContentSync(name) {
    assert.equal(name, 'asr-test.wav')
    return new Uint8Array([0, 1, 2, 0]).subarray(1, 3)
  } } }
  const channel = name => ({ transcribe(...args) { calls.push([name, ...args]); return res } })
  const { checkAsr } = arkts('core/AsrCheck', ['checkAsr'], {
    ASR_LOCAL: 'local', ASR_DOUBAO: 'doubao', ASR_CUSTOM: 'custom',
    AsrRouter: { ready: () => true, separateSpeakers: () => true },
    AtomicFile: { writeBytes(path, b) { assert.deepEqual([...new Uint8Array(b)], [1, 2]); calls.push(['write', path]) } },
    fileIo: { unlinkSync(path) { calls.push(['clean', path]) } },
    CloudAsr: channel('custom'), LocalAsr: channel('local'), DoubaoAsr: channel('doubao')
  })
  return { ctx, checkAsr, calls }
}

test('本机自检用随包样音，不经云端，显示实际计算设备', async () => {
  const { ctx, checkAsr, calls } = setup({ ok: true, text: '今天开会', segments: [], localBackend: 'CPU' })
  const r = await checkAsr(ctx, 'local')
  assert.equal(r.ok, true)
  assert.match(r.message, /CPU.*今天开会/)
  assert.deepEqual(calls.map(c => c[0]), ['write', 'local', 'clean'])
  assert.equal(calls[1][3].selfTest, true)
  assert.equal(calls[0][1], calls[1][2])
  assert.equal(calls[0][1], calls[2][1])
})

test('单独验证选中通道，不带用户热词，不因 HTTP 成功误报转写成功', async () => {
  for (const target of ['doubao', 'custom']) {
    const { ctx, checkAsr, calls } = setup({ ok: true, httpCode: 200, segments: [], text: ' ' })
    const r = await checkAsr(ctx, target)
    assert.equal(r.ok, false)
    assert.match(r.message, /没有识别/)
    assert.deepEqual(calls.map(c => c[0]), ['write', target, 'clean'])
    assert.equal(calls[1].at(-1), false)
  }
})

test('通道错误显示状态码，不回显服务原文，不改用其他服务', async () => {
  const { ctx, checkAsr, calls } = setup({ ok: false, httpCode: 401, err: 'example-response' })
  const r = await checkAsr(ctx, 'doubao')
  assert.match(r.message, /401/)
  assert.doesNotMatch(r.message, /example-response/)
  assert.deepEqual(calls.map(c => c[0]), ['write', 'doubao', 'clean'])
})

test('自检资源缺失时说明原因，未知通道不外发', async () => {
  const { ctx, checkAsr, calls } = setup({})
  ctx.resourceManager.getRawFileContentSync = () => { throw new Error('Invalid relative path') }
  assert.match((await checkAsr(ctx, 'local')).message, /缺少测试音频/)
  assert.equal((await checkAsr(ctx, 'unknown')).ok, false)
  assert.equal(calls.length, 0)
})
