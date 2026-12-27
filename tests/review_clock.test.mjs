import assert from 'node:assert/strict'
import test from 'node:test'
import {arkts} from './arkts.mjs'

const minute = 60000, hour = 60 * minute
const time = (day, h=0, m=0) => new Date(2026, 11, day, h, m).getTime()
const dayOf = stamp => {
  const day = new Date(stamp)
  return [day.getFullYear(), String(day.getMonth()+1).padStart(2,'0'), String(day.getDate()).padStart(2,'0')].join('-')
}
const clock = arkts('core/WallClock', ['localSlot','latestSlot','signalTime','futureTime','reviewAttempt'])
const plain = v => JSON.parse(JSON.stringify(v))
const hilog = {info(){}}

function environment() {
  const data = new Map()
  class DeviceFiles {
    read(key) { return data.get('files/' + key) ?? '' }
    write(key, value) { data.set('files/' + key, value) }
  }
  const pref = {
    putSync: (k,v) => data.set(k,v), getSync: (k,v) => data.has(k)?data.get(k):v,
    hasSync: k => data.has(k), deleteSync: k => data.delete(k), flush: cb => cb?.(), flushSync() {}
  }
  let now = time(2, 23)
  class FakeClock extends Date {
    static now() { return now }
  }
  const h = {Date: FakeClock, setTime: at => now = at, preferences: {getPreferencesSync:()=>pref},
    hilog, DeviceFiles, PLAYBACK_NORMAL:'Digest', data, ...clock}
  Object.assign(h,arkts('core/Settings',['Settings','AppFlags'],h))
  Object.assign(h,arkts('core/DigestSchedule',['DigestSchedule'],h))
  h.AppFlags.autoDiaryAt = '22:00'
  const days = {}, lines = {}, documents = new Map()
  const items = [], notices = [], attempts = [], pending = []
  Object.assign(h,{days, lines, items, attempts, notices, pending, documents, Runtime:{},
    SegmentStore:{dayOf, loadPending:()=>pending},
    MemoryStore:{
      transcripts:(_,d)=>lines[d]||[], loadDay:(_,d)=>({events:days[d]||[]}),
      loadState:()=>({hidden:[],ignored:[]}), loadItems:()=>items,
      autoReadyIds:(_,d)=>(lines[d]||[]).map(r=>r.id),
      runDigest:async (_,d)=>({events:days[d]||[]})
    },
    Diary:{load:(_,d)=>documents.get(d), generate:async (_,d)=>{
      attempts.push(d)
      const doc={ok:true, at:now}
      documents.set(d,doc)
      return doc
    }},
    Stars:{load:()=>[],has:()=>false},StarWatch:{due:()=>[]},
    ReviewNotice:{publish:async (_,d)=>notices.push(d)}
  })
  Object.assign(h,arkts('core/ReviewScope',['reviewWindow','reviewMaterial','inReview'],h))
  Object.assign(h,arkts('core/ReviewDelivery',['ReviewDelivery'],h))
  return h
}

test('延迟及跨午夜仍取最近应到的一天，下一轮回到当地设定时刻',async()=>{
  const h=environment()
  const tick=async at=>{h.setTime(at);return h.ReviewDelivery.run({},at,false)}
  assert.equal(await tick(time(2,1,20)),'diary=1')
  assert.equal(await tick(time(2,21,59)),'')
  assert.equal(await tick(time(2,22)),'diary=1')
  assert.equal(await tick(time(2,23)),'')
  assert.equal(await tick(time(6,6)),'diary=1')
  assert.deepEqual(h.attempts,['2026-12-01','2026-12-02','2026-12-05'])
  assert.deepEqual(h.attempts,h.notices)
})

test('切换夏令时的两天仍取当地 22 点，窗口可以为 23 或 25 小时',()=>{
  const old=process.env.TZ
  try{
    process.env.TZ='America/New_York'
    const h=environment()
    for (const [day,hours] of [['2026-03-08',23],['2026-11-01',25]]) {
      const {start,end}=h.reviewWindow(day)
      assert.equal(new Date(start).getHours(),22)
      assert.equal(new Date(end).getHours(),22)
      assert.equal(end-start,hours*hour)
      assert.equal(clock.latestSlot(end-1,1320),start)
      assert.equal(clock.latestSlot(end,1320),end)
    }
  }finally{if(old===undefined) delete process.env.TZ;else process.env.TZ=old}
})

