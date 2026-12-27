import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

function setup(selected = 'custom') {
  let response = { ok:false,unsent:true,httpCode:0 }
  const calls = []
  const flags = { customUseLocal:true, doubaoUseLocal:false }
  const network = { netId:11 }
  const device = { source: 'local', ok: true }
  const deps = {
    AppFlags:flags, Runtime:{}, UiLanguage:{text:key=>key}, $r:x=>x,
    connection:{getDefaultNetSync:()=>network},
    AsrRouter:{
      current:()=>selected, isCloud:s=>s!=='local',
      async transcribe(ctx,path,source) {calls.push(source);return response}
    },
    LocalAsr:{
      ensure:async()=>true,
      transcribe:async()=>{calls.push('local');return device}
    }
  }
  const { AsrRecovery } = arkts('core/AsrRecovery',['AsrRecovery'],deps)
  const { AsrQueue } = arkts('core/AsrQueue',['AsrQueue'],{})
  const recovery = new AsrRecovery()
  const job = {id:'one',path:'local.wav',attempts:0}
  const run = async (item=job,options={}) => recovery.run({},item,item.source??selected,!!options.blocked,!!options.idle,()=>true)
  recovery.updateNetwork()
  return { recovery,run,flags,job,calls,network,AsrQueue,reply:r=>{ response=r } }
}

test('unsent speech falls back locally, new network releases backoff and local success is final', async () => {
  const { recovery,run,job,calls,network,reply } = setup()
  assert.equal((await run()).result.source,'local')
  assert.equal(job.attempts,0)
  assert.equal((await run()).fallback,true)
  assert.deepEqual(calls,['custom','local','local'])
  network.netId++
  recovery.updateNetwork()
  reply({ok:true,source:'custom'})
  assert.equal((await run()).result.source,'custom')
  assert.deepEqual(calls,['custom','local','local','custom'])
})

test('backoff is source specific and leaves unattempted jobs pending after a week', async () => {
  const { recovery:r,run,flags,job,calls,AsrQueue } = setup()
  flags.customUseLocal = false
  assert.ok((await run()).waiting)
  assert.ok((await run()).waiting)
  assert.deepEqual(calls,['custom'])
  const jobs = [job,{source:'local',importId:'recording'}]
  assert.ok(AsrQueue.selectReady(jobs,'custom',()=>true,false,(s,j)=>r.canSelect(s,j,Date.now())))
  assert.equal(jobs[0].source,'local')
  const now = Date.now()+7*86400000
  r.window.failed('custom',now)
  assert.ok(r.window.waiting('custom',now+959999))
  assert.ok(!r.window.waiting('custom',now+960000))
  assert.ok(!r.window.waiting('doubao',now))
  assert.equal(job.attempts,0)
})

test('pinned jobs and a post-upload timeout never look like an unsent automatic retry',async()=>{
  const { run,reply,calls,job } = setup()
  const pinned = {...job,importId:'import',source:'custom'}
  assert.ok((await run(pinned,{blocked:true})).waiting)
  reply({ok:false,httpCode:0,timedOut:true})
  assert.equal((await run()).result.timedOut,true)
  job.attempts=1
  assert.ok((await run()).fallback)
  assert.deepEqual(calls,['custom','custom','local'])
})

test('screen-off batch and explicit local imports remain independent',async()=>{
  const { run,recovery:r,job,reply,calls } = setup()
  assert.match((await run(job,{blocked:true,idle:true})).waiting,/ar_batch/)
  assert.equal(calls.length,0)
  reply({ok:true,source:'local'})
  assert.ok((await run({...job,source:'local',importId:'pinned'},{idle:true})).result.ok)
  assert.ok(!r.window.defer(Date.now()+600000,true))
  assert.ok((await run(job,{blocked:true,idle:true})).fallback)
})

test('an empty speech response may use the explicitly configured secondary service, network failures cannot',async()=>{
  const calls=[]
  let reply={ok:false,unsent:true}
  const { AsrRouter }=arkts('core/AsrRouter',['AsrRouter'],{
    AppFlags:{asrSource:'doubao',separateSpeakers:false,doubaoFallback:true},
    DoubaoAsr:{transcribe:async()=>reply},
    CloudAsr:{load:()=>true,transcribe:async()=>{calls.push('custom');return {ok:true,source:'custom'}}}
  })
  assert.equal((await AsrRouter.transcribe({},'a.wav')).unsent,true)
  assert.equal(calls.length,0)
  reply={ok:true,emptySpeech:true}
  assert.equal((await AsrRouter.transcribe({},'a.wav')).source,'custom')
  assert.equal(calls.length,1)
})

test('backup carries both per-source preferences without turning on cloud upload',()=>{
  const { exportPreferences }=arkts('core/backup/ExportPreferences',['exportPreferences'])
  const { mapSettings }=arkts('core/OrigSettings',['mapSettings'])
  const prefs={customUseLocal:false,doubaoUseLocal:true,asrSource:'doubao'}
  const { settings } =exportPreferences({exists:()=>false,json:name=>name==='settings.json'?{prefs}:undefined},false)
  assert.equal(settings.transcribe['useLocal.Custom'].value,false)
  assert.equal(settings.transcribe['useLocal.Doubao'].value,true)
  assert.equal(settings.transcribe.source,undefined)
  const restored=mapSettings(settings)
  assert.equal(restored.customUseLocal,false)
  assert.equal(restored.doubaoUseLocal,true)
  assert.equal(restored.asrSource,undefined)
})

test('official account pause goes local only for automatic audio, pins are never sent elsewhere',async()=>{
  const { run,reply,calls,job,recovery }=setup('official')
  reply({ok:false,hold:true,httpCode:0,err:'held'})
  assert.ok((await run()).fallback)
  assert.deepEqual(calls,['official','local'])
  recovery.window.reset()
  const pinned={...job,source:'official',importId:'file'}
  assert.equal((await run(pinned)).waiting,'held')
  assert.deepEqual(calls,['official','local','official'])
  assert.ok((await run(pinned)).waiting)
  assert.deepEqual(calls,['official','local','official'])
  assert.equal(job.attempts,0)
})
