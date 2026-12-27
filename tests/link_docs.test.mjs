import { test } from 'node:test'
import assert from 'node:assert/strict'
import { rules,format } from './link_host.mjs'

const date='2026-12-24'
const at=Date.parse(date+'T15:00:00')
const now=at+120000
const rows=[{startMs:at,durMs:5000,text:'current words',originalText:'secret-raw',id:'secret-path',spkName:'A'}]
const item={day:date,id:'secret-id',category:'待办',content:'new item',due:'',who:'B',createdAt:at,sourceText:'secret-item'}
const card={date,at,fields:[{key:'public',type:'Text',label:'Current',hint:'secret-prompt'},
  {key:'old',type:'Quotes',label:'secret-label'}],originalValues:{public:{text:'secret-previous'}},
  values:{public:{text:'current decision',quotes:[{text:'secret-quote'}]},old:{text:'secret-citation'},other:{text:'secret-hidden'}},
  title:'recent summary',summary:'updated',skillId:'today',skillName:'analysis',evidenceLineIds:['secret-line']}
const event={title:'reviewed',from:1,to:1,origSummary:'secret-event',points:['point'],summary:'edited',scene:'chat',place:'meeting location'}
const input={date,events:[event,{...event,scene:'媒体'}],rows,items:[{item,status:'Accepted'}],stars:[],cards:[card,{...card,deletedAt:1,title:'secret-deleted'}],
  review:{ok:true,day:date,brief:'today',model:'secret-meta',sections:[{title:'title',lines:[{text:'reviewed',quote:'secret-source'}]}]}}

test('digest emits only edited fields; raw transcript, internal IDs, quotes and disabled location stay out',()=>{
  const daily=format.dailyDoc(input,false,now)
  assert.equal(daily.media.length,1)
  assert.equal(daily.events.length,1)
  assert.equal(daily.cards.length,1)
  assert.equal(daily.cards[0].fields.length,1)
  const text=JSON.stringify(daily)+format.dailyMarkdown(daily)
  assert.doesNotMatch(text,/secret-|current words|meeting location/)
  assert.match(text,/current decision/)
  assert.match(text,/new item/)
  assert.match(JSON.stringify(format.dailyDoc(input,true,now)),/meeting location/)
  const topic=format.topicMarkdown({createdAt:at,sourceCard:card,sections:[
    {key:'old',text:'secret-citation',kind:'text',items:[]},{key:'public',text:'decision',kind:'text',items:[]}],
    points:['public'],name:'meeting',sourceSummary:'secret-old',raw:'secret-raw'})
  assert.doesNotMatch(topic,/secret-/)
})

test('transcript opt-in still filters old versions, paths, future and adjacent days',()=>{
  const text=format.transcriptMarkdown([...rows,{startMs:now+1,text:'secret-future'},
    {startMs:at-86400000,text:'secret-day'}],date,now)
  assert.match(text,/current words/)
  assert.doesNotMatch(text,/secret-/)
  assert.equal(rules.linkDay(at),date)
})

test('scene totals clip intervals to local midnight and count overlaps just once',()=>{
  const dayStart=Date.parse(date+'T00:00:00'),m=60000
  const result=format.sceneStats([
    {scene:'a',start:dayStart+5*m,end:dayStart+19*m},
    {scene:'a',start:dayStart-8*m,end:dayStart+10*m},
    {scene:'媒体',start:dayStart,end:dayStart+1},
    {scene:'__proto__',start:dayStart,end:dayStart+1}
  ],dayStart,dayStart+15*m)
  assert.equal(result.a.minutes,15)
  assert.equal(result.a.spans.length,2)
  assert.deepEqual(Object.keys(result),['a'])
})

import { packHost, crypt, testKeys, defaultSelection, utf8 } from './link_host.mjs'
import { mkdtempSync, readdirSync, rmSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

function setup(t,patch){
  const dir=mkdtempSync(join(tmpdir(),'link-host-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const ctx={filesDir:dir,cacheDir:dir}
  const host=packHost(patch)
  const selection={...defaultSelection(),available:host.availableShares(ctx)}
  const link=crypt.linkId(), packs=new host.LinkPacks(ctx)
  return {dir,ctx,host,link,packs,selection}
}

test('incremental weekly packs, concurrent callers, exact range reads and revocation',async t=>{
  const {dir,host,packs,link,selection}=setup(t)
  const make=()=>packs.prepare(link,testKeys,selection,()=>true,0)
  const [index,again]=await Promise.all([make(),make()])
  assert.equal(index,again)
  assert.equal(host.results.length,1)
  assert.deepEqual([...index.disabled],['位置足迹','睡眠','屏幕时间'])
  assert.equal(index.packs.length,1)
  assert.equal(index.more,true)
  const id=index.packs[0].id
  const payload=packs.payload(index,id,testKeys)
  const path=join(dir,'agent-packs-v1',link+'-'+id)
  const sealed=readFileSync(path)
  assert.ok(!sealed.includes('visible')&&!sealed.includes('words'))
  assert.ok(!JSON.stringify(host.results).match(/private|words/))
  assert.ok(JSON.stringify(host.results).includes('visible'))
  assert.deepEqual(Buffer.from(payload.read(4,17)),sealed.subarray(4,21))
  assert.throws(()=>payload.read(-1,1),/link_range/)
  const next=await make()
  assert.equal(next.more,false)
  assert.equal(next.packs.length,2)
  assert.equal(next.packs[0].id,id)
  assert.deepEqual(Buffer.from(payload.read(27,10)),sealed.subarray(27,37))
  assert.ok(packs.payload(next,'',testKeys).size>0)
  assert.throws(()=>packs.payload(next,'f'.repeat(32),testKeys),/link_gone/)
  packs.clear()
  assert.throws(()=>payload.read(0,1),/link_changed/)
  assert.equal(readdirSync(join(dir,'agent-packs-v1')).length,0)
})

test('closing while an archive is being prepared aborts it and wipes the unsealed buffer',async t=>{
  let bytes, compact
  const {dir,packs,link,selection}=setup(t,{documentZip: async()=>{
    bytes=utf8('visible')
    compact()
    return bytes.buffer
  }})
  compact=()=>packs.clear()
  await assert.rejects(packs.prepare(link,testKeys,selection,()=>true),/link_changed/)
  assert(bytes.every(b=>b===0))
  assert.equal(packs.current(link,selection),undefined)
  assert.deepEqual(readdirSync(dir),[])
})

test('explicit transcript access, partial reads, scope change and disk pressure',async t=>{
  const {ctx,host,packs,link,selection}=setup(t)
  const docs=new host.LinkDocuments(ctx,selection,Date.now(),()=>{})
  const spec=(await docs.specs())[0]
  await assert.rejects(docs.archive(link,{...spec,kind:'transcript'},spec.from),/link_scope/)
  selection.requested.transcript=true
  const index=await packs.prepare(link,testKeys,selection,()=>true)
  assert.equal(index.packs.at(-1).kind,'transcript')
  assert.match(JSON.stringify(host.results.at(-1)),/words/)
  const active=packs.payload(index,index.packs.at(-1).id,testKeys)
  selection.requested.transcript=false
  assert.throws(()=>active.read(0,1),/link_changed/)
  assert.equal(packs.current(link,selection),undefined)
  await assert.rejects(packs.prepare(link,testKeys,selection,()=>false),/link_changed/)
  host.deps.statvfs.getFreeSizeSync=()=>100
  await assert.rejects(packs.prepare(link,testKeys,selection,()=>true),/link_storage/)
})
