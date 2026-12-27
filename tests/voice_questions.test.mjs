import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

function setup() {
  const row = { id: 'mic_1000_1', text: '示例', durMs: 2600, startMs: 1000 }
  const rows = [row]
  let path = 'sample.wav'
  const writes = []
  const Labels = {
    segIndex: () => new Map([['1000_1', path]]),
    segPath: () => path,
    mark: (...args) => { writes.push(args.slice(2)); return { ok: true } },
    clearIdentity: (...args) => { writes.push(args.slice(2)); return true }
  }
  const funcs = arkts('core/VoiceQuestions', ['voiceQuestions', 'reviewable', 'answerVoice'], {
    coopTick: async () => {}, Labels, SegmentStore: { loadTranscripts: () => rows }
  })
  return { ...funcs, row, rows, writes, remove: () => { path = '' } }
}

test('声纹核对排除重叠、手工标记、导入和外放，退出不写入', async () => {
  const s = setup()
  assert.ok(s.reviewable(s.row))
  for (const flag of ['spkManual','spkNotMe','overlap','importId','playbackDigest','playbackMillis','splitOf','autoJoin']) {
    assert.ok(!s.reviewable({ ...s.row, [flag]: true }), flag)
  }
  for (const field of [{ id:'mic_1000_1#2' },{ text:' ' },{ spkName:'别人' },{ durMs:18000 }]) {
    assert.ok(!s.reviewable({ ...s.row,...field }))
  }
  assert.equal((await s.voiceQuestions({}, () => false)).length, 0)
  s.remove()
  assert.equal((await s.voiceQuestions({}, () => true)).length, 0)
  assert.equal(s.writes.length, 0)
})

test('核对前复查原文、标记和文件，只有确认的句子会改动', async () => {
  for (const me of [true, false]) {
    const s = setup()
    const [q] = await s.voiceQuestions({}, () => true)
    assert.equal(q.path, 'sample.wav')
    s.row.text = '修改'
    assert.equal(s.answerVoice({}, q, me), false)
    s.row.text = q.text
    s.row.spkManual = true
    assert.equal(s.answerVoice({}, q, me), false)
    s.row.spkManual = false
    assert.equal(s.answerVoice({}, q, me), true)
    s.remove()
    assert.equal(s.answerVoice({}, q, me), false)
    assert.deepEqual(s.writes, [me ? [q.id, '我', -1, -1, false, true, false] : [q.id, true, true]])
  }
})
