import { test } from 'node:test'
import assert from 'node:assert/strict'
import * as crypto from 'node:crypto'
import { documentHost } from './push_host.mjs'

function runner() {
  const h = documentHost(crypto), {runtime:r, add}=h
  const received = [], state = {rows:[], ranges:[], now:Date.now()}
  const NativeDate = Date
  Object.assign(r, {
    Date:class extends NativeDate { static now(){return state.now} },
    AppStorage:{setOrCreate(){}}, UiLanguage:{text:(s,args=[])=>s+args.join(',')}, $r:s=>s,
    MemoryStore:{transcripts:()=>state.rows,loadDay:()=>({events:[]}),itemsOfDay:()=>[],allDays:()=>state.days},
    MemoryDocs:{dailyPath:d=>'daily/'+d+'.md',transcriptPath:d=>'lines/'+d+'.md'},
    MediaGuard:{ranges:()=>state.ranges,isMedia:(ms,rs)=>rs.some(box=>ms>=box.from && ms<=box.to)},
    MarkBook:{index:()=>({byRow:new Map()})}, Stars:{load:()=>[]}, Diary:{load:()=>null},
    SegmentStore:{loadTombstones:()=>[],loadTranscripts:()=>state.rows},
    batteryInfo:{chargingStatus:1}, connection:{NetBearType:{BEARER_WIFI:1,BEARER_ETHERNET:2},
      getDefaultNetSync:()=>({netId:1}),getNetCapabilitiesSync:()=>({bearerTypes:[1]})}
  })
  r.PushDaily.cardsMarkdown=()=>''
  r.PushHttp.send=async req=>{received.push(req);return {status:200,text:''}}
  add('Wav','Wav')
  add('FileUse','FileUse')
  add('push/ChannelDelivery','ChannelDelivery')
  add('push/PushContent','topicType topicLabel pushClock docPath acceptsLine collectContent')
  add('push/PushSchedule','windows isoDay topicTiming setTiming emptySnapshot blocked')
  add('push/ChannelDiff','isDocument publication')
  add('push/Receipts','Receipts channelError remember recent')
  add('recordings/RecordingFile','recordingFile')
  add('push/ChannelAudio','audioGate audioParts assembleAudio deliverAudio eligibleClip')
  add('push/AudioHold','AudioHold catchUpDay subscribedDay')
  add('push/ChannelRunner','ChannelRunner historyDays')
  const hook=r.newChannel('Webhook','Example')
  Object.assign(hook.plan.sub,{lines:'all',records:[],dailyReview:false,weeklyReview:false,skillCards:false})
  hook.plan.fullCheckAt=-1
  const save=()=>h.store.save(hook,{url:'https://example.invalid/post'},[])
  const day=r.isoDay(state.now)
  const line=(n,text)=>({id:day+'_'+(state.now+n)+'_1',day,spkName:'我',text,startMs:state.now+n,durMs:500})
  return {...h, received,state,hook,save,line,day,r}
}

test('Timing respects weekdays and gaps, catches up once after midnight, and leaves manual work alone',()=>{
  const {r,hook}=runner(), plan=hook.plan, cache=new Map()
  const mon=new Date(2026,11,28,12,0,0).getTime(), today=r.isoDay(mon), yesterday=r.isoDay(mon,-1)
  assert.equal(new Date(mon).getDay(),1)
  const key=today+'/lines', state=r.emptySnapshot(key)
  r.setTiming(plan,'lines',r.PushDaily.timingToday([480,780],[1]))
  assert.equal(r.windows(plan,mon-86400000,cache).length,0)
  const slot=r.windows(plan,mon,cache)[0]
  assert.equal(slot.day,today)
  state.slot=slot.slot
  cache.set(key,state)
  assert.equal(r.windows(plan,mon,cache).length,0)
  assert.equal(r.windows(plan,mon+3600000,cache).length,1)
  r.setTiming(plan,'lines',r.PushDaily.timingYesterday(480))
  assert.equal(r.windows(plan,mon,cache)[0].day,yesterday)
  r.setTiming(plan,'lines',r.PushDaily.timingChange(20))
  state.completed=mon-19*60000
  assert.equal(r.windows(plan,mon,cache).length,0)
  plan.fullCheckAt=720
  assert.equal(r.windows(plan,mon,cache)[0].verify,true)
  r.setTiming(plan,'lines',r.PushDaily.timingManual())
  assert.equal(r.windows(plan,mon,cache).length,0)
  assert.equal(r.windows(plan,mon,cache,yesterday).length,1)
})

