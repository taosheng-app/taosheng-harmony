import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'
import { context as ctx, harness, idle } from './import_harness.mjs'

test('低内存和识别期间暂缓扫描，严重压力时只回收真正空闲的加速模型', ()=>{
  let now=1000000, timer, shutdown=0
  const {MediaBudget:b}=arkts('core/MediaBudget',['MediaBudget'],{Date:{now:()=>now}})
  const {LocalAsr:asr}=arkts('core/LocalAsr',['LocalAsr'],{MediaBudget:b,
    setTimeout:(fn,ms)=>{timer={fn,ms};return 1},clearTimeout:()=>{timer=undefined},hilog:{info(){}}})
  b.beginDecode()
  assert.ok(b.deferScan())
  b.endDecode()
  assert.equal(b.deferScan(),false)
  asr.worker={postMessage(){shutdown++},terminate(){}}
  asr.activeNpu=asr.ready=true
  b.pressure(false)
  asr.trimIdle()
  assert.equal(timer,undefined)
  asr.activeCpuThreads=1
  asr.trimIdle()
  assert.equal(timer.ms,30000)
  b.pressure(true)
  asr.trimIdle()
  assert.equal(timer.ms,1500)
  asr.preloading=true
  timer.fn()
  asr.preloading=false
  asr.waiters=[{id:1}]
  timer.fn()
  assert.equal(shutdown,0)
  asr.waiters=[]
  timer.fn()
  assert.equal(shutdown,1)
  now+=91000
  assert.equal(b.deferScan(),false)
})

test('4000 文件只有一条等待，队列满时不枚举，半满后只复查该文件，不推进完整扫描',async()=>{
  const h=harness(),path=ctx.filesDir+'/import-folders.json'
  const {MediaBudget}=arkts('core/MediaBudget',['MediaBudget'])
  const {stable}=arkts('core/imports/FolderRules',['stable'],h)
  const files=Array.from({length:4000},(_,i)=>({name:i+'.wav',size:2,modified:1756100000000,
    startMs:1756100000000+i,firstSeen:1756100000000,existing:true,durationMs:1000,state:i===0?'waiting':'listed'}))
  const folder={id:'1760000000000',name:'Test',uri:'file://docs/Test',files,lastScan:0,enabled:true,
    source:'local',history:'list',kind:'normal',organize:false,added:1760000000000}
  const put=f=>h.write(path,JSON.stringify(f))
  put([folder])
  let queued=4, lists=0, activated=0, timer
  const visited=[]
  const RecordingFolders={supported:()=>true,activate:async uri=>{activated++;if(uri.endsWith('revoked'))throw Error('revoked')},
    deactivate:async()=>{},path:async()=>'/test',list:async(p,f)=>{lists++;return f.files},
    child:async (p,n)=>{visited.push(n);if(n.startsWith('gone'))throw Error('moved');return p+'/'+n}}
  const {FolderWatch:w}=arkts('core/imports/FolderWatch',['FolderWatch'],{...h,RecordingFolders,MediaBudget,stable,
    ImportLibrary:{load:()=>Array.from({length:queued},()=>({state:'queued'}))},
    ImportManager:{touch(){},isPaused:()=>false,receive:async()=>({entry:{id:'1760000000001'}})},
    setTimeout:(fn,ms)=>{timer={fn,ms};return 1},clearTimeout:()=>{}})
  w.tick(ctx)
  await idle(w)
  assert.equal(lists,1)
  const last=w.all(ctx)[0].lastScan
  assert.equal(timer.ms,15000)
  timer.fn()
  await idle(w)
  assert.equal(activated,1)
  assert.equal(visited.length,0)
  queued=2
  timer.fn()
  await idle(w)
  assert.equal(lists,1)
  assert.deepEqual(visited,['0.wav'])
  assert.equal(w.all(ctx)[0].lastScan,last)
  assert.equal(w.all(ctx)[0].files[0].state,'linked')
  const missing=Array.from({length:9},(_,i)=>({...files[0],name:'gone'+i+'.wav'}))
  put([{...folder,id:'1760000000002',uri:'file://docs/revoked'}, {...folder,files:[...missing,files[0]]}])
  visited.length=0
  await w.resume(ctx)
  assert.equal(visited.length,8)
  timer.fn()
  await idle(w)
  assert.equal(visited.at(-1),'0.wav')
  assert.equal(w.all(ctx)[1].files.at(-1).state,'linked')
  assert.equal(lists,1)
})

test('严重内存压力下重载只启用长图，压力解除后等空闲再恢复双图', async () => {
  let now = 100000, id = 0
  const timers = new Map(), starts = []
  const { MediaBudget } = arkts('core/MediaBudget', ['MediaBudget'], { Date: { now: () => now } })
  class ThreadWorker {
    postMessage(m) {
      if (m.msgType !== 'init') return
      starts.push(m.deferShort)
      queueMicrotask(() => {
        this.onmessage({ data: { msgType: 'ready', ok: true, preloading: true } })
        this.onmessage({ data: { msgType: 'preload', npu: true } })
      })
    }
    terminate() {}
  }
  const { LocalAsr: asr } = arkts('core/LocalAsr', ['LocalAsr'], {
    MediaBudget, worker: { ThreadWorker }, TIER_SENSE_VOICE: 15, hilog: { info() {} },
    Runtime: { numThreads: 1, arenaOff: true }, ContentLanguage: { current: 'zh' }, recognitionCode: v => v,
    setTimeout(fn, ms) { timers.set(++id, { fn, ms }); return id }, clearTimeout(i) { timers.delete(i) }
  })
  MediaBudget.pressure(true)
  assert.ok(await asr.ensure(ctx, 15, 'auto'))
  assert.equal(timers.get(asr.idleTimer).ms, 1500)
  now += 91000
  assert.ok(await asr.ensure(ctx, 15, 'auto'))
  assert.deepEqual(starts, [true])
  const idle = timers.get(asr.idleTimer)
  assert.equal(idle.ms, 30000)
  idle.fn()
  assert.equal(asr.readyNow(), false)
  assert.ok(await asr.ensure(ctx, 15, 'auto'))
  assert.deepEqual(starts, [true, false])
  assert.equal(asr.idleTimer, -1)
})
