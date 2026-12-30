import test from 'node:test'
import assert from 'node:assert/strict'
import {arkts} from './arkts.mjs'

test('间隙两端裁边后至少两秒才可能需要第二次推理',()=>{
  const {EnvSoundRules:r}=arkts('core/EnvSoundRules',['EnvSoundRules'])
  for (const n of [32000,35199,35200]) {
    const all=r.extractGapPcm(new Float32Array(n),[[0,n-1]])
    assert.equal(r.canAnalyzeGap(n),all.pcm.length>=32000)
  }
})

test('连续近静音才允许减频，间断、尖峰、微弱变化和活跃事件立即恢复',()=>{
  const {QuietGate}=arkts('core/QuietGate',['QuietGate'])
  for (const [gap,db,above,peak,protect] of [[3000,-90,-1,0,false],[2000,-88,-1,0.00001,false],
    [2000,-75,1,0,false],[2000,-80,-1,0,true],[2000,-60,-1,0,false]]) {
    const gate=new QuietGate()
    const quiet = at=>gate.needsInference(at,-80,-1,0,false)
    assert.deepEqual([0,2000,4000,6000,8000].map(quiet),[true,true,false,false,true])
    assert.equal(gate.needsInference(8000+gap,db,above,peak,protect),true)
    assert.equal(quiet(10000+gap),true)
    gate.reset()
    assert.equal(gate.skipped,0)
  }
})

test('单句的整段声纹只入档一次，共享音频不重读文件，分组仍区分多人',async()=>{
  const {Diarize}=arkts('core/Diarize',['Diarize'])
  const port={postMessage(){}}
  let reads=0, assigns=0, groups=0
  const pcm=new Float32Array(64000)
  const {analyze}=arkts('workers/SpeakerWorker',['analyze'],{
    worker:{workerPort:port},hilog:{info(){}},
    Voiceprint:{load:()=>true,readWav(){reads++;return pcm},embedUnit:a=>[a.length],
      embedRanges(){groups++;return [1]}},
    SpeakerProfile:{load(){},reloadIfChanged(){},save(){},assign:()=>({name:'',id:String(++assigns),score:1})},
    Diarize:{load:()=>true,layout:Diarize.layout,turnsAsync:async()=>[
      {start:0,end:32000,speaker:0},{start:32000,end:64000,speaker:1}]}
  })
  port.onmessage({data:{msgType:'init',context:{}}})
  const a=await analyze({starts:[0],ends:[2],audio:pcm.buffer})
  assert.equal(a.ok,true)
  assert.deepEqual([reads,assigns,groups,a.overlap[0]],[0,1,0,true])
  const b=await analyze({starts:[0,2],ends:[2,4]})
  assert.deepEqual([reads,assigns,groups,b.ok],[1,3,2,true])
  assert.notEqual(b.profile[0],b.profile[1])
})
