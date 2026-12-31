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

function tinyReport(n) {
  const rows=Math.ceil(n/48000)
  const v=new Float32Array(18+63*rows)
  v.set([1,n,rows,Math.floor(n/48000)*48000,0,1,1,0,-1])
  v.set([-1,1,-1],15)
  for(let i=0;i<rows;i++) v[18+i*63+14]=0.6
  return v
}

test('Tiny 过滤要求完整复核，保留插话、本人、短片和外放，低分和没有命中时间的标签不显示',()=>{
  const offsets=[]
  let protect=false
  const {TinySound}=arkts('core/TinySound',['TinySound'],{
    tinyInfer:(_,pcm,whole)=>{
      offsets.push(pcm.byteOffset/4)
      const v=tinyReport(pcm.length)
      if (protect) v[17]=0
      if (!whole) { v[9]=4; v[20]=0.08; v[19]=0.9 }
      return v
    }
  })
  const t=new TinySound()
  t.session={}
  const {EnvSoundRules:r}=arkts('core/EnvSoundRules',['EnvSoundRules'])
  const settings={...r.defaultSettings(),enabled:true,media:'SkipTranscribe'}
  const scene=t.analyze(new Float32Array(288001),true).scene
  assert.deepEqual(offsets,[0,1])
  assert.equal(r.decide({},settings,false,{},scene).skip,true)
  assert.equal(r.decide({},settings,true,{},scene).skip,false)
  assert.equal(r.decide({},settings,false,{},scene,false).skip,false)
  settings.media='NoDigest'
  assert.equal(r.decide({},settings,false,{},scene).hold,true)
  assert.equal(r.decide({},settings,false,{},scene,false).hold,false)
  assert.equal(t.analyze(new Float32Array(160000),true).scene.confirmed,false)
  protect=true
  assert.equal(t.analyze(new Float32Array(288000),true).scene.confirmed,false)
  const gaps=t.analyze(new Float32Array(32000),false)
  assert.equal(gaps.hits.length,0)
  settings.media='Keep'
  const decision=r.decide({},settings,false,{Cat:1},scene)
  assert.deepEqual([decision.verdict,decision.skip,decision.hold],['Keep',false,false])
  assert.deepEqual([...decision.tags],[])
  const timed={...scene,fromMs:100,toMs:600}
  assert.equal(r.decide({},settings,false,{Cat:0.89},timed).tags.length,0)
  assert.deepEqual([...r.decide({},settings,false,{Cat:Math.fround(0.90)},timed).tags],['Pet'])
  assert.deepEqual([...decision.sounds],[])
})

test('Tiny 原生结果截断时释放会话，不用残缺证据过滤也不重复加载',()=>{
  let closed=0
  const {TinySound}=arkts('core/TinySound',['TinySound'],{
    tinyInfer:()=>new Float32Array(10),tinyClose:()=>closed++
  })
  const t=new TinySound()
  t.session={}
  assert.equal(t.analyze(new Float32Array(32000),true),undefined)
  assert.equal(t.open({}),false)
  assert.equal(closed,1)
})

test('环境音索引兼容跨天、相同起点、乱序补录、同段纠错与外放放行',()=>{
  const {EnvSound:e}=arkts('core/EnvSound',['EnvSound'],{
    EnvSoundRules:{defaultSettings:()=>({})},hilog:{info(){}},ENV_VERDICT_KEEP:'Keep'
  })
  const ctx={}
  e.ctx=ctx
  e.inited=e.rowsLoaded=true
  const start=new Date(2026,11,30).getTime()
  const add=(id,a,b,hold=false)=>e.insertRow({segmentId:id,startAt:start+a,endAt:start+b,hold,verdict:'Media'})
  add('b',1,3)
  add('z',10,20)
  add('a',-1,8)
  add('a',1,15,true)
  add('next',86400000,86400001)
  assert.equal(e.firstRowEndingAfter(start+8),2)
  assert.equal(e.findRow(ctx,'a').startAt,start-1)
  assert.deepEqual(Array.from(e.flagged(ctx,'2026-12-30'),x=>x.row.segmentId),['b','a','z'])
  const rows=[{id:'a#1'},{id:'a#2',importId:'x'},{id:'a#3',playbackDigest:2},{id:'z'}]
  assert.deepEqual(Array.from(e.filterForDigest(ctx,rows)),rows.slice(1))
  e.rows[2].reportedWrong=true
  e.rebuildRowIndex()
  assert.deepEqual(Array.from(e.filterForDigest(ctx,rows)),rows)
  assert.deepEqual(Array.from(e.rowMaxEnd,x=>x-start),[8,8,15,20,86400001])
})