test('Local preview and test do not transmit user data; confirmed delivery persists only fingerprints and uses deltas',async()=>{
  const {r,state,save,line,ctx,day,received,files}=runner(), row=save()
  state.rows=[line(0,'private sample'),line(1,'changed later'),line(2,'media here')]
  state.ranges=[{from:state.now+2,to:state.now+2}]
  const preview=await r.ChannelRunner.preview(ctx,row,day)
  assert.equal(preview[0].count,2)
  assert.ok(preview[0].content.includes('private sample'))
  assert.equal(received.length,0)
  assert.equal((await r.ChannelRunner.test(ctx,row)).completed,1)
  assert.equal(JSON.parse(received[0].body).type,'test')
  assert.ok(!String(received[0].body).includes('private sample'))
  await r.ChannelRunner.automatic(ctx)
  const payload=JSON.parse(received[1].body)
  assert.equal(payload.data.lines.length,2)
  assert.ok(!String(received[1].body).includes('media here'))
  state.now+=31*60000
  await r.ChannelRunner.automatic(ctx)
  assert.equal(received.length,2)
  state.rows.pop()
  state.rows.shift()
  state.rows[0].text='new body'
  await r.ChannelRunner.automatic(ctx)
  const diff=JSON.parse(received[2].body)
  assert.equal(diff.type,'records_delta')
  assert.deepEqual(diff.changes.map(x=>x.op),['upsert','delete'])
  assert.equal(diff.changes[1].id,payload.data.lines[0].id)
  assert.equal(diff.changes[0].data.text,'new body')
  assert.ok(![...files.values()].join('').includes('private sample'))
  assert.equal(r.recent(ctx,row.id).length,3)
})

test('Unclear delivery never retries automatically; pause cancels queued tasks; empty read does not consume a slot',async()=>{
  const {r,state,hook,save,line,ctx,day,store}=runner()
  hook.plan.sub.linesTiming=r.PushDaily.timingToday([0])
  const row=save()
  await r.ChannelRunner.automatic(ctx)
  let attempts=0
  state.rows=[line(0,'hello')]
  r.PushHttp.send=async()=>{attempts++;throw Error('network')}
  await r.ChannelRunner.automatic(ctx)
  assert.equal(r.recent(ctx,row.id)[0].error,'uncertain')
  await r.ChannelRunner.automatic(ctx)
  assert.equal(attempts,1)
  r.PushHttp.send=async()=>{attempts++;return {text:''}}
  assert.equal((await r.ChannelRunner.manual(ctx,row,day)).completed,1)
  assert.equal(attempts,2)
  store.toggle(row.id,false)
  assert.equal((await r.ChannelRunner.manual(ctx,row,day)).error,'changed')
  assert.equal(attempts,2)
})

test('Audio lock, charge, network and mixed source decisions are conservative',()=>{
  const {r,line}=runner(), row=r.newChannel('MarkdownFolder','Folder')
  const me=line(0,'speech'), call={...me,importId:'15',importKind:'call'}, imported={...call,importKind:'normal'}
  const allows=(lines,media=false)=>r.eligibleClip(row.plan,lines,media,lines.some(x=>x.importId))
  assert.equal(allows([me]),false)
  row.plan.audio='speech'
  assert.equal(allows([me]),true)
  assert.equal(allows([me],true),false)
  assert.equal(allows([me,call]),false)
  row.plan.calls=true
  assert.equal(allows([call]),true)
  assert.equal(allows([call,imported]),false)
  assert.equal(allows([]),false)
  row.plan.audio='all'
  assert.equal(allows([]),true)
  assert.equal(r.eligibleClip(row.plan,[],false,true),false)
  assert.equal(r.audioGate(row),'')
  r.connection.getDefaultNetSync=()=>{throw Error('offline')}
  assert.equal(r.audioGate(row),'wifi')
  row.kind='LocalFolder'
  assert.equal(r.audioGate(row),'')
  row.plan.chargingOnly=true
  r.batteryInfo.chargingStatus=0
  assert.equal(r.audioGate(row),'charge')
})

test('A paused channel accepts an isolated sample, never a subscription', async()=>{
  const {ctx,day,save,hook,r,state,line,received}=runner()
  hook.enabled=false
  const row=save()
  state.rows=[line(0,'not in sample')]
  assert.equal((await r.ChannelRunner.test(ctx,row)).completed,1)
  assert.equal((await r.ChannelRunner.manual(ctx,row,day)).error,'changed')
  assert.equal(received.length,1)
  assert.equal(JSON.parse(received[0].body).type,'test')
  assert.ok(!String(received[0].body).includes('not in sample'))
})

