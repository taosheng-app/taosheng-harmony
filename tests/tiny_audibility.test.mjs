import test from 'node:test'
import assert from 'node:assert/strict'
import {arkts} from './arkts.mjs'

const {selectAudible:select}=arkts('core/TinyAudibility',['selectAudible'])
const {EnvSoundRules:rules}=arkts('core/EnvSoundRules',['EnvSoundRules'])
const cry={key:'Baby cry, infant cry',score:0.97,start:0,end:48000}
function audio(level=1600,n=96000,ranges=[[0,n-1]]) {
  return rules.extractGapPcm(new Float32Array(n).fill(level/32768),ranges)
}

test('高分仍须清晰、同类且原声位置一致，短间隙不能拼成一次哭声',()=>{
  for(const level of [32,480]) assert.equal(select([cry],[cry],audio(level)),undefined)
  for(const raw of [{...cry,score:0.94},{...cry,key:'Cat'},{...cry,start:96000,end:144000}])
    assert.equal(select([raw],[cry],audio(1600,144000)),undefined)
  const chopped=audio(1600,96000,Array.from({length:8},(_,i)=>[12000*i,12000*i+7999]))
  assert.ok(chopped.pcm.length>=32000)
  assert.equal(select([cry],[cry],chopped),undefined)
  const quiet=audio(32)
  quiet.pcm.fill(600/32768,0,8000)
  const hit=select([{...cry,score:Math.fround(0.95)}],[cry],quiet)
  assert.deepEqual([hit.start,hit.end],[1600,9600])
  quiet.pcm.fill(0,3200,4800)
  assert.equal(select([cry],[cry],quiet),undefined)
})

test('持续声必须有独立相邻窗，允许一次短暂衰减，整段只取最可信的一处',()=>{
  for(const key of ['Water','Train','Vehicle','Traffic noise, roadway noise','Typing','Music']) {
    const a={...cry,key}, b={...a,start:48000,end:96000,score:0.85}
    const gaps=[a,{...cry,score:0.91}]
    assert.equal(select([a,a],gaps,audio()),undefined)
    const input=audio()
    input.pcm.fill(0,6400,8000)
    const hit=select([a,b,cry],gaps,input)
    assert.deepEqual([hit.key,hit.start,hit.end],[key,1600,17600])
  }
})

test('长录音只取三十秒间隙，尾窗时间还原到原录音',()=>{
  const x=audio(1600,16000*61)
  const last=x.slices.at(-1)
  assert.deepEqual([x.pcm.length,last.source],[30*16000,60*16000-1600])
  const raw={...cry,start:last.source,end:last.source+16000}
  const tail={...cry,start:last.offset,end:x.pcm.length}
  assert.equal(select([raw],[tail],x).start,last.source)
})
