import assert from 'node:assert/strict'
import { test } from 'node:test'
import { arkts } from './arkts.mjs'

const {RawLinks,eventIndex,eventLines,speechSpans} = arkts('features/timeline/RawLinks',
  ['RawLinks','eventIndex','eventLines','speechSpans'])
const day='2026-04-11', yesterday='2026-04-10'
function row(id,startMs,sourceEventId,sourceEventDay){
  return {id,startMs,sourceEventId,sourceEventDay,durMs:500,text:id}
}
function event(sourceEventId,from=1,to=1){
  return {sourceEventId,from,to,title:'event '+sourceEventId}
}

test('explicit origin wins over colliding local line numbers, missing links never open other events',()=>{
  const prev='2026-04-08'
  const entries=[row('a',10,9,prev),row('b',12,9,prev),row('c',20,13),row('d',23,15)]
  const reads=[]
  const links=new RawLinks(day,yesterday,entries,[event(13,1,4)],entries,d=>{
    reads.push(d)
    return d===prev?[event(9)]:[]
  })
  assert.deepEqual(reads,[prev,yesterday])
  assert.equal(links.footer(entries).count,3)
  assert.equal(links.footer(entries).first.day,prev)
  assert.equal(links.footer(entries.slice(2)).first.day,day)
  assert.equal(links.footer(entries.slice(3)).first,undefined)
  assert.equal(eventIndex([event(13)],1,1,9),-1)
  assert.equal(eventIndex([event(13),event(9)],1,1,9),1)
  assert.equal(eventIndex([event(13)],1,2),0)
  assert.equal(eventLines(event(9,1,4),entries).length,2)
  assert.equal(eventLines(event(55,1,2),entries).length,0)
})

test('previous-day lookup for earlier restores, missing associations do not imply queued work',()=>{
  const rows=[row('1',80,20),row('2',90),row('3',100),row('4',110)]
  rows[2].digestedAt=2000
  const links=new RawLinks(day,yesterday,rows,[],rows.slice(0,3),()=>[event(20)])
  assert.equal(links.footer(rows).first.day,yesterday)
  assert.equal(links.footer(rows).waiting,1)
  assert.equal(links.footer([rows[3]]).count,0)
})

test('files with coincident timestamps keep their own card and cannot bridge a live gap',()=>{
  const a=row('a',1000),b=row('b',501500)
  const list=[a,{...row('f',2600),importId:'1'},{...row('g',269000),importId:'2'},b,
    {...row('h',500000),importId:'1'}]
  const cards=speechSpans(list)
  assert.deepEqual(Array.from(cards,s=>s.rows.map(r=>r.id).join(',')),['a','f,h','g','b'])
  assert.equal(speechSpans([a,{...b,startMs:301500}]).length,1)
})

test('editing a moved event refreshes its index and never overwrites a replacement',()=>{
  const {unchangedIndex}=arkts('features/timeline/RawLinks',['unchangedIndex'])
  const e=event(44)
  assert.equal(unchangedIndex([event(55),e],e),1)
  assert.equal(unchangedIndex([event(55)],e),-1)
  assert.equal(unchangedIndex([{...e,title:'changed'}],e),-1)
  assert.equal(unchangedIndex([{...e,to:2}],e),-1)
})

