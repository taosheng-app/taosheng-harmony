import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const hilog = { info() {}, warn() {}, error() {} }
const { planDuplicates } = arkts('core/TodoIndex', ['planDuplicates'])
const taskpool = {
  Priority: { LOW: 1 },
  Task: class { constructor(fn, ...args) { this.run = () => fn(...args) } },
  execute: async task => task.run()
}
const ctx = { filesDir: '/test' }
const state = { accepted: ['c', 'b'], done: ['c'], ignored: ['f'], hidden: ['g'], seeded: true }
const row = (id, day = '2026-01-01', rowId = 'o_1') =>
  ({ id, day, rowId, category: '待办', due: '' })
const sample = [row('a'), row('b'), row('c'), row('d','2026-01-02'), row('e',undefined,''),
  row('f'), row('g'), row('h',undefined,'o_2'), row('i',undefined,'o_2')]

test('按日和原话分组，保留已接受且已完成的记录，同分取最早，重复运行幂等', () => {
  const result = planDuplicates(sample,state)
  assert.equal(result.groups,2)
  assert.deepEqual([...result.ids],['a','b','i'])
  assert.equal(planDuplicates(sample,{...state, ignored:state.ignored.concat(result.ids)}).groups,0)
  const many = Array.from({length:30000}, (_,i)=>row('oi_'+i,undefined,'o_'+i))
  assert.equal(planDuplicates(many,state).groups,0)
})

test('去重期间用户修改了记录，丢弃过期结果。成功后未变化的归档只扫描一次', async () => {
  let rev=1, reads=0, writes=0
  const fileIo={accessSync:()=>true,statSync:()=>({ino:1,mtimeNs:rev,size:100})}
  const st={...state}
  const { MemoryStore:M }=arkts('core/MemoryStore',['MemoryStore'],{
    hilog,fileIo,Resume:{mark(){}},duplicates:async()=>{reads++;return planDuplicates(sample,st)}
  })
  M.loadState=()=>st
  M.saveState=()=>{writes++;rev++;return true}
  const work=M.dedupByRow(ctx)
  rev++
  await work
  assert.equal(writes,0)
  await Promise.all([M.dedupByRow(ctx),M.dedupByRow(ctx)])
  await M.dedupByRow(ctx)
  assert.equal(writes,1)
  assert.equal(reads,2)
  assert.deepEqual(st.ignored,['f','a','b','i'])
})

test('首页只依赖选定日、今天和关联数据，原子替换和跨日可见',()=>{
  const stamps=new Map()
  const fileIo={statSync:path=>{
    if (!stamps.has(path)) throw {code:13900002}
    return {ino:stamps.get(path),mtimeNs:0,size:128}
  }}
  const {homeVersion}=arkts('core/Resume',['homeVersion'],{fileIo})
  const key=(day='2026-12-31')=>homeVersion('/test',day,'2026-12-30',day)
  const empty=key()
  assert.ok(empty)
  stamps.set('/test/transcripts/2024-12-01.jsonl',1)
  assert.equal(key(),empty)
  for(const file of ['transcripts/2026-12-31.jsonl','digest/2026-12-30.json','items.json','things_state.json','stars.json','todos_state.json']){
    const old=key()
    stamps.set('/test/'+file,1)
    const first=key()
    assert.notEqual(first,old)
    stamps.set('/test/'+file,2)
    assert.notEqual(key(),first)
    stamps.delete('/test/'+file)
    assert.equal(key(),old)
  }
  assert.notEqual(key(),key('2027-01-01'))
})

