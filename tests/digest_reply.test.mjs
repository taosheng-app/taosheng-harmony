import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { parseDigestReply } = arkts('core/DigestReply', ['parseDigestReply'])
const rows = ['a','c'].map((id,i)=>({ id, text:'原话'+id, startMs:1000+i*3000, durMs:900 }))
const numbers = new Map([['a',3],['c',5]])
const event = {from:1,to:2,title:'同步',summary:'无效摘要',points:['保留','越界'],
  evidence:{title:[1],summary:[3],points:[[2],[0]]}}
const parse = changes => parseDigestReply(JSON.stringify({events:[event],items:[],...changes}),rows,numbers,[{id:1}],true)

test('批内编号映射回全天精确成员，只保留有依据的提取项、要点和已给待办',()=>{
  const result = parse({items:[1,3,0,1.5].map(line=>({category:'待办',content:'确认',line})),
    done_hints:[{item_id:1,line_id:3},{item_id:1},{item_id:2,line_id:1},{item_id:1,line_id:2},{item_id:1,line_id:1}]})
  const e = result.events[0]
  assert.deepEqual([e.from,e.to,...e.rowIds],[3,5,'a','c'])
  assert.deepEqual([...e.points],['保留'])
  assert.equal(e.summary,'保留')
  assert.deepEqual(Array.from(result.items,i=>i.rowId),['a'])
  assert.deepEqual([...result.doneIds],[1])
  assert.deepEqual({...result.hints[0]},{itemId:1,lineId:5,text:'原话c'})
})

test('拒绝空回复、漏行、重叠、缺标题依据和跨批引用，自定义旧模板保留兼容',()=>{
  for(const events of [[],[{...event,to:1}],[event,event],[{...event,evidence:null}],[{...event,to:3}]]){
    assert.throws(()=>parse({events}))
  }
  const old = JSON.stringify({events:[{from:1,to:2,title:'旧模板'}],items:[]})
  assert.equal(parseDigestReply(old,rows,numbers,[],false).events[0].title,'旧模板')
})

function store(result) {
  const saved = [], done = [], runs = []
  const prev = [{from:1,to:1,title:'已有内容'}]
  const todos = [{id:'a',content:'核对'}]
  const { MemoryStore:m } = arkts('core/MemoryStore',['MemoryStore'],{
    Topic:{outside:(_,r)=>r}, EnvSound:{filterForDigest:(_,r)=>r},hilog:{info(){}},
    Digest:{loaded:true,load:()=>true,run:async()=>result(prev,todos),save:(_,day,val)=>saved.push(val)},
    DigestRun:{begin(){},finish:(_,d,n,ok)=>runs.push(ok)}
  })
  Object.assign(m,{transcripts:()=>rows,loadState:()=>({}),loadItems:()=>[],todosFromState:()=>todos.slice(),listTodos:()=>todos.slice(),digestIgnored:()=>[],
    loadDay:()=>({events:structuredClone(prev)}),setDone:(_,id)=>done.push(id),
    applyPeopleEditsToBatch(){},mergeItems(){},itemsOfDay:()=>[]})
  return {saved,done,runs,run:()=>m.runDigest({},'2026-04-10')}
}

test('本次全是外放或等待期间发生编辑时，不覆盖原有事件和待办',async()=>{
  const media = store(()=>({events:[],items:[],doneIds:[],note:'broadcast'}))
  await media.run()
  assert.deepEqual([media.saved,media.done,media.runs],[[],[],[false]])
  const edited = store(prev=>{prev[0].title='手动修正'; return parse({})})
  await assert.rejects(edited.run())
  assert.deepEqual([edited.saved,edited.done],[[],[]])
})

test('返回时再次核对待办身份，编辑后不误勾，原条目不变时才完成',async()=>{
  for(const edited of [false,true]) {
    const m=store((prev,todos)=>{
      if(edited) todos[0]={id:'a',content:'核对',due:'明天'}
      return parse({done_hints:[{item_id:1,line_id:1}]})
    })
    await m.run()
    assert.deepEqual(m.done,edited?[]:['a'])
  }
})


test('自动整理保留未就绪事件，跨边界的旧事件不会被截短',()=>{
  const {EventRows}=arkts('core/EventRows',['EventRows'])
  const index=new EventRows(rows)
  const a={from:1,to:1}, b={from:2,to:2}
  assert.deepEqual([...index.deferred([a,b],['a'])],[b])
  assert.throws(()=>index.deferred([{from:1,to:2}],['a']))
})

test('等待回复时删除原话会终止写入，正常追加不阻断',async()=>{
  for(const remove of [true,false]){
    const original=rows.slice()
    const m=store(()=>{const r=parse({}); if(remove)rows.pop();else rows.push({id:'new'});return r})
    try{
      if(remove) await assert.rejects(m.run())
      else await m.run()
      assert.equal(m.saved.length,remove?0:1)
    }finally{rows.splice(0,rows.length,...original)}
  }
})

test('导入原话仍参与日常整理，专题和被环境声设置排除的原话除外',()=>{
  const { MemoryStore }=arkts('core/MemoryStore',['MemoryStore'],{
    Topic:{outside:(_,rows)=>rows.filter(r=>!r.topic)},
    EnvSound:{filterForDigest:(_,rows)=>rows.filter(r=>!r.hold)}
  })
  const input=[{id:'live'},{id:'file',importId:'1'},{id:'topic',topic:true},{id:'held',hold:true}]
  assert.deepEqual(Array.from(MemoryStore.digestCandidates({},input),r=>r.id),['live','file'])
})