test('deleting a restored event affects only its linked rows even across midnight or overlapping ranges',()=>{
  const midnight=new Date(2026,3,11).getTime()
  const e={...event(9,1,3), startMs:midnight-1000,endMs:midnight+8000}
  const source=new Map([
    [yesterday,[row('a',midnight-700,9),row('b',midnight-300,15),row('c',midnight-100,9)]],
    [day,[row('d',midnight+5,9,yesterday),row('e',midnight+80,30)]]
  ])
  const bytes=new Map([
    ['/digest/'+yesterday+'.json', JSON.stringify({events:[e,event(15,2,2)],items:[]})],
    ['/digest/'+day+'.json', JSON.stringify({events:[event(30,2,2)],items:[]})]
  ])
  const {Privacy}=arkts('core/Privacy',['Privacy'],{
    AtomicFile:{readText:k=>bytes.get(k),writeText:(k,s)=>bytes.set(k,s)},
    fileIo:{accessSync:k=>bytes.has(k)},hilog:{info(){}},
    MemoryStore:{transcriptDays:()=>[yesterday,day]},
    Stars:{load:()=>[]},MarkBook:{forget:()=>0,forRows:()=>[]},RedoJournal:{discard(){}},
    SegmentStore:{loadTranscripts:(_,d)=>source.get(d),dayOf:t=>t<midnight?yesterday:day,
      findSegment:()=>'',markPrivacyDeleted(){},spliceRows(_,d,ids){
        source.set(d,source.get(d).filter(r=>!ids.includes(r.id)))
        return true
      }}
  })
  const result=Privacy.forgetEvent({filesDir:''},yesterday,0)
  assert.equal(result.events,1)
  assert.equal(result.lines,3)
  assert.deepEqual([...source.values()].flat().map(v=>v.id),['b','e'])
  assert.deepEqual([...bytes.values()].map(s=>JSON.parse(s).events[0].sourceEventId),[15,30])
  assert.ok([...bytes.values()].every(s=>JSON.parse(s).events[0].from===1))
})

test('事件跨过被过滤的独立录音，原话、复制、删除、标记都只处理真正成员',()=>{
  const rows=[row('a',1000),{...row('media',2000),playbackDigest:1},row('c',3000)]
  const e={...event(undefined,1,3),rowIds:['a','c'],startMs:1000,endMs:3500}
  const {rowsOfEvent,eventItemsOf}=arkts('core/HomeBatch',['rowsOfEvent','eventItemsOf'])
  const links=new RawLinks(day,yesterday,rows,[e],rows,()=>[])
  assert.equal(links.footer([rows[1]]).count,0)
  assert.deepEqual(Array.from(eventLines(e,rows),r=>r.id),['a','c'])
  assert.deepEqual(Array.from(rowsOfEvent(e,rows),r=>r.id),['a','c'])
  assert.equal(eventItemsOf(e,[{rowId:'media'}],rows).length,0)
  assert.equal(eventLines({...e,rowIds:[]},rows).length,0)
  const path='/digest/'+day+'.json'
  const bytes=new Map([[path,JSON.stringify({events:[e],items:[]})],...rows.map(r=>[r.id,'mock'])])
  const removed=[], marks=[]
  const {Privacy}=arkts('core/Privacy',['Privacy'],{
    AtomicFile:{readText:k=>bytes.get(k),writeText:(k,v)=>bytes.set(k,v)},
    fileIo:{accessSync:k=>bytes.has(k),unlinkSync:k=>bytes.delete(k)},hilog:{info(){}},
    Stars:{load:()=>[]},RedoJournal:{discard(){}},MarkBook:{forRows:(_,d,all,mask)=>all.filter((r,i)=>mask[i]),remove:(_,m)=>marks.push(m.id)},
    SegmentStore:{loadTranscripts:()=>rows,findSegment:(_,r)=>r.id,markPrivacyDeleted(){},
      spliceRows:(_,d,ids)=>removed.push(...ids)}
  })
  const result=Privacy.forgetEvent({filesDir:''},day,0)
  assert.equal(result.parts,2)
  assert.deepEqual(removed,['a','c'])
  assert.deepEqual(marks,['a','c'])
  assert.equal(bytes.get('media'),'mock')
})

test('先删旧事件的原声，再删摘要，不能删掉移到相同行号的另一句',()=>{
  let rows=[row('x',10),row('y',20)]
  let digest=JSON.stringify({events:[event(undefined),event(undefined,2,2)],items:[]})
  const {Privacy}=arkts('core/Privacy',['Privacy'],{
    AtomicFile:{readText:()=>digest,writeText:(_,s)=>{digest=s}},
    fileIo:{accessSync:()=>true},hilog:{info(){}},Stars:{load:()=>[]},
    MarkBook:{forRows:()=>[]},RedoJournal:{discard(){}},
    SegmentStore:{loadTranscripts:()=>rows,findSegment:()=>'',markPrivacyDeleted(){},
      spliceRows:(_,d,ids)=>{rows=rows.filter(r=>!ids.includes(r.id));return true}}
  })
  assert.equal(Privacy.deleteSegments({filesDir:''},day,['x']).ok,true)
  const [a,b]=JSON.parse(digest).events
  assert.deepEqual(a.rowIds,[])
  assert.notEqual(a.from,b.from)
  assert.equal(Privacy.forgetEvent({filesDir:''},day,0).lines,0)
  assert.deepEqual(rows.map(r=>r.id),['y'])
})

