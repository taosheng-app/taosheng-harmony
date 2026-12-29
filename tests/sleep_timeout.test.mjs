import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

test('18 小时超长保护通知页面收尾，过期计时器不会停掉下一晚',async()=>{
  const timers=[]
  class Recorder {}
  class ThreadWorker {
    postMessage(msg) {
      if (msg.msgType==='init') this.onmessage({data:{msgType:'ready',ok:true,err:'',loadMs:0}})
    }
  }
  const {SleepTracker, MAX_NIGHT_MS} = arkts('core/SleepTracker',['SleepTracker','MAX_NIGHT_MS'],{
    hilog:{info(){}}, Recorder, worker:{ThreadWorker}, setInterval:()=>1, clearTimeout(){},
    setTimeout:(fn,ms)=>timers.push({fn,ms}), Access:{canUse:()=>true}, Feature:{Sleep:1},
    SleepStore:{dir:()=>'/virtual',save(){},debug(){}},Settings:{effectiveSnoreVeto:()=>false},
    NightEnv:{reset(){}}, fileIo:{accessSync:()=>true}
  })
  const tracker=new SleepTracker()
  let stops=0
  tracker.onTimeout=()=>{ stops++ }
  assert.ok(await tracker.start({filesDir:'mock'},()=>{},false,{isRunning:()=>true,addSink(){}}))
  const timer=timers.at(-1)
  assert.equal(timer.ms,18*3600000)
  assert.equal(timer.ms,MAX_NIGHT_MS)
  timer.fn()
  assert.equal(stops,1)
  tracker.session.id='another-night'
  timer.fn()
  assert.equal(stops,1)
})
