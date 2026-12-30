import {test} from 'node:test'
import assert from 'node:assert/strict'
import {arkts} from './arkts.mjs'

function source(seconds,rate=16000,channels=1) {
  const frames=seconds*rate
  const bytes=Buffer.alloc(54+frames*channels*2)
  bytes.write('RIFF');bytes.writeUInt32LE(bytes.length-8,4);bytes.write('WAVEJUNK',8)
  bytes.writeUInt32LE(1,16);bytes.write('fmt ',22);bytes.writeUInt32LE(16,26);bytes.writeUInt16LE(1,30)
  bytes.writeUInt16LE(channels,32);bytes.writeUInt32LE(rate,34);bytes.writeUInt16LE(16,44)
  bytes.write('data',46);bytes.writeUInt32LE(bytes.length-54,50)
  for(let i=0;i<frames*channels;i++) bytes.writeInt16LE((i*4253)%65536-32768,54+i*2)
  let pos=0
  const stats={max:0,closes:0,short:false}
  const fileIo={openSync:()=>({fd:3}),OpenMode:{READ_ONLY:1},statSync:()=>({size:bytes.length}),
    WhenceType:{SEEK_SET:0},lseek:(_,n)=>pos=n,closeSync(){stats.closes++},
    readSync(_,buf,{length}) {
      stats.max=Math.max(stats.max,buf.byteLength)
      new Uint8Array(buf).set(bytes.subarray(pos,pos+length));pos+=length
      return length-(stats.short?1:0)
    }}
  const {WavWindow}=arkts('core/WavWindow',['WavWindow'],{fileIo})
  function mono(i) {
    const offset=54+i*channels*2
    return (bytes.readInt16LE(offset)+(channels===2?bytes.readInt16LE(offset+2):0))/(channels*32768)
  }
  const expected=i=>{
    const p=i*(rate/16000),a=Math.floor(p),b=Math.min(frames-1,a+1)
    return Math.fround(mono(a)+(mono(b)-mono(a))*(p-a))
  }
  return {WavWindow,expected,stats}
}

test('五分钟输入复用短窗，整段逐样本一致，后端切换可从任意原始位置回读',()=>{
  const {WavWindow,expected,stats}=source(300)
  const w=new WavWindow('audio')
  assert.equal(w.length,4800000)
  const max=23500*16
  const first=w.read(0,max)
  for(let i=0;i<w.length;i+=max) {
    const window=w.read(i,Math.min(i+max,w.length))
    assert.equal(window.buffer,first.buffer)
    for(let k=0;k<window.length;k++) if(window[k]!==expected(i+k))assert.fail('sample '+(i+k))
  }
  const cpu=w.read(151555,151555+28*16000,true)
  assert.equal(cpu[0],expected(151555))
  assert.equal(cpu.at(-1),expected(151555+cpu.length-1))
  assert.notEqual(cpu.buffer,first.buffer)
  assert.equal(stats.max,65536)
  assert.equal(first.buffer.byteLength,max*4)
  w.close()
  assert.equal(stats.closes,1)
})

test('双声道、非整数重采样相位与重叠区一致，短读报错并关闭',()=>{
  const {WavWindow,expected,stats}=source(52,44100,2)
  const w=new WavWindow('audio')
  for(const start of [16380,790329,15831]) {
    const part=w.read(start,start+32000)
    for(let j=0;j<part.length;j++)if(part[j]!==expected(start+j))assert.fail('phase '+(start+j))
  }
  w.close()
  stats.short=true
  assert.throws(()=>new WavWindow('audio'),/读取不完整/)
  assert.equal(stats.closes,2)
})

test('短录音在环境音与本地转写之间直接移交，文件变化、长录音和多声道回到文件',()=>{
  const {WavWindow,expected,stats}=source(4)
  const clip=WavWindow.shortClip('audio')
  const received=structuredClone(clip,{transfer:[clip.pcm]})
  assert.equal(clip.pcm.byteLength,0)
  const reused=new WavWindow('audio',received)
  assert.equal(reused.durMs,4000)
  assert.equal(reused.speakerBuffer(),received.pcm)
  assert.equal(reused.read(700,16200)[235],expected(935))
  reused.close()
  assert.equal(stats.closes,1)
  for(const bad of [clip,{...received,path:'other'},{...received,stamp:'stale'}]){
    const fresh=new WavWindow('audio',bad)
    assert.notEqual(fresh.speakerBuffer(),received.pcm)
    fresh.close()
  }
  assert.equal(stats.closes,4)
  assert.equal(source(31).WavWindow.shortClip('audio'),undefined)
  assert.equal(source(3,16000,2).WavWindow.shortClip('audio'),undefined)
})
