import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { CaptureSwitch } = arkts('core/playback/CaptureSwitch', ['CaptureSwitch'])
const rules = arkts('core/playback/PlaybackRules', ['PlaybackPause', 'outputRoute', 'coveredMillis',
  'playbackMode', 'playbackAction'])
const { PlaybackPause, coveredMillis, playbackMode, playbackAction } = rules

test('暂停尊重实际输出设备、静音和播放状态，有设备时不读首选路由', () => {
  const speakers = [{ deviceType: 2 }], headset = [{ deviceType: 7 }]
  const stream = { rendererInfo: { usage: 12 }, deviceDescriptors: speakers }
  let active = false, muted = false, level = 5, routes = 0
  const audio = { DeviceType: { SPEAKER: 2 }, StreamUsage: { STREAM_USAGE_MOVIE: 12 }, getAudioManager: () => ({
    getStreamManager: () => ({ getCurrentAudioRendererInfoArraySync: () => [stream], isStreamActive: () => active }),
    getVolumeManager: () => ({ isSystemMutedForStream: () => muted, getVolumeByStream: () => level }),
    getRoutingManager: () => ({ getPreferredOutputDeviceForRendererInfoSync: () => { routes++; return speakers } })
  }) }
  const { probeOutput } = arkts('core/playback/OutputProbe', ['probeOutput'], { ...rules, audio })
  assert.equal(probeOutput().kind, '')
  active = true
  assert.equal(probeOutput().kind, 'media')
  muted = true
  assert.equal(probeOutput().kind, '')
  muted = false
  level = 0
  assert.equal(probeOutput().kind, '')
  level = 5
  stream.deviceDescriptors = headset
  assert.equal(probeOutput().kind, '')
  assert.equal(routes, 0)
  stream.deviceDescriptors = []
  assert.equal(probeOutput().kind, 'media')
  assert.equal(routes, 1)
})

test('不录音在连续两秒安静后才恢复，换档立即解除', () => {
  const p = new PlaybackPause()
  for (const [playing, now, expected] of [[true, 100, true], [false, 200, true], [true, 1100, true],
    [false, 1300, true], [false, 3299, true], [false, 3300, false], [true, 3500, true]]) {
    assert.equal(p.update('NoRecord', playing, now), expected)
  }
  assert.equal(p.update('Transcribe', true, 3501), false)
  assert.equal(p.update('NoRecord', false, 3502), false)
})

test('启动时已在播放不会打开麦克风，迟到的启动在手动停止时释放', async () => {
  const events = []
  const pending = Promise.withResolvers()
  const cap = new CaptureSwitch(async () => { events.push('+'); await pending.promise }, async () => { events.push('-') })
  await cap.setPaused(true)
  assert.deepEqual(events, [])
  const opening = cap.setPaused(false)
  await Promise.resolve()
  const closing = cap.close()
  assert.equal(cap.accepting, false)
  pending.resolve()
  await Promise.all([opening, closing, cap.setPaused(false)])
  await cap.setPaused(false)
  assert.equal(cap.accepting, false)
  assert.deepEqual(events, ['+', '-'])
})

test('物理停止失败后仍丢弃回调，下一次通知可重试，恢复顺序唯一', async () => {
  let fail = true
  const events = []
  const cap = new CaptureSwitch(async () => { events.push('+') }, async () => {
    events.push('-')
    if (fail) throw Error('busy')
  })
  await cap.setPaused(false)
  assert.equal(cap.accepting, true)
  await assert.rejects(cap.setPaused(true), /busy/)
  assert.equal(cap.accepting, false)
  fail = false
  const hold = cap.setPaused(true)
  await Promise.resolve()
  await Promise.all([hold, cap.setPaused(false), cap.setPaused(false)])
  assert.equal(cap.accepting, true)
  await cap.close()
  assert.deepEqual(events, ['+', '-', '-', '+', '-'])
})

