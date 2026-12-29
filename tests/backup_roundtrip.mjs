import { arkts } from './arkts.mjs'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { harness, work, read, write, lines } from './backup_host.mjs'
import { verifyCollections, fixture, day, time, fileId, secret } from './backup_fixture.mjs'

export async function roundtrip(t,h,src,pass) {
  const base=work(t), outer=work(t)
  const archive=base+'/out.zip'
  const bytes=await h.PortableBackup.write(src,base+'/export',archive,pass)
  assert.equal(bytes,fs.statSync(archive).size)
  await h.readZip(archive,outer,h.MAX_UNPACKED)
  const restored=base+'/native'
  const converted=await h.OrigRestore.convert({},outer,pass,base+'/verify',restored)
  assert.equal(converted.ok,true,converted.err)
  return {base,outer,restored,converted,archive}
}

for (const pass of ['',secret]) test('recover linked native records through '+(pass?'encrypted':'plain')+' volumes',async t=>{
  const h=harness(), src=work(t)
  fixture(h,src)
  const {outer,restored,converted,archive}=await roundtrip(t,h,src,pass)
  assert.equal(converted.events,1)
  assert.equal(converted.transcripts,2)
  assert.equal(converted.items,5)
  assert.equal(converted.diary,1)
  const [speaker,row]=lines(restored,'transcripts/'+day+'.jsonl')
  assert.equal(speaker.playbackMillis,1200)
  assert.equal(speaker.playbackDigest,2)
  assert.equal(row.importId,fileId)
  verifyCollections(restored,row,false,Boolean(pass))
  assert.equal(row.text,'明天核对电池。')
  const records=read(restored,'import-library.json').records
  assert.equal(records[0].organize,false)
  assert.equal(records[0].androidFingerprint,'777:'+'4'.repeat(64))
  assert.equal(records[0].fingerprint,'3'.repeat(64))
  const notes=read(restored,'import-notes/'+fileId+'.json')
  assert.equal(notes.fingerprint,h.notesFingerprint(records,[row]))
  assert.equal(notes.summary,'检查电池')
  const todos=read(restored,'todos_state.json')
  const item=read(restored,'items.json').find(x=>x.content==='核对电池')
  assert.equal(row.id,item.rowId)
  assert.deepEqual(todos.done,[item.id])
  assert.ok(todos.accepted.includes(item.id))
  assert.deepEqual(todos.strong,[item.id])
  assert.deepEqual(todos.doneAt[item.id],'2026-04-12')
  assert.equal(todos.manual[0].content,'手动添加')
  assert.equal(todos.order[0],todos.manual[0].id)
  assert.ok(todos.hidden.includes(todos.merged[item.id].ids[0]))
  assert.equal(todos.ignored.length,1)
  const event=read(restored,'digest/'+day+'.json').events[0]
  assert.deepEqual([event.from,event.to,event.title,event.origTitle],[1,2,'样机测试','样机'])
  assert.equal(read(restored,'stars.json')[0].to,2)
  assert.equal(read(restored,'diary/'+day+'.json').sections[0].lines[0].eventId,1)
  assert.equal(fs.existsSync(restored+'/asr_pending.json'),false)
  assert.equal(fs.existsSync(restored+'/unrelated.json'),false)
  if(pass) {
    assert.equal(fs.existsSync(outer+'/resound-state.zip.enc'),true)
    assert.equal(fs.existsSync(outer+'/resound-state.zip'),false)
    assert.equal(fs.readFileSync(archive).includes(Buffer.from('明天核对')),false)
    const bad=await h.OrigRestore.convert({},outer,'not-the-test-pass',work(t),work(t))
    assert.equal(bad.ok,false)
  }
})

test('do not silently skip missing, changed, or extra volumes',async t=>{
  const h=harness(),src=work(t)
  fixture(h,src)
  const {outer}=await roundtrip(t,h,src,'')
  const file=outer+'/days/resound-day-'+day+'.zip'
  const saved=fs.readFileSync(file)
  for(const change of [()=>fs.unlinkSync(file),()=>fs.writeFileSync(file,Buffer.alloc(saved.length)),()=>{
    fs.writeFileSync(file,saved)
    write(outer,'extra','extra')
  }]) {
    change()
    const dest=work(t)
    const result=await h.OrigRestore.convert({},outer,'',work(t),dest)
    assert.equal(result.ok,false)
    assert.deepEqual(fs.readdirSync(dest),[])
  }
})

test('dates with no original audio or transcript keep their events',async t=>{
  const h=harness(),src=work(t)
  fixture(h,src)
  fs.rmSync(src+'/transcripts',{recursive:true})
  const {restored}=await roundtrip(t,h,src,'')
  assert.equal(read(restored,'digest/'+day+'.json').events[0].title,'样机测试')
})

test('reject damaged rows and dangling references, preserve row metadata',async t=>{
  const h=harness()
  assert.equal(h.volumeDate(Date.parse('2026-09-16T16:00:00Z')),'2026-09-17')
  assert.throws(()=>h.parseVolumeRow('{"table":"segments","values":{}}',false))
  assert.throws(()=>h.parseVolumeRow('{"table":"things","values":{"id":1}}',false))
  assert.throws(()=>h.parseVolumeRow('{"table":"things","values":{"id":1,"unexpected":true}}',true))
  const wire=h.encodeVolumeRow('memory_events',{id:1,startAt:time,strategy:'manual'})
  assert.equal(JSON.parse(wire).values.strategy,undefined)
  assert.equal(h.parseVolumeRow(wire,false).values.strategy,'manual')
  const rows=new h.RowStore()
  rows.add('transcript_lines',{id:1,segmentId:2})
  assert.throws(()=>rows.add('transcript_lines',{id:1,segmentId:2}))
  assert.throws(()=>rows.verifyLinks())
})

