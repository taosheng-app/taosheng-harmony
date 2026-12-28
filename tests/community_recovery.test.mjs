import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { isMorningWakeMinute, earlyWakeConfirmed, AUTO_RESLEEP_MS } = arkts('capture/WakeWindow',
  ['isMorningWakeMinute', 'earlyWakeConfirmed', 'AUTO_RESLEEP_MS'])
const { CaptureSwitch } = arkts('core/playback/CaptureSwitch', ['CaptureSwitch'])
const hints = ['MUTE', 'UNMUTE', 'PAUSE', 'RESUME', 'STOP']
const { Recorder } = arkts('core/Recorder', ['Recorder'], {
  hilog: { info() {} }, PlaybackStore: { localPlaying: () => false },
  audio: { InterruptHint: Object.fromEntries(hints.map(h => ['INTERRUPT_HINT_' + h, h])) }
})
const tick = () => new Promise(resolve => setImmediate(resolve))

test('晚间亮屏不能结束整夜，凌晨活动需要等到 05:45，安静 15 分钟可撤销', () => {
  for (let i = 0; i < 1440; i++) {
    assert.equal(isMorningWakeMinute(i), i >= 300 && i < 1080)
    assert.equal(earlyWakeConfirmed(i), i >= 345 && i < 1080)
  }
  assert.equal(AUTO_RESLEEP_MS, 900000)
})

async function fixture() {
  const rec = new Recorder()
  const starts = []
  const changes = []
  rec.onMicGap = muted => changes.push(muted)
  rec.running = true
  rec.scheduleDrain = () => {}
  let first = true
  rec.gate = new CaptureSwitch(async () => {
    if (first) { first = false; return }
    await new Promise(resolve => starts.push(resolve))
  }, async () => {})
  await rec.gate.setPaused(false)
  return { rec, starts, changes, send: hintType => rec.onAudioInterrupt({ hintType }) }
}

test('系统静音期间原始输入清零但保留时长，解除后恢复', async () => {
  const { rec, send, changes } = await fixture()
  send('MUTE')
  send('MUTE')
  rec.enqueue(new Float32Array([1, 1]))
  assert.equal(rec.mutedSystemSamples(), 2)
  assert.equal(rec.pending[0].data[0], 0)
  send('UNMUTE')
  rec.enqueue(new Float32Array([1]))
  assert.equal(rec.pending[1].data[0], 1)
  assert.equal(rec.totalSamples(), 3)
  assert.deepEqual(changes, [true, false])
})

for (const next of ['PAUSE', 'MUTE']) {
  test('恢复过程中再次收到 ' + next + '，旧回调及重复恢复不能解除新打断', async () => {
    const { rec, starts, changes, send } = await fixture()
    send('PAUSE')
    send('RESUME')
    await tick()
    send('RESUME')
    await tick()
    assert.equal(rec.isSystemMuted(), true)
    assert.equal(starts.length, 1)
    send(next)
    if (next === 'PAUSE') send('RESUME')
    starts[0]()
    await tick()
    assert.equal(rec.isSystemMuted(), true)
    if (next === 'PAUSE') starts[1]()
    else send('UNMUTE')
    await tick()
    assert.deepEqual(changes, [true, false])
  })
}

test('外放暂停或手动关闭后，恢复通知不能重新打开麦克风', async () => {
  for (const close of [true, false]) {
    const { rec, starts, send } = await fixture()
    send('PAUSE')
    if (close) await rec.gate.close()
    else await rec.gate.setPaused(true)
    send('RESUME')
    await tick()
    assert.equal(starts.length, 0)
    assert.equal(rec.gate.accepting, false)
  }
})

test('历史推送复用当天的数据并分片，切换日期不会读到前一天内容', async () => {
  const reads = []
  let steps = 0
  const { MemoryDocs } = arkts('core/MemoryDocs', ['MemoryDocs'], {
    MemoryStore: {
      transcripts: (_, day) => { reads.push(day); return [] },
      loadDay: () => ({ events: [] })
    },
    Slicer: class { async step() { steps++ } },
    Stars: { load: () => [] }, Diary: { load() {} }, DocIds: { ensure() {} }
  })
  MemoryDocs.allDocItems = () => ['2026-01-01', '2026-01-01', '2026-01-02'].map(day => ({ day, category: '待办' }))
  MemoryDocs.itemLine = it => it.day
  const docs = await MemoryDocs.buildCatalog({}, { byCategory: true, todos: true })
  assert.deepEqual(reads, ['2026-01-01', '2026-01-02'])
  assert.equal(steps, 33)
  assert.match(docs.find(d => d.path === 'todos-and-appointments.md').md, /2026-01-01\n2026-01-01\n2026-01-02/)
})

test('晨间短亮屏后安静或再次打鼾，丢弃待确认的起床时间，迟到的旧鼾声不影响新活动', () => {
  const { reslept } = arkts('capture/WakeWindow', ['reslept'])
  const last = new Date(2026, 11, 28, 5, 15, 10).getTime()
  assert.equal(reslept(last + 899999, last, false), false)
  assert.equal(reslept(last + 900000, last, false), true)
  assert.equal(reslept(last + 1000, last, true), true)
  assert.equal(reslept(last - 1000, last, true), false)
})

test('手机麦克风静音时，独立录音卡的输入和首页状态保持一致', async () => {
  const { rec, send } = await fixture()
  rec.addSink({ onPcm() {} })
  send('MUTE')
  assert.equal(rec.inputMuted(), true)
  assert.equal(rec.cardSamples(new Float32Array([0.75]), { id: 'test' }), true)
  assert.equal(rec.inputMuted(), false)
  assert.equal(rec.pending[0].data[0], 0.75)
  rec.cardEnded()
  assert.equal(rec.inputMuted(), true)
})
