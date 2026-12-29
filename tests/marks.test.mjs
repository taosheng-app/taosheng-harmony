import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const ctx = { filesDir: 'data' }
const day = '2026-04-11'
const at = new Date(day+'T10:00:00').getTime()
const row = (id, startMs = at, durMs = 2000) => ({
  id, startMs, durMs, day, spkName:'我', text:'原话', speaker:1
})

function setup(rows=[]) {
  const files = new Map()
  const AtomicFile = { recover(){}, readText:k=>files.get(k), writeText:(k,s)=>files.set(k,s) }
  const SegmentStore = {loadTranscripts:(_,d)=>rows.filter(r=>r.day===d),
    findSegment:()=>'/audio.wav',readWavDurationMs:()=>30000}
  const env = {AtomicFile, SegmentStore, files, fileIo:{accessSync:k=>files.has(k)},hilog:{info(){}}}
  for(const name of ['Marks','LineMarks','Topic','MarkBook','Privacy','Export']) {
    Object.assign(env,arkts('core/'+name,[name],{...env,MemoryStore:{allDays:()=>[]}}))
  }
  files.set('data/topics.json',JSON.stringify({seq:1,list:[{id:1,kind:'Meeting',marks:[],spans:[]}]}))
  return env
}

test('前两分钟和后一分钟均参与整理，只有命中的句子定位到星标',()=>{
  const rows=[row('a',at-119000),row('b'),row('c',at+59000),row('d',at+60000)]
  const {Marks,MarkBook}=setup(rows)
  const m=MarkBook.record(ctx,0,at)
  assert.equal(Marks.startOf(m),at-120000)
  assert.equal(Marks.endOf(m),at+60000)
  const regions=Marks.regionsFor([m],rows,0,rows.length)
  assert.deepEqual([...regions[0].lines],[1,2,3])
  assert.deepEqual([...MarkBook.index(ctx,day,rows).byRow.keys()],['b'])
  Marks.saveSettings(ctx,30000,300000)
  assert.equal(MarkBook.record(ctx,0,at+350).afterMs,300000)
  assert.equal(Marks.load(ctx)[0].afterMs,60000)
})

test('旧专题只存时间，补记、备注、撤销不会被晚到的纪要覆盖，日常整理独立',()=>{
  const {files,Marks,Topic,MarkBook}=setup()
  files.set('data/topics.json',JSON.stringify({seq:1,list:[{id:1,marks:[{at}]}]}))
  const stale=Topic.byId(ctx,1)
  const old=MarkBook.all(ctx)[0]
  assert.equal(old.beforeMs,120000)
  assert.equal(old.afterMs,60000)
  const a=MarkBook.record(ctx,1,at+350), b=MarkBook.record(ctx,1,at+700)
  assert.ok(MarkBook.note(ctx,a,'  备注  '))
  assert.ok(MarkBook.remove(ctx,b))
  stale.summary='纪要'
  Topic.update(ctx,stale)
  const saved=MarkBook.index(ctx,day,[]).dayMarks
  assert.deepEqual(Array.from(saved,m=>m.at),[at+350,at])
  assert.equal(saved[0].label,'备注')
  assert.equal(Marks.load(ctx).length,0)
  assert.ok(MarkBook.note(ctx,a,'    '))
  assert.equal(MarkBook.index(ctx,day,[]).dayMarks[0].label,'')
  assert.ok(MarkBook.remove(ctx,old))
  assert.equal(Topic.byId(ctx,1).marks.length,1)
})

test('重叠时精确定位同一段和原话，现场不匹配导入，停顿只回看十秒',()=>{
  const {LineMarks}=setup()
  const a=row('seg#1'), b=row('seg#2'), imported={...row('zzz#3',at+20),importId:1}
  const match=(source,time)=>LineMarks.match({source,at:time},[a,b,imported])
  assert.equal(match(LineMarks.source(a,true),at),a)
  assert.equal(match('Line#seg#99',at),b)
  assert.equal(match('Line#seg#99',at+2000),undefined)
  assert.equal(match('Recording',at-1),undefined)
  assert.equal(match('Recording',at+50),b)
  assert.equal(match('Topic',at+12000),b)
  assert.equal(match('Topic',at+12001),undefined)
  assert.equal(match('Playback#zzz',at+350),imported)
  assert.equal(match('Playback#none',at),undefined)
})