test('an Android volume spanning midnight keeps the original day through native loading and edits',async t=>{
  const {RawLinks}=arkts('features/timeline/RawLinks',['RawLinks'])
  const yesterday='2026-04-10'
  const h=harness(),dir=work(t)
  const midnight=new Date(2026,3,11,0,0,0).getTime()
  const data={
    memory_events:[
      {id:9,startAt:midnight-1000,endAt:midnight+3000,title:'before'},
      {id:12,startAt:midnight+5000,endAt:midnight+7000,title:'after'},
      {id:17,startAt:midnight-3000,endAt:midnight+9000,title:'removed',deleted:1}
    ],
    transcript_lines:[9,9,12,17].map((id,i)=>({id:i+1,eventId:id,text:'r'+i,
      startAt:midnight-600+3000*i,endAt:midnight-300+3000*i}))
  }
  const store=new h.RowStore()
  for(const [table,entries] of Object.entries(data)) for(const entry of entries) store.add(table,entry)
  await h.restoreMemories(dir,{days:0,transcripts:0,events:0,items:0,diary:0},store,new Map())
  const {MemoryStore}=arkts('core/MemoryStore',['MemoryStore'],{...h,hilog:{info(){}}})
  const load=d=>MemoryStore.loadDay({filesDir:dir},d,true).events
  const rows=lines(dir,'transcripts/'+day+'.jsonl')
  assert.equal(rows[0].sourceEventDay,yesterday)
  const index=new RawLinks(day,yesterday,rows,load(day),rows,load)
  const link=index.footer(rows).first
  assert.equal(link.day,yesterday)
  assert.equal(link.event.title,'before')
  assert.equal(MemoryStore.copyEventPeople(link.event,['x']).sourceEventId,9)
  assert.equal(index.footer([rows[1]]).first.event.title,'after')
  assert.equal(index.footer([rows[2]]).first,undefined)
  assert.equal(index.footer([rows[2]]).waiting,0)
  assert.equal(data.memory_events.length,3)
})

test('安卓格式重编录音、原话编号，专题备注随专题往返一次',async t=>{
  const h=harness(),src=work(t)
  fixture(h,src)
  const topics=read(src,'topics.json')
  Object.assign(topics.list[0].marks[0], {label:'专题备注',beforeMs:30000,afterMs:300000})
  write(src,'topics.json',topics)
  const marks=read(src,'marks.json')
  marks.list.push({...marks.list[0], id:7,source:'Line#line-1#line-1'})
  marks.list.push({...marks.list[0], id:8,source:'Playback#line-1'})
  write(src,'marks.json',marks)
  const {restored}=await roundtrip(t,h,src,'')
  const [r]=lines(restored,'transcripts/'+day+'.jsonl')
  const list=read(restored,'marks.json').list
  assert.deepEqual(list.map(m=>m.source),['Recording','Line#'+r.sourceSegment+'#'+r.id.slice(2),'Playback#'+r.sourceSegment])
  const [m]=read(restored,'topics.json').list[0].marks
  assert.equal(m.label,'专题备注')
  assert.equal(m.beforeMs,30000)
  assert.equal(m.afterMs,300000)
})

test('普通录音跨多句时回放标记不落到第一句，导入句往返两次仍能按行定位',async t=>{
  const h=harness(),src=work(t)
  fixture(h,src)
  const path='transcripts/'+day+'.jsonl'
  const [a,b]=lines(src,path)
  const base='voice_'+time+'_8'
  const rows=[a,b,{...a,id:base+'#1',startMs:time+3000,playbackMillis:0},
    {...a,id:base+'#2',startMs:time+18000,playbackMillis:0}]
  write(src,path,rows.map(r=>JSON.stringify(r)).join('\n')+'\n')
  const marks=read(src,'marks.json')
  marks.list.push({...marks.list[0],id:7,at:time+18100,source:'Playback#'+base})
  marks.list.push({...marks.list[0],id:8,at:b.startMs,source:'Line#'+b.id+'#'+b.id})
  write(src,'marks.json',marks)
  let source=src
  for(let i=0;i<2;i++) {
    const {restored}=await roundtrip(t,h,source,'')
    const [,imp,first,last]=lines(restored,path)
    assert.equal(first.sourceSegment,last.sourceSegment)
    assert.equal(last.sourceEnd,last.startMs+last.durMs)
    const list=read(restored,'marks.json').list.map(m=>m.source)
    assert.ok(list.includes('Playback#'+last.sourceSegment))
    assert.ok(list.includes('Line#'+imp.sourceSegment+'#'+imp.id.split('_')[1]))
    source=restored
  }
})

test('备份往返只关联实际成员，中间被隔开的外放原话不会挂回事件',async t=>{
  const h=harness(),src=work(t)
  fixture(h,src)
  const path='transcripts/'+day+'.jsonl'
  const [a,b]=lines(src,path)
  const media={...a,id:'skip',text:'外放',startMs:time+800,durMs:100,playbackDigest:1}
  write(src,path,[a,media,b].map(r=>JSON.stringify(r)).join('\n')+'\n')
  const d=read(src,'digest/'+day+'.json')
  Object.assign(d.events[0],{to:3,rowIds:[a.id,b.id]})
  write(src,'digest/'+day+'.json',d)
  const {restored}=await roundtrip(t,h,src,'')
  const result=lines(restored,path)
  const id=read(restored,'digest/'+day+'.json').events[0].sourceEventId
  assert.ok(id)
  assert.deepEqual(result.map(r=>r.sourceEventId),[id,0,id])
})