test('已脱离原话的旧星标不会套用当天第一条待办和录音',()=>{
  const {Stars}=arkts('core/Stars',['Stars'])
  const s={day,from:-1,to:-1,at:10,title:'保留摘要'}
  assert.equal(Stars.spansOf(day,[s],[row('x',10)]).length,0)
  assert.equal(Stars.progressOf(s,[{day,content:'不相关'}],[1]).total,0)
})

test('旧专题部分删除后再忘记，暂停期间的原话仍独立保留',()=>{
  let rows=[row('a',10),row('pause',20),row('c',30)]
  let digest=JSON.stringify({events:[{...event(undefined,1,3),topicId:7}],items:[]})
  const {Privacy}=arkts('core/Privacy',['Privacy'],{
    AtomicFile:{readText:()=>digest,writeText:(_,s)=>{digest=s}},
    fileIo:{accessSync:()=>true},hilog:{info(){}},Stars:{load:()=>[]},
    Topic:{byId:()=>({}),includesRow:(_,r)=>r.id!=='pause'},
    MarkBook:{forRows:()=>[]},RedoJournal:{discard(){}},
    SegmentStore:{loadTranscripts:()=>rows,findSegment:()=>'',markPrivacyDeleted(){},
      spliceRows:(_,d,ids)=>{rows=rows.filter(r=>!ids.includes(r.id));return true}}
  })
  const ctx={filesDir:''}
  assert.equal(Privacy.deleteSegments(ctx,day,['a']).ok,true)
  assert.deepEqual(JSON.parse(digest).events[0].rowIds,['c'])
  assert.equal(Privacy.forgetEvent(ctx,day,0).lines,1)
  assert.deepEqual(rows.map(r=>r.id),['pause'])
})

test('首页与原话共享待整理口径，旧事件只有起点时仍关联后续多句',()=>{
  const rows=[row('a',100),row('b',2000),row('c',3100),row('new',4000),
    {...row('held',5000),playbackDigest:1},{...row('import',6000),importId:'i'}]
  const ev={...event(undefined,1,3),startMs:100}
  const links=new RawLinks(day,yesterday,rows,[ev],rows,()=>[])
  assert.equal(links.footer(rows.slice(0,3)).waiting,0)
  assert.equal(links.footer(rows).waiting,1)
  assert.equal(links.waiting(),1)
})

test('按时间清空时外放没有豁免，区间之外仍有原话引用的共用音频不会误删',()=>{
  const media={...row('media',2000),playbackDigest:1}
  const shared=row('shared#1',2100)
  let rows=[row('before',1000),media,shared,row('shared#2',3000)]
  const files=new Set(['before','media','shared'])
  const {Privacy}=arkts('core/Privacy',['Privacy'],{
    fileIo:{accessSync:k=>files.has(k),unlinkSync:k=>files.delete(k)},hilog:{info(){}},
    AtomicFile:{readText:()=>''}, MemoryStore:{allDays:()=>[day]},Stars:{load:()=>[]},
    RedoJournal:{discard(){}},MarkBook:{forget:()=>0},PlaybackReview:{range:()=>[]},
    SegmentStore:{loadTranscripts:()=>rows,loadPending:()=>[],findSegment:(_,r)=>r.id.split('#')[0],
      markPrivacyDeleted(){},spliceRows:(_,d,ids)=>{rows=rows.filter(r=>!ids.includes(r.id));return true}}
  })
  const ctx={filesDir:''}
  assert.equal(Privacy.previewRange(ctx,2000,2100).lines,2)
  const result=Privacy.deleteRange(ctx,2000,2100)
  assert.equal(result.lines,2)
  assert.deepEqual([...files],['before','shared'])
  assert.deepEqual(rows.map(r=>r.id),['before','shared#2'])
})