test('截断首尾并合并重叠，满半段按当前外放选择处理', () => {
  const spans = [{ start: 900, end: 1500 }, { start: 300, end: 500 },
    { start: 0, end: 310 }, { start: 350, end: 430 }]
  assert.equal(coveredMillis(100, 900, spans), 500)
  assert.equal(coveredMillis(2000, 900, spans), 0)
  assert.equal(playbackMode('newer'), 'Digest')
  assert.equal(playbackAction('Skip', 1001, 500).skip, false)
  assert.equal(playbackAction('Skip', 1000, 500).skip, true)
  assert.equal(playbackAction('NoRecord', 1000, 500).review, true)
  assert.equal(playbackAction('Transcribe', 1000, 500).review, true)
  assert.equal(playbackAction('Digest', 1000, 500).review, false)
  assert.equal(playbackAction('Skip', 0, 0).skip, false)
})

import fs from 'node:fs'
import { work } from './backup_host.mjs'
const policy = arkts('core/playback/ClipPolicy', ['applyPlayback', 'clipPolicy', 'clipPrefix', 'clipId'], rules)
const { DigestReadiness } = arkts('core/DigestReadiness', ['DigestReadiness'])
const { Attribution } = arkts('core/Attribution', ['Attribution'], {
  MediaGuard: { ranges: () => [], describe: () => '', isMedia: () => false }, hilog: { info() {} }
})
const { speechSpans } = arkts('features/timeline/RawLinks', ['speechSpans'])
const start = new Date('2026-01-02T14:00:00').getTime()

function recorded(t) {
  const ctx = { filesDir: work(t) }
  const AppFlags = { playback: 'Skip' }
  const fileIo = {
    accessSync: fs.existsSync, statSync: fs.statSync, mkdirSync: (dir, recursive) => fs.mkdirSync(dir, { recursive }),
    listFileSync: fs.readdirSync, OpenMode: { READ_ONLY: 0 }, openSync: name => ({fd:fs.openSync(name, 'r')}),
    readSync: (fd, buf) => fs.readSync(fd, Buffer.from(buf)), closeSync: fs.closeSync, unlinkSync: fs.unlinkSync
  }
  const AtomicFile = {
    recover() {}, readText: name => fs.existsSync(name) ? fs.readFileSync(name, 'utf8') : '',
    readBytes: name => new Uint8Array(fs.readFileSync(name)).buffer,
    writeText: fs.writeFileSync, writeBytes: (name, buf) => fs.writeFileSync(name, Buffer.from(buf))
  }
  const hilog = { info() {} }
  const data = { ...policy, AudioPrep:{normalize: x=>x}, AtomicFile, fileIo, AppFlags, hilog, PlaybackStore: { overlap: () => 600 } }
  const { collectReadyPcm } = arkts('core/SpoolRecovery', ['collectReadyPcm'], data)
  const { SegmentStore } = arkts('core/SegmentStore', ['SegmentStore'], { ...data, collectReadyPcm })
  const { PlaybackReview } = arkts('core/playback/PlaybackReview', ['PlaybackReview'], {
    ...data, SegmentStore, AsrQueue: { readFailed: () => [] }
  })
  const clip = SegmentStore.save(ctx, new Float32Array(16000), start, 5)
  AppFlags.playback = 'Digest'
  return { ctx, SegmentStore, PlaybackReview, clip }
}

test('已跳过的 WAV 在重启、切换设置和回收 PCM 后仍不转写，手动补转只走本机且去重', t => {
  const { ctx, SegmentStore: store, PlaybackReview: review, clip } = recorded(t)
  fs.mkdirSync(ctx.filesDir+'/segment-spool')
  const spool = ctx.filesDir+'/segment-spool/'+start+'_5.pcm'
  fs.writeFileSync(spool, new Uint8Array(32000))
  assert.equal(store.recoverSpool(ctx), 0)
  assert.equal(fs.existsSync(spool), false)
  const pending = store.loadPending(ctx)
  assert.equal(pending.length, 0)
  const audio = review.list(ctx, clip.day)
  assert.equal(audio[0].id, clip.id)
  assert.equal(audio[0].duration, 1000)
  assert.equal(review.queue(ctx, '../bad', clip.id, pending), false)
  assert.equal(review.queue(ctx, clip.day, clip.id, pending), true)
  assert.equal(review.queue(ctx, clip.day, clip.id, pending), false)
  assert.equal(review.list(ctx, clip.day).length, 0)
  assert.equal(store.loadPending(ctx)[0].source, 'local')
  assert.equal(store.loadPending(ctx)[0].path, clip.path)
})

