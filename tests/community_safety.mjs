// 用 Node.js 24 执行社区版的实际 ArkTS 方法。只模拟系统日历、文件及关联记录。
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'

const ctx = {filesDir: '/mock'}
const day = '2026-12-29'
const rows = ['a','b','c'].map((id,i)=>({id,startMs:1000*(i+1),durMs:500,text:id}))
const event = {from:1,to:3,rowIds:['a','c'],startMs:1000,endMs:3500}
function core(name, scope={}, symbol=name) {
  const raw = readFileSync('entry/src/main/ets/core/'+name+'.ets','utf8')
  const src = raw.replace(/^import\s+[^;]+;\s*/gm,'').replace(/^export /gm,'').replace(/^@Concurrent\s*$/gm,'')
  return runInNewContext(stripTypeScriptTypes(src)+'\n'+symbol,{hilog:{info(){}},...scope},{filename:name+'.ets'})
}

test('编辑后忘记首尾两句时，保留中间另一段原话、音频和标记',()=>{
  const page = readFileSync('entry/src/main/ets/pages/MemoryPage.ets','utf8')
  const method = page.match(/  private saveEvent\([\s\S]*?\n  \}/)[0]
  const edited = {...event,points:[],title:'旧标题'}
  let dg
  const Editor = runInNewContext(stripTypeScriptTypes('class Editor {\n'+method+'\n}\nEditor'),{
    getContext:()=>ctx,promptAction:{showToast(){}},
    MemoryStore:{saveEvents:(_,d,events)=>{dg=JSON.stringify({events,items:[]})}}
  })
  const editor=Object.assign(new Editor(),{day,events:[edited],eventTitle:'新标题',
    eventPoints:'',eventSummary:'',loadDay(){}})
  editor.saveEvent(edited,0)
  const saved = JSON.parse(dg).events[0]
  assert.equal(saved.title,'新标题')
  assert.deepEqual(saved.rowIds,['a','c'])
  const removed=[], files=[], marks=[], stars=[]
  const p=core('Privacy',{
    AtomicFile:{readText:()=>dg,writeText:(_,text)=>{dg=text}},
    fileIo:{accessSync:()=>true,unlinkSync:id=>files.push(id)},
    SegmentStore:{loadTranscripts:()=>rows,findSegment:(_,r)=>r.id,
      spliceRows:(_,d,ids)=>{removed.push(...ids);return true},markPrivacyDeleted(){}},
    Stars:{load:()=>[{day,from:1,to:3}],saveAll:(_,list)=>stars.push(...list)},
    StarWatch:{forget(){}},Marks:{load:()=>rows.map(r=>({id:r.id,at:r.startMs+10})),
      startOf:m=>m.at-120000,endOf:m=>m.at+60000,overlaps:()=>true,remove:(_,id)=>marks.push(id)}
  })
  p.readDigest=()=>JSON.parse(dg)
  p.writeDigest=(_,d,data)=>{dg=JSON.stringify(data)}
  const result=p.forgetEvent(ctx,day,0)
  assert.equal(result.events,1)
  assert.deepEqual(removed,['a','c'])
  assert.deepEqual(files,['a','c'])
  assert.deepEqual(marks,['a','c'])
  assert.deepEqual(stars,[])
})

function calendar(initial) {
  let state={events:{},inline:{}}
  const ev={id:8,startTime:Date.now()+3600000,reminderTime:initial}
  const cal={getConfig:()=>({enableReminder:true}),getEvents:async()=>[structuredClone(ev)],
    updateEvent:async changed=>Object.assign(ev,changed)}
  const p=core('PhoneCalendar',{
    calendarManager:{getCalendarManager:()=>({getCalendar:async()=>cal}),EventFilter:{filterById:ids=>ids}},
    parseDueMs:()=>ev.startTime,hasClock:()=>true
  })
  Object.assign(p,{hasPerm:()=>true,load:()=>({events:{item:8}}),
    loadStrong:()=>state,saveStrong:(_,s)=>{state=s}})
  const item={id:'item',content:'待办',due:'2030-01-01 09:00',strong:true,who:''}
  return {p,ev,cal,sync:on=>p.syncStrong(ctx,[item],false,on)}
}

test('强提醒只补到点，结束时保留用户已有的提前或到点提醒',async()=>{
  for (const initial of [[15],[0,15],[]]) {
    const {ev,sync}=calendar(initial)
    assert.equal((await sync(true)).linked,1)
    assert.deepEqual(Array.from(ev.reminderTime).sort(),Array.from(new Set([...initial,0])).sort())
    assert.equal((await sync(false)).error,'')
    assert.deepEqual(Array.from(ev.reminderTime),initial)
  }
})

test('用户手动改为提前 15 分钟，关闭强提醒不清空日历',async()=>{
  const {ev,sync}=calendar([])
  await sync(true)
  ev.reminderTime=[15]
  await sync(false)
  assert.deepEqual(Array.from(ev.reminderTime),[15])
})

test('挂到默认日历失败时保留已登记的独立提醒',async()=>{
  const {p,cal,sync}=calendar([])
  cal.updateEvent=async()=>{throw Error('blocked')}
  const fallback={id:77,due:'2030-01-01 09:00',content:'待办',who:''}
  let book={events:{item:fallback},inline:{}}
  const removed=[]
  Object.assign(p,{loadStrong:()=>book,saveStrong:(_,b)=>{book=b},
    findStrongCalendar:async()=>({deleteEvent:async id=>removed.push(id)})})
  assert.equal((await sync(true)).linked,1)
  assert.deepEqual(removed,[])
  assert.equal(book.events.item.id,77)
})

test('重做只整理实际选中的原话，保留全天行号',async()=>{
  let picked, coordinates, indices
  const r=core('Redo',{
    SegmentStore:{loadTranscripts:()=>rows},AppFlags:{autoDigestIntervalMin:5},
    rowsOfEvents:core('HomeBatch',{},'rowsOfEvents'),Topic:{outside:(_,sel)=>sel},
    MemoryStore:{digestTodos:()=>[],digestIgnored:()=>[],applyPeopleEditsToBatch(){}},
    Digest:{load:()=>true,run:async(_,sel,...args)=>{
      picked=Array.from(sel,row=>row.id)
      coordinates=args.at(-1)
      return {events:[event],items:[]}
    }}
  })
  const other={from:2,to:2,rowIds:['b'],startMs:2000,endMs:2500}
  r.readDigest=()=>({events:[event,other],items:[]})
  r.writeSnap=()=>{}
  r.commit=(_,d,all,selected)=>{indices=Array.from(selected);return {events:1,items:0,stars:0}}
  const out=await r.run(ctx,day,[event],'digest',()=>{})
  assert.equal(out.ok,true,out.error)
  assert.deepEqual(picked,['a','c'])
  assert.equal(coordinates,rows)
  assert.deepEqual(indices,[0])
})

test('同一录音只部分属于某事件时，不把整段新原话覆盖到该事件',async()=>{
  const shared=rows.map(row=>({...row,id:'one#'+row.id}))
  const r=core('Redo',{SegmentStore:{loadTranscripts:()=>shared}})
  r.readDigest=()=>({events:[{...event,rowIds:['one#a','one#c']}]})
  const out=await r.retranscribeSegments(ctx,day,['one'],()=>{})
  assert.equal(out.ok,false)
  assert.match(out.error,/只重新整理/)
})