test('提前手动生成不发通知，到点后仍纳入后续内容，随后不重复请求模型',async()=>{
  const h=environment()
  const day='2026-12-02'
  h.setTime(time(2,20))
  await h.ReviewDelivery.manual({},day,()=>{})
  assert.equal(h.notices.length,0)
  h.setTime(time(2,22))
  for(let i=0;i<2;i++)await h.ReviewDelivery.run({},h.Date.now(),false)
  assert.deepEqual(h.notices,[day])
  assert.deepEqual(h.attempts,[day,day])
})

test('补转写期间取消或重设排期，旧任务不能继续发起回顾或通知',async()=>{
  for(const action of ['off','move']) {
    const h=environment()
    h.pending.push({startMs:time(2,10)})
    h.Runtime.reviewDrain=async()=>{
      if(action==='off')h.Settings.saveAutoDiary({},false)
      else h.Settings.saveAutoDiaryAt({},'23:30')
    }
    await h.ReviewDelivery.run({},h.Date.now(),false)
    assert.equal(h.attempts.length,0)
    assert.equal(h.notices.length,0)
  }
})

test('失败只占本轮次数，10 分钟和 20 分钟后各一次，校时和下一轮不受阻',async()=>{
  const h=environment()
  h.Diary.generate=async(_,d)=>{h.attempts.push(d);return {ok:false}}
  for(const offset of [0,5,10,29,30,60,120]) {
    h.setTime(time(2,22)+minute*offset)
    await h.ReviewDelivery.run({},h.Date.now(),false)
  }
  assert.equal(h.attempts.length,3)
  h.setTime(time(2,22,5))
  await h.ReviewDelivery.run({},h.Date.now(),false)
  assert.equal(h.attempts.length,4)
  h.setTime(time(3,22))
  await h.ReviewDelivery.run({},h.Date.now(),false)
  assert.equal(h.attempts.length,5)
})

test('回顾按开始时刻左开右闭，关联提取项跟随，媒体排除且相邻两天无重复',()=>{
  const h=environment()
  const first='2026-12-01', today='2026-12-02'
  const event=(title,startMs,sourceEventId,scene='对话')=>({title,startMs,sourceEventId,scene})
  h.days[first]=[event('edge',time(1,22),1),event('evening',time(1,22)+1,2)]
  h.days[today]=[event('media',time(2,8),3,'媒体'),event('end',time(2,22),4),event('next',time(2,22)+1,5)]
  h.items.push({id:'1',content:'outside',createdAt:time(2,10),sourceEventId:1},
    {id:'2',content:'attached',createdAt:time(3,11),sourceEventId:2},
    {id:'3',content:'media',createdAt:time(2,10),sourceEventId:3},
    {id:'4',content:'standalone',createdAt:time(2,11)})
  const material=day=>h.reviewMaterial({},h.reviewWindow(day))
  assert.deepEqual(plain(material(today).events.map(e=>e.title)),['evening','end'])
  assert.deepEqual(plain(material(today).items.map(e=>e.content)),['standalone','attached'])
  assert.deepEqual(plain(material('2026-12-03').events.map(e=>e.title)),['next'])
  assert.throws(()=>h.reviewWindow('2026-02-30'))
})

test('转写时间回拨后重建异常远期批次，保持间隔、来源、网络限制和已到期任务',()=>{
  const h=environment()
  const now=time(1,9)
  const f=h.AppFlags
  Object.assign(f,{asrRealtime:false,asrIntervalMin:120,asrNextFlushAt:time(9),asrWifiOnly:true,asrSource:'custom'})
  const {AsrSchedule}=arkts('core/AsrSchedule',['AsrSchedule'],h)
  AsrSchedule.onWifi=()=>false
  h.Settings.recoverAsrClock({},now)
  assert.equal(f.asrNextFlushAt,now+120*minute)
  assert.equal(AsrSchedule.gate(now,false),'wait')
  h.Settings.recoverAsrClock({},now+minute)
  h.Settings.recoverAsrClock({},now+130*minute)
  assert.equal(f.asrNextFlushAt,now+120*minute)
  assert.equal(AsrSchedule.gate(now+120*minute,false),'wifi')
  assert.equal(AsrSchedule.gate(now+120*minute,false,'local'),'ok')
  assert.equal(f.asrSource,'custom')
  assert.equal(f.asrRealtime,false)
  assert.equal(f.asrWifiOnly,true)
  assert.equal(f.asrIntervalMin,120)
})

