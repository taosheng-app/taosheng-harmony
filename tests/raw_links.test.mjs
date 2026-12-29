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
    Stars:{load:()=>[]},MarkBook:{forget:()=>0},RedoJournal:{discard(){}},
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