test('录音时长只读增量，删除、跨日均清除旧值',async()=>{
  let reads=0, version='a'
  let files=['one.wav','log.txt']
  const fileIo={accessSync:()=>true,listFileSync:()=>files}
  const {SpeechIndex}=arkts('core/HistoryTasks',['SpeechIndex'],{
    fileIo,taskpool,fileVersion:()=>version,wavDuration:()=>{reads++;return 1000}
  })
  const index=new SpeechIndex()
  assert.equal(await index.read('today'),1000)
  assert.equal(await index.read('today'),1000)
  files.push('two.wav')
  version='b'
  assert.equal(await index.read('today'),2000)
  files.shift()
  version='c'
  assert.equal(await index.read('today'),1000)
  assert.equal(reads,2)
  assert.equal(await index.read('tomorrow'),1000)
  assert.equal(reads,3)
})

test('睡眠历史合并并发请求，未变化不重读，失败可重试',async()=>{
  let read=0, fail=false
  const SleepStore={revision:0}
  const NightHistory={read(){read++;if(fail)throw Error('unavailable');return {point:null,hours:[],samples:[]}}}
  const {NightAuto:N}=arkts('core/NightAuto',['NightAuto'],{SleepStore,NightHistory,
    fileVersion:()=>'-',taskpool,hilog,SleepWindows:{automatic:()=>({}),fallback:()=>({})},Resume:{mark(){}}})
  await Promise.all([N.refresh(ctx),N.refresh(ctx)])
  await N.refresh(ctx)
  assert.equal(read,1)
  SleepStore.revision++
  fail=true
  assert.equal(await N.refresh(ctx),undefined)
  fail=false
  assert.ok(await N.refresh(ctx))
  assert.equal(read,3)
})

test('导入的睡眠会话每晚只读一次，共用作息样本与首页统计，坏记录不覆盖其它夜晚',()=>{
  const startMs=new Date(2026,11,30,22).getTime(),endMs=startMs+8*3600000
  let reads=0
  const fileIo={accessSync:p=>!p.endsWith('night_times.json'),listFileSync:()=>['20261230-220000','20261111-210000','history.json'],
    readTextSync:p=>{
      reads++
      if(p.includes('20261111'))return '{'
      return JSON.stringify({startMs,endMs,id:'20261230-220000',chunks:[],state:'done',source:'pcm-events',
        events:[{kind:'snore',startMs:startMs+100000,endMs:startMs+102000}],summary:{snoreMs:2000,coughCount:0}})
    }}
  const deps={fileIo,hilog}
  for(const name of ['SleepStore','SleepOnset','NightEvents','NightWindow','NightTrend','NightHistory']){
    Object.assign(deps,arkts('core/'+name,name==='NightWindow'?[name,'SleepWindows']:[name],{...deps}))
  }
  const result=deps.NightHistory.read('/test/sleep','2026-12-31',endMs+60000)
  assert.equal(reads,2)
  assert.equal(result.point.snoreMs,2000)
  assert.equal(result.hours.length,24)
})

test('提前提醒、晚间提醒和强提醒共用去重索引，原话 id 可含分隔符',async()=>{
  const {TodoReminder:T}=arkts('core/TodoReminder',['TodoReminder'],{hilog,
    notificationManager:{isNotificationEnabled:async()=>true,ContentType:{NOTIFICATION_CONTENT_BASIC_TEXT:1},publish:async()=>{}}})
  const todos=['a','b','c','d'].map(x=>({id:'日|'+x,due:'2020-12-20 10:00',content:x}))
  T.loadEngineSent=()=>['lead|日|a|2020-12-20 10:00|10','eve|日|b|2020-12-20 10:00|18','strong|日|c|2020-12-20 10:00']
  T.loadSent=()=>[]
  let saved=[]
  T.saveSent=(_,keys)=>{saved=[...keys]}
  assert.equal(await T.check(ctx,todos),1)
  assert.deepEqual(saved,['日|d|2020-12-20 10:00'])
})

test('随时做排序保留首次位置，未排序条目维持原顺序',()=>{
  const {TodoAgenda}=arkts('core/TodoAgenda',['TodoAgenda'])
  const items=['c','a','d','b'].map(id=>({id}))
  TodoAgenda.sortFree(items,['b','a','b'])
  assert.deepEqual(items.map(x=>x.id),['b','a','c','d'])
})
