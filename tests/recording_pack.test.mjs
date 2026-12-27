import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { arkts } from './arkts.mjs'

const base = new URL('../entry/src/main/resources/base/element/', import.meta.url)
const words = Object.fromEntries(readdirSync(base).filter(x => x.startsWith('ui_') && x.endsWith('.json'))
  .flatMap(x => JSON.parse(readFileSync(new URL(x, base))).string.map(it => [it.name, it.value])))
const resources = { $r: name => words[name.split('.').pop()],
  UiLanguage: { text: (s, args = []) => s.replace(/\{(\d+)\}/g, (_, i) => args[+i]) } }
const files = arkts('core/recordings/RecordingFile', ['recordingFile'])
const pack = arkts('core/recordings/RecordingSelection', ['packDay', 'dayTime', 'packPresets', 'packFileName',
  'clipName', 'clipWords', 'selectRecordings', 'estimateRecordings', 'packEntries'], resources)
const day = '2026-12-25'
const at = pack.dayTime(day, 555)
const range = { from: at, to: at + 24000, wholeDays: false }

test('录音包使用本地自然日，跨月和跨年保留日期，缺少今日原声也可选择旧日', () => {
  const now = pack.dayTime('2027-01-01', 10)
  const p = pack.packPresets(['2026-12-21', '2026-12-24', '2026-12-31', '2027-01-01'], now)
  assert.equal(Array.from(p, x => x.title).join(','), '今天,昨天,最近 3 天,全部 4 天')
  assert.equal(p[1].range.to + 1, p[0].range.from)
  assert.equal(pack.packFileName(p[2].range), '涛声录音 2026-12-30 至 2027-01-01.zip')
  assert.equal(pack.packPresets([day], now)[0].range.from, pack.dayTime(day))
  assert.equal(pack.packPresets([], now).length, 0)
  assert.throws(() => pack.selectRecordings([], { from: 5, to: 1 }, {}), /range/)
})

test('原声、标为外放的录音和睡眠声音分别计数，按开始时间含首尾且默认不附睡眠声音', () => {
  const item = (sec, excluded = false, night = false) => ({
    id: String(sec), at: at + sec * 1000, day, source: 'segments/day/' + sec + '.wav', duration: 1000,
    size: 32044, excluded, night, text: '我：第一句\n另一位：第二句', label: '碰头', speaker: 'S0'
  })
  const all = [item(24), item(-1), item(15,true), item(25), item(21,false,true), item(0)]
  const options = { withText:true, skipMedia:true, withNight:false }
  const picked = pack.selectRecordings(all, range, options)
  assert.equal(Array.from(picked, p => p.id).join(','), '0,24')
  const summary = pack.estimateRecordings(all, range, options)
  assert.deepEqual({ ...summary }, { days:1, segments:2, nights:1, bytes:64088, millis:2000 })
  const r = pack.packEntries(picked, true)
  assert.equal(r.names[0], day+'/'+day+' 09.15 碰头.wav')
  assert.equal(r.names[3], day+'/'+day+' 09.15 碰头 2.txt')
  assert.equal(r.names[4], '原话.txt')
  assert.equal(r.contents[4].trim().split('\n').length, 2)
  const more = pack.selectRecordings(all, range, { withNight:true, skipMedia:false })
  assert.equal(more.length, 4)
  const justAudio = pack.packEntries(more, false)
  assert.equal(justAudio.names.filter(x => x.endsWith('.txt')).length, 0)
  assert.equal(justAudio.names.filter(x => x.startsWith('睡眠声音/')).length, 1)
})

test('只导出本机录音，不含导入、已删、软链或重名段，同一 WAV 下多句聚合', async () => {
  const file = (n, prefix = '') => prefix+'09-15-00-035_'+(at+n)+'_'+n+'.wav'
  const names = [file(0), file(0), file(1,'hold-300-'), file(2), file(3), file(4), file(5,'live-d3200-')]
  const line = (n, text) => ({ id:day+'_'+(at+n)+'_'+n, text, startMs:at+n, day, spkName:'甲' })
  const rows = [line(0,'同一句'), {...line(0,'第二句'), id:line(0).id+'#1'}, {...line(2,'导入'), importId:'A'}, line(5,'外接')]
  const { recordingCatalog } = arkts('core/recordings/RecordingCatalog', ['recordingCatalog'], {
    ...resources, ...files, ...pack, coopTick:async()=>{},
    SegmentStore: { loadTranscripts:()=>rows, loadTombstones:()=>[line(3).id] },
    SleepStore: { list:()=>[] }, EnvSound:{ flagged:()=>[] },
    MediaGuard: { ranges:()=>[], isMedia:()=>false },
    MemoryStore: { loadDay:()=>({events:[{from:1,to:2,title:'讨论 / 计划！'}]}) },
    fileIo:{ accessSync:()=>true, listFile:async dir=>dir.endsWith(day) ? names : [day],
      lstatSync:p=>({isFile:()=>true,isDirectory:()=>true,isSymbolicLink:()=>p.endsWith(file(4)),size:32044}) }
  })
  const clips = await recordingCatalog({ filesDir:'/app' }, ()=>false)
  assert.equal(clips.length,3)
  assert.equal(clips[0].text,'甲：同一句\n甲：第二句')
  assert.equal(clips[0].label,'讨论 计划')
  assert.equal(clips[1].excluded,true)
  assert.ok(clips[2].source.includes('live-d3200-'))
  assert.equal(files.recordingFile(day,'../../secret.wav'),undefined)
  assert.equal(files.recordingFile(day,file(5,'text-110-live-sonicloud-')).playback,true)
  assert.equal(files.recordingFile(day,file(5,'part-110-live-sonicloud-')).playback,false)
})