test('回放用真实音源起点和播放位置，不将当前时间或其他播放器当回放',()=>{
  const {MarkBook}=setup()
  const r=row('seg_'+at+'_1#2',at+500)
  assert.equal(MarkBook.playback(ctx,r,'/audio.wav',1600).at,at+1600)
  assert.equal(MarkBook.playback(ctx,r,'/wrong.wav',200),undefined)
  assert.equal(MarkBook.playback(ctx,r,'/audio.wav',-1),undefined)
})

test('跨零点的标记归入次日，能定位前一天的最后一句',()=>{
  const t=new Date(day+'T23:59:59').getTime()
  const rows=[row('a',t,1000)]
  const {MarkBook}=setup(rows)
  MarkBook.record(ctx,0,t+2000)
  const next=MarkBook.index(ctx,'2026-04-12',[])
  const prev=MarkBook.index(ctx,day,rows)
  assert.equal(next.dayMarks.length,1)
  assert.equal(prev.dayMarks.length,0)
  assert.ok(prev.byRow.has('a') && next.byRow.has('a'))
})

test('旧安卓双记录只显示一次，隐私删除未转写备注时不误删相邻标记',()=>{
  const {MarkBook,files,Privacy}=setup()
  files.set('data/topics.json',JSON.stringify({seq:1,list:[{id:1,marks:[{at}]}]}))
  files.set('data/marks.json',JSON.stringify({seq:2,list:[{at,id:2,source:'Topic',label:'旧'}]}))
  assert.equal(MarkBook.all(ctx).length,1)
  assert.equal(MarkBook.all(ctx)[0].label,'旧')
  MarkBook.record(ctx,0,at+1)
  assert.equal(Privacy.deleteRange(ctx,at,at,false).marks,1)
  assert.deepEqual(Array.from(MarkBook.all(ctx),m=>m.at),[at+1])
})

test('读取失败不覆盖，保存失败不提示成功',()=>{
  const {MarkBook,files,AtomicFile}=setup()
  files.set('data/marks.json','broken')
  assert.equal(MarkBook.record(ctx,0,at),undefined)
  assert.equal(files.get('data/marks.json'),'broken')
  files.delete('data/marks.json')
  AtomicFile.writeText=()=>{throw Error('write')}
  assert.equal(MarkBook.record(ctx,0,at),undefined)
  assert.equal(MarkBook.record(ctx,1,at),undefined)
  assert.equal(MarkBook.all(ctx).length,0)
})

test('同一句多个标记，导出保留时间和编号，字幕保持原文，备注不随原话导出',()=>{
  const rows=[row('a')]
  const {MarkBook,Export}=setup(rows)
  const m=MarkBook.record(ctx,0,at)
  MarkBook.note(ctx,m,'私人备注')
  MarkBook.record(ctx,0,at+350)
  const marks=MarkBook.index(ctx,day,rows)
  const req={title:'test',day,people:[],rows,marks,positions:{a:0},durationMs:2000,parts:[2],includeAudio:true}
  for(const format of [0,1]){
    const out=Export.render({...req,format})
    assert.match(out.text,/📍标记 M1 10:00:00 · 📍标记 M2/)
    assert.doesNotMatch(out.text,/私人备注/)
    assert.match(out.srt,/原话/)
    assert.doesNotMatch(out.srt,/标记|备注/)
  }
  assert.match(Export.buildMarkdown(day,rows,marks),/📍标记 M2/)
})