test('隐私预览包括没有文字的外放原声，清除后无法从旧列表补转', t => {
  const { ctx, PlaybackReview: review, clip } = recorded(t)
  assert.equal(review.range(ctx, start - 9000, start - 5, false).length, 0)
  assert.equal(review.range(ctx, start + 999, start + 3000, false).length, 1)
  assert.equal(review.range(ctx, start, start + 5000, true).length, 1)
  assert.equal(fs.existsSync(clip.path), false)
  assert.equal(review.queue(ctx, clip.day, clip.id, []), false)
})

test('暂不整理不参与定时整理和认人，授权须匹配最新整段，修改后重新加载才可放行', t => {
  const { ctx, PlaybackReview: review, clip } = recorded(t)
  const rows = [0,1].map(i => ({id:clip.id+'#'+(i+1), day:clip.day, startMs:start+500*i,
    durMs:500, text:'test'+i, spkName:'A', spkProfile:'P1', spkScore:0.9 }))
  policy.applyPlayback(clip, rows, 1000)
  assert.equal(rows[0].spkName,'外放')
  assert.equal(rows[0].spkProfile,'')
  assert.equal(rows[1].playbackMillis,600)
  assert.equal(Attribution.admit(rows).filed.length,0)
  assert.equal(DigestReadiness.readyRows(rows,1,2,start+500000).length,0)
  const other = {id:'sp',startMs:start-1000,durMs:800,text:'hi'}
  assert.equal(speechSpans([other,...rows,{...other,id:'q',startMs:start+1001}]).length,3)
  const p = ctx.filesDir+'/transcripts/'+clip.day+'.jsonl'
  fs.mkdirSync(ctx.filesDir+'/transcripts')
  const write = lines => fs.writeFileSync(p, lines.map(r=>JSON.stringify(r)).join('\n')+'\n')
  write([{...rows[0],text:'edited'},rows[1]])
  assert.equal(review.approve(ctx, rows), false)
  write([other,...rows])
  assert.equal(review.approve(ctx, rows.slice(0,1)),false)
  assert.equal(review.approve(ctx, rows),true)
  assert.equal(review.approve(ctx, rows),false)
  const result=fs.readFileSync(p,'utf8').trimEnd().split('\n').map(l=>JSON.parse(l))
  assert.deepEqual(result[0],other)
  const allowed=result.slice(1)
  assert.equal(Attribution.admit(allowed).filed.length,2)
  assert.equal(DigestReadiness.readyRows(allowed,1,2,start+500000).length,2)
})

test('只有少量外放时保留谈话，主动导入的录音不继承播放规则', () => {
  const path = policy.clipPrefix('Skip',1000,400)+'12-00-00-000_1234_1.wav'
  const row = { spkName:'A' }
  policy.applyPlayback({path,startMs:start},[row],1000)
  assert.equal(row.playbackDigest,0)
  assert.equal(row.spkName,'A')
  const imported = { spkName:'B' }
  policy.applyPlayback({path,importId:'file'},[imported],1000)
  assert.deepEqual(imported,{spkName:'B'})
})

test('同一时刻已有手机片段，恢复录音卡暂存时不能将两者合并',t=>{
  const {ctx,SegmentStore:store,clip}=recorded(t)
  const dir=ctx.filesDir+'/segment-spool'
  fs.mkdirSync(dir)
  for(const source of ['d3200','sonicloud'])fs.writeFileSync(dir+'/'+start+'_5_'+source+'.pcm',new Uint8Array(32000))
  assert.equal(store.recoverSpool(ctx),2)
  const pending=store.loadPending(ctx)
  assert.deepEqual([...pending.map(j=>j.cardKind)].sort(),['d3200','sonicloud'])
  for(const job of pending) {
    assert.notEqual(job.path,clip.path)
    assert.equal(fs.statSync(job.path).size,32044)
    assert(job.path.includes('live-'+job.cardKind+'-'))
  }
  assert.equal(store.recoverSpool(ctx),0)
  assert(fs.existsSync(clip.path))
})
