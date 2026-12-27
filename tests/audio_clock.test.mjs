import assert from 'node:assert/strict'
import { test } from 'node:test'
import { arkts } from './arkts.mjs'

const { AudioClock, segmentEpoch } = arkts('capture/AudioClock', ['AudioClock', 'segmentEpoch'])
const start = new Date(2026, 0, 1, 23, 59, 50).getTime()
const rate = 16000

test('模拟 8 小时非标采样速率，原话定位回到真实采集日，误差不随累计采样量增长', () => {
  const clock = new AudioClock(rate)
  let count = 0
  // 每块 100ms 实际时间，实际到达的音频样本少于标称数量。
  for (let i = 0; i < 8 * 36000; i++) {
    count += 1558
    clock.observe(count, 1558, start + (i + 1) * 100)
  }
  const fiveMinAgo = count - 3000 * 1558
  const expected = start + (8 * 3600 - 300) * 1000
  assert.ok(Math.abs(clock.epoch(fiveMinAgo) - expected) <= 4)
  assert.equal(new Date(clock.epoch(fiveMinAgo)).getDate(), 2)
  assert.equal(clock.epoch(0), 0)
  assert.equal(segmentEpoch(clock.epoch(fiveMinAgo), start, fiveMinAgo / rate), clock.epoch(fiveMinAgo))
  assert.equal(segmentEpoch(undefined, start, 5.5), start + 5500)
})

test('同一轮时钟兼容短时抖动，暂停、回拨和恢复后重新定位', () => {
  const clock = new AudioClock(rate)
  clock.observe(1600, 1600, start + 100)
  assert.equal(clock.epoch(160), start + 10)
  assert.equal(clock.discontinuity(1600, start + 700), false)
  assert.equal(clock.discontinuity(1600, start + 65000), true)
  assert.equal(clock.discontinuity(1600, start - 6000), true)
  clock.reset()
  assert.equal(clock.epoch(0), 0)
  clock.observe(1600, 1600, start + 65000)
  assert.equal(clock.epoch(0), start + 64900)
  assert.equal(clock.epoch(-2), 0)
})

test('恢复录音和按住说话不收取加入前的积压语音，收尾只交付一次', () => {
  const scheduled = []
  const { Recorder, MicBus } = arkts('core/Recorder', ['Recorder', 'MicBus'], {
    PlaybackStore: { localPlaying: () => false }, setTimeout: cb => scheduled.push(cb), hilog: { info() {} }
  })
  const recorder = new Recorder()
  const keeper = [], current = [], quick = []
  const emit = () => recorder.handle(new Int16Array([23, 21, 6, -5]).buffer)
  const listener = values => ({ onPcm: (_, seq) => values.push(seq) })
  const capture = listener(current), tap = listener(quick)
  recorder.running = true
  recorder.gate = { accepting:true }
  recorder.addSink(listener(keeper))
  emit()
  recorder.addSink(capture)
  MicBus.add(tap)
  emit()
  emit()
  recorder.finishSink(capture)
  assert.deepEqual(current, [2, 3])
  MicBus.remove(tap)
  emit()
  recorder.addSink(capture)
  MicBus.add(tap)
  emit()
  while (scheduled.length) scheduled.shift()()
  assert.deepEqual(keeper, [1, 2, 3, 4, 5])
  assert.deepEqual(current, [2, 3, 5])
  assert.deepEqual(quick, [5])
})

test('没有录音任务时仍可单独使用按住说话，松开后不保留新采样', () => {
  const { Recorder, MicBus } = arkts('core/Recorder', ['Recorder', 'MicBus'], {
    PlaybackStore: { localPlaying: () => false }, setTimeout: cb => cb()
  })
  const rec = new Recorder()
  const result = []
  const tap = { onPcm: (_, seq) => result.push(seq) }
  rec.running = true
  rec.gate = { accepting:true }
  MicBus.add(tap)
  rec.handle(new Int16Array([12, 1]).buffer)
  MicBus.remove(tap)
  rec.handle(new Int16Array([12, 1]).buffer)
  assert.deepEqual(result, [1])
  assert.equal(rec.bufferedSamples(), 0)
})

test('启动暂停按发起顺序执行，等待收口确认，错误和超时不阻塞下一次', async () => {
  const { CaptureTransitions } = arkts('capture/CaptureTransitions', ['CaptureTransitions'], { setTimeout, clearTimeout })
  const transitions = new CaptureTransitions()
  const events = []
  const stop = transitions.run(async () => {
    events.push('stop')
    const done = transitions.waitForStop(1000)
    setImmediate(() => transitions.finish(true))
    assert.equal(await done, true)
    events.push('stopped')
  })
  const resume = transitions.run(async () => { events.push('start') })
  await Promise.all([stop, resume])
  assert.deepEqual(events, ['stop', 'stopped', 'start'])
  await assert.rejects(transitions.run(async () => { throw Error('synthetic') }))
  const timed = await transitions.run(() => transitions.waitForStop(1))
  assert.equal(timed, false)
  await transitions.run(async () => events.push('last'))
  assert.equal(events.at(-1), 'last')
})