test('整理时间回拨只校准一次，旧代次和未来的凭据不再阻塞新排期',()=>{
  const {Settings,DigestSchedule}=environment()
  const now=time(1,8)
  Settings.saveDigestHistory({},'interval',{lastAttempt:time(7),lastSuccess:time(6),failure:'retryable',failures:4})
  assert.deepEqual(plain(Settings.loadDigestHistory({},'interval',now)),
    {lastAttempt:0,lastSuccess:0,failure:'none',failures:0})
  const old=Settings.loadDigestTimedState({},time(7))
  Settings.completeDigestTimed({},{generation:old.generation,target:time(7,10)})
  const state=Settings.loadDigestTimedState({},now)
  assert.notEqual(state.generation,old.generation)
  assert.equal(state.since,now)
  Settings.completeDigestTimed({},{generation:old.generation,target:time(7,11)})
  const later=Settings.loadDigestTimedState({},now+hour)
  assert.deepEqual(plain(later),plain(state))
  assert.equal(DigestSchedule.pendingTimed(later.generation,true,later.since,later.completed,
    now+hour,[now-minute,now+minute,now+60*minute]).target,now+60*minute)
  Settings.completeDigestTimed({},{generation:later.generation,target:time(3,10)})
  assert.equal(Settings.loadDigestTimedState({},now+hour).completed,0)
})

test('校时后静止窗口不会继续堆积采样，熄屏、安静等信号重新起算',()=>{
  const h=environment()
  const {MotionStill}=arkts('core/MotionStill',['MotionStill'],h)
  const motion=new MotionStill()
  const sample={x:0,y:0,z:9.81}
  const before=time(6,23), after=time(2,23)
  h.setTime(before)
  motion.listener(sample)
  h.setTime(before+11000)
  motion.listener(sample)
  assert.ok(motion.stillSince>=before)
  assert.equal(clock.signalTime(before,after),after)
  assert.equal(clock.signalTime(0,after),0)
  assert.equal(clock.signalTime(after+30000,after),after+30000)
  for(let i=0;i<240;i++) {
    h.setTime(after+i*200)
    motion.listener(sample)
    assert.ok(motion.samples.length<=51)
  }
  assert.ok(motion.stillSince>=after && motion.stillSince<after+12000)
})

test('同日未来足迹不会阻断新定位，保留历史，拒收异常新点和损坏日期写入',()=>{
  const h=environment()
  const files=new Map()
  const ctx={filesDir:'/sample'}
  const key='/sample/location/points-2026-12-02.json'
  const fileIo={accessSync:f=>files.has(f),mkdirSync(){}}
  const AtomicFile={readText:f=>files.get(f),writeText:(f,s)=>files.set(f,s)}
  h.AppFlags.locationOn=true
  const {LocationStore}=arkts('core/LocationStore',['LocationStore'],{...h,fileIo,AtomicFile})
  const add=t=>LocationStore.addPoint(ctx,1,1,8,t)
  h.setTime(time(2,21))
  assert.equal(add(time(2,21)),true)
  h.setTime(time(2,10))
  assert.equal(add(time(2,10)),true)
  assert.equal(add(time(2,12)),false)
  assert.equal(add(time(2,10)+1000),false)
  assert.deepEqual(JSON.parse(files.get(key)).map(p=>p.t),[time(2,10),time(2,21)])
  files.set(key,'broken')
  LocationStore.dayCache=undefined
  assert.equal(add(time(2,10)),false)
  assert.equal(files.get(key),'broken')
})