test('Bundled PCM and text contain eligible clips only, saved receipts survive a retry without resending audio', async()=>{
  const h=runner(), {r,ctx,state,day}=h
  const row=r.newChannel('MarkdownFolder','Example'), {plan}=row
  assert.equal(plan.audioText,'none')
  plan.audio='speech'
  plan.audioLayout='bundled'
  plan.audioText='both'
  const dir=ctx.filesDir+'/segments/'+day
  const content=new Map()
  const now=new Date(day+'T10:12:30').getTime()
  for(const [i,what] of ['first','second','ignored','deleted'].entries()){
    const started=now+i*10000, id=day+'_'+started+'_1'
    const pcm=Buffer.from([i+1,0,i+1,0])
    const audio=Buffer.concat([Buffer.from(r.Wav.header(pcm.length)),pcm])
    content.set(dir+'/10-12-30-000_'+started+'_1.wav',audio)
    state.rows.push({id,day,startMs:started,durMs:500,spkName:i===2?'外放':'我',text:what})
  }
  r.SegmentStore.loadTombstones=()=>[state.rows[3].id]
  r.AppStorage.get=()=>false
  Object.assign(r.fileIo,{
    OpenMode:{READ_ONLY:1}, accessSync:p=>p===dir, listFileSync:()=>[...content.keys()].map(p=>p.slice(dir.length+1)),
    statSync:p=>({size:content.get(p)?.length??0}), lstatSync:p=>({ino:[...content.keys()].indexOf(p),mtime:1,
      isSymbolicLink:()=>false,isFile:()=>content.has(p),isDirectory:()=>!content.has(p),size:content.get(p)?.length??0}),
    openSync:p=>({fd:p}),closeSync(){},readSync:(p,dest,{offset,length})=>{
      const chunk=content.get(p).subarray(offset,offset+length)
      new Uint8Array(dest).set(chunk)
      return chunk.length
    }
  })
  const seen=[], snap=r.emptySnapshot(day+'/audio')
  let crash=true
  const send=()=>r.deliverAudio(ctx,row,day,{async save(p,b,type){
    assert.equal(r.FileUse.busy(),true)
    if (crash && type.startsWith('text')) {crash=false;throw Error('network')}
    seen.push([p,Buffer.from(b)])
  }},snap,false,()=>{},()=>{})
  await assert.rejects(send(),/network/)
  assert.equal(r.FileUse.busy(),false)
  assert.equal(seen.length,1)
  assert.equal(await send(),2)
  assert.equal(await send(),0)
  assert.equal(seen[0][1].readUInt32LE(40),8)
  assert.deepEqual(seen[0][1].subarray(44),Buffer.from([1,0,1,0,2,0,2,0]))
  for(const [path,text] of seen.slice(1)){
    assert.ok(path.endsWith('.txt'))
    assert.match(String(text),/first[\s\S]*second/)
    assert.doesNotMatch(String(text),/ignored|deleted/)
  }
  assert.ok(!JSON.stringify(snap).includes('first'))
  const local=r.newChannel('LocalFolder','Local')
  local.plan=plan
  local.values.treeUri='file://docs/Folder'
  const active=h.store.save(local,{},[])
  const hold=new r.AudioHold(ctx,state.now)
  assert.equal(hold.pending(day).size,2)
  assert.equal(r.subscribedDay(active,r.isoDay(state.now,-1),state.now),false)
  const dest=h.store.resolve(active.id,active.revision)
  const ledger=new r.Receipts(ctx,dest)
  ledger.load(day)
  ledger.write(snap)
  assert.equal(hold.pending(day).size,0)
  r.fileIo.accessSync=()=>true
  r.fileIo.listFileSync=()=>[day,r.isoDay(state.now,-17),r.isoDay(state.now,1)]
  assert.equal(r.catchUpDay(ctx,active,state.now+3*86400000),day)
  assert.equal(r.catchUpDay(ctx,active,state.now),'')
})

test('Corrupt transcript cache and unreadable deletion list stop publication while local history stays readable',async()=>{
  const {harness,context:ctx}=await import('./import_harness.mjs')
  const h=harness(), day='2026-08-02', file=ctx.filesDir+'/transcripts/'+day+'.jsonl'
  const line={day,id:day+'_1650000000000_1',text:'fixture',startMs:1650000000000,durMs:2000}
  h.write(file,JSON.stringify(line)+'\n{"unfinished"')
  assert.equal(h.SegmentStore.loadTranscripts(ctx,day).length,1)
  assert.throws(()=>h.SegmentStore.loadTranscripts(ctx,day,true),/unreadable/)
  h.SegmentStore.dropTranscriptCache(day)
  assert.throws(()=>h.SegmentStore.loadTranscripts(ctx,day,true),/unreadable/)
  h.write(file,JSON.stringify(line)+'\n')
  assert.equal(h.SegmentStore.loadTranscripts(ctx,day,true).length,1)
  h.write(ctx.filesDir+'/privacy_tombstones.json','["partial"')
  assert.throws(()=>h.SegmentStore.loadTombstones(ctx,true),/unreadable/)
})