test('同秒连续重开不能覆盖前一场会话', () => {
  const dirs = new Set()
  const { SessionStore } = arkts('core/SessionStore', ['SessionStore'], {
    Date: class extends Date { static now() { return start } }, hilog: { info() {} },
    fileIo: { accessSync: d => dirs.has(d), mkdirSync: d => { assert.ok(!dirs.has(d)); dirs.add(d) } },
    AtomicFile: { writeText() {} }
  })
  const rec = new SessionStore()
  for (let i = 0; i < 3; i++) {
    rec.open({ filesDir: 'app' }, 1, 1)
    rec.close()
  }
  assert.equal(dirs.size, 4)
})

test('采集线程经过中断和重新开录后分别保留真实日期与文件内偏移，前滚不跨会话', () => {
  const out = [], begins = []
  const port = { postMessage: msg => out.push(msg) }
  const Config = class {}
  class Vad {
    config = { sileroVad: { windowSize: 512 } }
    frames = []
    item = undefined
    isDetected() { return this.frames.length > 0 }
    acceptWaveform(w) { this.frames.push(w) }
    isEmpty() { return this.item === undefined }
    reset() { this.frames = []; this.item = undefined }
    flush() {
      if (this.frames.length) {
        const samples = new Float32Array(512 * this.frames.length)
        this.frames.forEach((s, i) => samples.set(s, i * 512))
        this.item = { start: 0, samples }
      }
    }
    front() { return this.item }
    pop() { this.item = undefined }
  }
  class Spool {
    active = false
    init() {}
    isActive() { return this.active }
    begin(time) { this.active = true; begins.push(time) }
    writeFrame() {}
    finish() { this.active = false; return { id: 'synthetic' } }
    discard() { this.active = false }
  }
  arkts('workers/AsrWorker', [], {
    ...arkts('core/devices/LiveOrigin', ['differentInput','shiftOrigin']),
    worker: { workerPort: port }, process: { pid: 42 }, hilog: { info() {} }, SegmentSpoolWriter: Spool,
    AudioClock, Vad, VadConfig: Config, SileroVadConfig: Config, TenVadConfig: Config
  })
  const dispatch = data => port.onmessage({ data })
  dispatch({ msgType: 'init', context: {}, vadOnly: true, tier: 1 })
  const feed = (when, source) => {
    for (let i = 0; i < 20; i++) {
      const samples = Float32Array.from({ length: 512 }, (_, j) => Math.sin(j * 0.4) * 0.25)
      dispatch({ msgType: 'audio', samples, seq: i, atMs: when + (i + 1) * 32,
        card: source && {...source,from:source.from+i*512} })
    }
  }
  feed(start)
  feed(start + 60000)
  dispatch({ msgType: 'stop' })
  feed(start + 100000)
  dispatch({ msgType: 'stop' })
  assert.deepEqual(out.filter(m => m.msgType === 'error'), [])
  assert.equal(out.find(m => m.msgType === 'ready')?.ok, true)
  const audio = out.filter(m => m.msgType === 'segaudio')
  assert.deepEqual(begins, [start, start + 60000, start + 100000])
  assert.deepEqual(audio.map(m => m.capturedAtMs), begins)
  assert.deepEqual(audio.map(m => m.startSec), [0, 0.64, 0])
  assert.deepEqual(audio.map(m => m.index), [1, 2, 1])
  assert.deepEqual(out.filter(m => m.msgType === 'stopped').map(m => m.segments), [2, 1])
  out.length=0
  const live={kind:'d3200',key:'a',stream:1,from:320}
  feed(start)
  feed(start+640,live)
  feed(start+1280,{...live,from:320+10240+320})
  feed(start+1920,{...live,key:'b',from:0})
  feed(start+2560)
  dispatch({msgType:'stop'})
  assert.deepEqual(out.filter(m=>m.msgType==='error'),[])
  const saved=out.filter(m=>m.msgType==='segaudio')
  assert.deepEqual(saved.map(m=>m.card?.from),[undefined,320,10880,0,undefined])
  assert.deepEqual(saved.map(m=>m.card?.key),[undefined,'a','a','b',undefined])
  assert.ok(saved.every(m=>m.samples.length===10240))
})