test('模型使用的连续编号映回跨天原事件，越界编号和损坏响应不形成假出处',()=>{
  const {Diary}=arkts('core/Diary',['Diary'],{ UiLanguage:{text:()=>''},$r:()=>'' })
  const sources=[{day:'2026-12-01',number:11,from:34,start:time(1,23)},
    {day:'2026-12-02',number:1,from:1,start:time(2,7)}]
  const raw=JSON.stringify({brief:'Summary',sections:[{title:'发生了什么',
    lines:[{text:'Yesterday',eventId:1},{text:'Today',eventId:2},{text:'Unknown',eventId:3}]}]})
  const doc=Diary.parse('2026-12-02',raw,'test',sources)
  const [before,today,unknown]=doc.sections[0].lines
  assert.deepEqual(plain(before),{text:'Yesterday',eventId:11,eventDay:'2026-12-01',eventFrom:34,eventStart:time(1,23)})
  assert.equal(today.eventDay,'2026-12-02')
  assert.equal(today.eventId,1)
  assert.equal(unknown.eventId,0)
  assert.match(Diary.markdown(doc),/2026-12-01 · E11/)
  assert.doesNotMatch(Diary.markdown(doc),/href="#E11"/)
  for(const value of ['{}','null','invalid','{"sections":[null,{"title":"待办","lines":[null]}]}']) {
    assert.equal(Diary.parse('2026-12-02',value,'test',sources).ok,false)
  }
})

test('定时生成与手动生成共享同日请求，回顾内容不含原话，失败保留旧版本',async()=>{
  const h=environment()
  const record={id:'a',text:'transcript-do-not-include',startMs:time(2,8)}
  h.lines['2026-12-02']=[record]
  h.days['2026-12-02']=[{title:'Review',startMs:time(2,8),from:1,to:1,scene:'工作',summary:'progress',people:[]}]
  h.MemoryStore.listTodos=()=>[]
  const requests=[]
  const files=new Map()
  class PromptPack {
    text(){return ''}
    static fill(){return ''}
  }
  const Digest={load:()=>true,ask:async(_,tpl,input)=>{
    requests.push(input)
    return {provider:'fake',content:JSON.stringify({brief:'Hi',sections:[{title:'一句话',lines:[{text:'hello',eventId:1}]}]})}
  }}
  const {Diary}=arkts('core/Diary',['Diary'],{...h,UiLanguage:{text:()=>''},$r:()=>'',PromptPack,
    Prompts:{text:()=>''},promptStamp:()=>'',Digest,
    fileIo:{accessSync:()=>true},AtomicFile:{writeText:(key,data)=>files.set(key,data)}})
  const ctx={filesDir:'/sandbox'},day='2026-12-02'
  const results=await Promise.all([Diary.generate(ctx,day),Diary.generate(ctx,day)])
  assert.equal(results[0].ok,true)
  assert.equal(requests.length,1)
  assert.doesNotMatch(requests[0],/transcript-do-not-include/)
  assert.match(requests[0],/2026-12-01 22:00/)
  const old=files.get('/sandbox/diary/'+day+'.json')
  assert.ok(old)
  Digest.ask=async()=>({content:'not json',provider:'fake'})
  assert.equal((await Diary.generate(ctx,day)).ok,false)
  assert.equal(files.get('/sandbox/diary/'+day+'.json'),old)
})

test('通知跳转只携带日期，通知关闭或系统未授权时不发送',async()=>{
  const h=environment()
  let enabled=true
  const actions=[],notices=[]
  const notificationManager={isNotificationEnabled:async()=>enabled, publish:async n=>notices.push(n),
    ContentType:{NOTIFICATION_CONTENT_BASIC_TEXT:1}}
  const wantAgent={OperationType:{START_ABILITY:1},WantAgentFlags:{UPDATE_PRESENT_FLAG:1},
    getWantAgent:async a=>{actions.push(a);return 'token'}}
  const {ReviewNotice}=arkts('core/ReviewNotice',['ReviewNotice'],{...h,notificationManager,wantAgent,$r:id=>id,
    UiLanguage:{text:(_,values)=>values?.[0]||'Tap'}})
  const ctx={abilityInfo:{name:'Main',bundleName:'app.test'}}
  const day='2026-12-02'
  assert.equal(await ReviewNotice.publish(ctx,day),true)
  assert.deepEqual(plain(actions[0].wants[0].parameters),{widgetPage:'review:'+day})
  assert.deepEqual(plain(notices[0].content.normal),{title:day,text:'Tap'})
  enabled=false
  assert.equal(await ReviewNotice.publish(ctx,day),false)
  enabled=true
  h.AppFlags.reviewNotify=false
  assert.equal(await ReviewNotice.publish(ctx,day),false)
  assert.equal(notices.length,1)
})