test('文件夹先定位再按说话人过滤，撤销恢复原文，不泄露备注或未匹配标记',async()=>{
  const rows=[row('seg#1'),{...row('seg#2'),spkName:'其他人'}]
  const h=setup(rows)
  const {collectContent}=arkts('core/push/PushContent',['collectContent'],{
    ...h,DocIds:{ensure(){}},MemoryDocs:{lineNo:()=>77},MediaGuard:{isMedia:()=>false}
  })
  const collect=async folder=>(await collectContent(ctx,day,'lines',{sub:{lines:'me'}},at,folder))[0].text
  const plain=await collect(true)
  h.MarkBook.record(ctx,0,at+30)
  h.MarkBook.record(ctx,0,at+120000)
  assert.equal(await collect(true),plain)
  const m=h.Marks.add(ctx,at,'私密',h.LineMarks.source(rows[0],true))
  assert.match(await collect(true),/L77 · 📍标记 M3 2026-04-11T10:00:00[+-]\d\d:\d\d/)
  assert.doesNotMatch(await collect(true),/私密|M[12]/)
  assert.equal(await collect(false),plain)
  h.MarkBook.remove(ctx,m)
  assert.equal(await collect(true),plain)
})

test('同步遇到损坏的专题或日常标记时停止，不生成缺少标记的逐字稿',()=>{
  for(const name of ['marks','topics']){
    const {MarkBook,files}=setup()
    files.set('data/'+name+'.json','{')
    assert.throws(()=>MarkBook.index(ctx,day,[row('a')],true),/unreadable/)
    assert.doesNotThrow(()=>MarkBook.index(ctx,day,[row('a')]))
  }
})

test('安卓导入后仍用原话编号区分同一时刻的两句话',()=>{
  const {LineMarks}=setup()
  const rows=[1,2].map(n=>({...row('o_'+n+'_9876543210987'),sourceSegment:9,importId:'9876543210987'}))
  assert.equal(LineMarks.source(rows[0],true),'Line#9#1')
  assert.equal(LineMarks.match({source:'Line#9#1',at},rows),rows[0])
})

test('专题文件损坏、旧标记无效或落盘失败时，新建、补建、预约都保留原文件',()=>{
  for(const fault of ['broken','invalidMark','write']){
    const {Topic,files,AtomicFile}=setup()
    const path='data/topics.json'
    if(fault==='broken') files.set(path,'{')
    if(fault==='invalidMark') files.set(path,JSON.stringify({seq:1,list:[{id:1,marks:[{at},{at:0}]}]}))
    if(fault==='write') AtomicFile.writeText=()=>{throw Error('write')}
    const before=files.get(path)
    assert.equal(Topic.start(ctx,'Meeting','',0,at),null)
    assert.equal(Topic.fromRange(ctx,'Meeting','',at-60000,at,false,at),null)
    assert.equal(Topic.schedule(ctx,'Meeting','',at+60000,at+120000,0,at).ok,false)
    assert.equal(files.get(path),before)
  }
})

test('首次创建、重复开始、补建和预约不会覆盖已有专题标记',()=>{
  const {Topic,files}=setup()
  files.delete('data/topics.json')
  const t=Topic.start(ctx,'Meeting','',0,at)
  assert.ok(t)
  assert.ok(Topic.mark(ctx,t.id,at))
  assert.equal(Topic.start(ctx,'Meeting','',0,at+1).id,t.id)
  assert.ok(Topic.fromRange(ctx,'Meeting','',at-600000,at-360000,false,at))
  assert.ok(Topic.schedule(ctx,'Meeting','',at+86400000,at+86520000,0,at).ok)
  assert.equal(Topic.load(ctx,true).length,3)
  assert.equal(Topic.byId(ctx,t.id).marks[0].at,at)
})

test('删除前按跨日原话定位，昨日末句不误删今天的标记',()=>{
  const midnight=new Date('2026-04-12T00:00:00').getTime()
  const a=row('before',midnight-3000,1000),b={...row('after',midnight,5000),day:'2026-04-12'}
  const {MarkBook}=setup([a,b])
  MarkBook.record(ctx,0,midnight+1000)
  assert.equal(MarkBook.forRows(ctx,day,[a],[true]).length,0)
  assert.equal(MarkBook.forRows(ctx,b.day,[b],[true]).length,1)
})
