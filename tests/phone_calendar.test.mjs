import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const ctx = {filesDir:'mock'}
function setup() {
  let id = 0, now = Date.now()
  const files = new Map(), events = new Map()
  const todo = {id:'item',content:'周会',due:String(now+3600000),who:'',strong:true,done:false}
  const calendar = name => ({
    getConfig:()=>({enableReminder:true}),
    async addEvent(event) {
      events.set(++id,{...event,id,name})
      return id
    },
    async getEvents(ids) {
      return [...events.values()].filter(e=>e.name===name && ids.includes(e.id)).map(e=>structuredClone(e))
    },
    async updateEvent(event) {
      assert.equal(events.get(event.id).name,name)
      events.set(event.id,{...event,name})
    },
    async deleteEvent(id) {
      assert.equal(events.get(id).name,name)
      events.delete(id)
    }
  })
  const todos=[todo]
  const main = calendar('main'), local = calendar('local')
  const {PhoneCalendar: p} = arkts('core/PhoneCalendar',['PhoneCalendar'], {
    AtomicFile:{readText:path=>files.get(path)??'',writeText:(path,text)=>files.set(path,text)},
    calendarManager:{getCalendarManager:()=>({getCalendar:async()=>main}),EventType:{NORMAL:1},EventFilter:{filterById:ids=>ids}},
    Reminders:{cooling:()=>true},MemoryStore:{listTodos:()=>todos},
    hilog:{info(){}},parseDueMs:Number,hasClock:()=>true,Date:{now:()=>now}
  })
  Object.assign(p,{hasPerm:()=>true,ensurePerm:async()=>true,findStrongCalendar:async()=>local,ensureStrongCalendar:async()=>local})
  const add = ()=>p.add(ctx,todo.id,todo.content,todo.due,todo.who)
  const sync = (active=true)=>p.syncStrong(ctx,true,active)
  return {p,todo,todos,main,local,events,files,add,sync,advance:ms=>{now+=ms}}
}

test('并发加入日历与强提醒只保留一个日程，关闭时只撤回应用添加的到点提醒', async()=>{
  const {p,events,add,sync} = setup()
  const [id,again,res] = await Promise.all([add(),add(),sync()])
  assert.equal(res.error,'')
  assert.equal(id,again)
  assert.equal(p.strongEventOf(ctx,'item'),id)
  assert.equal(events.size,1)
  assert.deepEqual(Array.from(events.get(id).reminderTime),[0])
  events.get(id).reminderTime.push(15)
  await sync(false)
  assert.deepEqual(Array.from(events.get(id).reminderTime),[15])
  assert.equal(p.strongEventOf(ctx,'item'),0)
  assert.equal(p.eventOf(ctx,'item'),id)
})

test('用户已有到点和提前提醒，完成后均保留，用户手动改动也不会被覆盖', async()=>{
  for (const times of [[15,0],[15]]) {
    const {todo,events,add,sync} = setup()
    const id = await add()
    events.get(id).reminderTime=times.slice()
    await sync()
    assert.equal(events.get(id).reminderTime.length,2)
    events.get(id).reminderTime=times.slice()
    todo.done=true
    await sync()
    assert.deepEqual(Array.from(events.get(id).reminderTime),times)
  }
})

test('先排强提醒后加日历会迁移，撤销普通日程仍有强提醒，临近到点不取消', async()=>{
  const {p,events,add,sync,advance} = setup()
  await sync()
  assert.equal(events.get(p.strongEventOf(ctx,'item')).name,'local')
  const id = await add()
  assert.equal(p.strongEventOf(ctx,'item'),id)
  assert.equal(events.size,1)
  assert.ok(await p.remove(ctx,'item'))
  assert.equal(events.size,1)
  const localId=p.strongEventOf(ctx,'item')
  assert.equal(events.get(localId).name,'local')
  advance(3570000)
  assert.equal((await sync()).linked,1)
  assert.ok(events.has(localId))
  await sync(false)
  assert.equal(events.size,0)
})

test('日程改期时不覆盖用户时间，待办仍在原时刻提醒',async()=>{
  const {todo,events,add,sync,p}=setup()
  const id=await add()
  await sync()
  events.get(id).startTime+=600000
  await sync()
  assert.equal(events.get(id).startTime,Number(todo.due)+600000)
  assert.equal(events.get(id).reminderTime.length,0)
  assert.equal(events.get(p.strongEventOf(ctx,'item')).startTime,Number(todo.due))
})

test('损坏的日历关联记录阻止重复写入，修复后队列可继续', async()=>{
  const {files,events,add,sync} = setup()
  files.set('mock/calendar_links.json','{')
  assert.equal(await add(),0)
  assert.ok((await sync()).error)
  assert.equal(events.size,0)
  assert.equal(files.get('mock/calendar_links.json'),'{')
  files.clear()
  assert.ok(await add())
})

test('默认日历关闭提醒时保留独立兜底，不改用户的日历开关',async()=>{
  const {p,events,main,add,sync}=setup()
  main.getConfig=()=>({enableReminder:false})
  await sync()
  const old=p.strongEventOf(ctx,'item')
  const id=await add()
  assert.equal(p.strongEventOf(ctx,'item'),old)
  assert.equal(events.get(id).reminderTime,undefined)
  assert.equal(events.get(old).name,'local')
  assert.equal(events.size,2)
})

test('迁移到独立日历失败时保留原日程和强提醒',async()=>{
  const {p,events,add,sync,local}=setup()
  const id=await add()
  await sync()
  local.addEvent=async()=>{throw Error('unavailable')}
  assert.equal(await p.remove(ctx,'item'),false)
  assert.ok(events.get(id).reminderTime.includes(0))
  assert.equal(p.strongEventOf(ctx,'item'),id)
  assert.equal(p.eventOf(ctx,'item'),id)
})

test('第二条预约失败后重试不重复添加第一条，也不丢失内联提醒归属',async()=>{
  for(const attached of [true,false]){
    const {p,events,add,sync,local,todos,todo}=setup()
    todos.push({...todo,id:'other',content:'另一条'})
    const id=attached?await add():0
    const create=local.addEvent
    local.addEvent=async e=>{
      if(e.title==='另一条')throw Error('unavailable')
      return create(e)
    }
    assert.ok((await sync()).error)
    const first=p.strongEventOf(ctx,'item')
    assert.ok(first)
    local.addEvent=create
    assert.equal((await sync()).linked,2)
    assert.equal(p.strongEventOf(ctx,'item'),first)
    assert.equal(events.size,2)
    await sync(false)
    assert.equal(events.size,attached?1:0)
    if (attached)assert.equal(events.get(id).reminderTime.length,0)
  }
})

test('日历关联文件写入失败，撤销刚创建的日程或到点提醒',async()=>{
  for(const attached of [true,false]){
    const {events,files,add,sync}=setup()
    const id=attached?await add():0
    if(attached)events.get(id).reminderTime=[20]
    const write=files.set.bind(files)
    files.set=()=>{throw Error('full')}
    assert.ok((await sync()).error)
    if(attached)assert.deepEqual(events.get(id).reminderTime,[20])
    else assert.equal(events.size,0)
    files.set=write
    assert.equal((await sync()).linked,1)
    assert.equal(events.size,1)
  }
})