test('普通录音不读声纹库，连续间隙分析复用检测器，空闲后释放',()=>{
  const rules=arkts('core/EnvSoundRules',['EnvSoundRules','ENV_RATE','ENV_VERDICT_KEEP','ENV_MEDIA_KEEP'])
  let reads=0, created=0, released=0, timer, result
  const wave={sampleRate:16000,samples:new Float32Array(64000).fill(0.06)}
  const port={postMessage(msg){result=msg.result}}
  const {onAnalyze}=arkts('workers/EnvSoundWorker',['onAnalyze'],{
    ...arkts('core/TinyAudibility',['selectAudible']),
    ...rules,worker:{workerPort:port},hilog:{info(){}},readWaveFromBinary:()=>wave,
    fileIo:{OpenMode:{READ_ONLY:0},openSync:()=>({fd:1}),statSync:()=>({size:44}),
      readSync:()=>44,closeSync(){},accessSync(){reads++;return false}},
    TinySound:class extends arkts('core/TinySound',['TinySound'],{
      tinyOpen:()=>({}),tinyInfer:(_,pcm)=>{
        const v=tinyReport(pcm.length)
        v[6]=0; v[9]=4; v[20]=0.98
        return v
      }
    }).TinySound {open(){this.session={};return true}},
    VadNative:class {
      constructor(){created++}
      speechRanges(){return [0,8000]}
      release(){released++}
    },
    setTimeout(fn){timer=fn;return 1},clearTimeout(){timer=undefined}
  })
  onAnalyze({context:{},needGaps:false})
  assert.deepEqual([result.ok,reads,created,result.durationMs],[true,0,0,4000])
  for(let i=0;i<2;i++) {
    onAnalyze({context:{},needGaps:true})
    assert.equal(result.evidence.gapFailed,false)
    assert.ok(result.evidence.usedGapSamples>=32000)
    const {tiny,gaps}=result.evidence
    assert.deepEqual([tiny.version,tiny.fromMs,tiny.toMs],[2,600,1100])
    assert.deepEqual({...gaps},{Cat:Math.fround(0.98)})
  }
  assert.deepEqual([created,released,reads],[1,0,0])
  timer()
  assert.equal(released,1)
})

test('两个环境音请求按各自编号接收采样，迟到的响应不串段',async()=>{
  const requests=[]
  const {EnvSound:e}=arkts('core/EnvSound',['EnvSound'],{EnvSoundRules:{defaultSettings:()=>({})}})
  e.ensureWorker=()=>({postMessage:msg=>requests.push(msg)})
  const a=e.analyzeWav({},'a.wav',true), b=e.analyzeWav({},'b.wav',false)
  assert.deepEqual(requests.map(m=>m.reuseAudio),[true,false])
  const reply=(id,path)=>e.onWorkerMessage({msgType:'analyze-done',id,result:{clip:{path}}})
  reply(requests[1].id,'b.wav')
  reply(requests[1].id,'stale.wav')
  reply(requests[0].id,'a.wav')
  assert.deepEqual([(await a).clip.path,(await b).clip.path],['a.wav','b.wav'])
  assert.equal(e.analyzeWait.size,0)
})
