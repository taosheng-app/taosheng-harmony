import test from 'node:test'
import assert from 'node:assert/strict'
import { crc32 as checksum } from 'node:zlib'
import { spawnSync } from 'node:child_process'
import { device,transport } from './card_host.mjs'

const {validOpus20}=device('BeanProtocol','validOpus20',transport)
const {OpusPages,crc32}=device('PacketAudio','OpusPages crc32',{...transport,validOpus20})
const timeline=device('Timeline','mergeCoverage missingSamples placeSamples wavSlice')
const json=v=>JSON.parse(JSON.stringify(v))

test('已处理范围按采样点做并集，切分后不重叠、不漏尾',()=>{
  const done=timeline.mergeCoverage([{from:30,to:90},{from:20,to:45},{from:110,to:135}])
  assert.deepEqual(json(timeline.missingSamples(10,150,done)),[
    {sample:0,count:10,time:10},{sample:80,count:20,time:90},{sample:125,count:25,time:135}])
  assert.equal(timeline.missingSamples(30,30,done).length,0)
  assert.equal(timeline.missingSamples(30,30,[])[0].count,30)
  assert.throws(()=>timeline.mergeCoverage([{from:30,to:20}]))
})

test('恢复 DayoTag 中间静音时按原始采样拆分，每一段都是独立 WAV',()=>{
  const slices=timeline.placeSamples(8000,16000,[{at:0,duration:1000},{at:12000,duration:1000}])
  assert.deepEqual(json(slices),[{sample:0,count:8000,time:8000},{sample:8000,count:8000,time:192000}])
  const data=Buffer.alloc(32044)
  data.write('RIFF');data.write('WAVE',8);data.write('data',36);data.writeUInt32LE(32000,40)
  data.writeUInt16LE(1,20);data.writeUInt16LE(1,22);data.writeUInt32LE(16000,24);data.writeUInt16LE(16,34)
  for(let i=0;i<16000;i++)data.writeUInt16LE(i,44+2*i)
  const files=slices.map(s=>Buffer.from(timeline.wavSlice(data,s)))
  assert.equal(files[1].readUInt32LE(40),16000)
  assert.deepEqual(Buffer.concat(files.map(b=>b.slice(44))),data.slice(44))
})

test('分段传输的 CRC32 和整份文件一致',()=>{
  const data=Buffer.from('123456789')
  assert.equal(crc32(data),0xcbf43926)
  assert.equal(crc32(data.slice(3),crc32(data.slice(0,3))),checksum(data))
})

const ff=spawnSync('ffmpeg',['-version']).status===0
for (const width of [40,160]) test('原生 '+width+' 字节 Opus 包封装后可完整解码',{skip:!ff},()=>{
  const ffmpeg=(params,data)=> {
    const run=spawnSync('ffmpeg',['-hide_banner','-loglevel','error',...params],{input:data})
    assert.equal(run.status,0,run.stderr.toString())
    return run.stdout
  }
  const stream=ffmpeg(['-f','lavfi','-i','sine=frequency=347:sample_rate=16000:duration=2.5','-ac','1',
    '-c:a','libopus','-b:a',String(width*400),'-vbr','off','-frame_duration','20','-f','ogg','pipe:1'])
  let pos=0
  const packets=[]
  while(pos<stream.length){
    const count=stream[pos+26]
    let data=pos+27+count
    for(let i=0;i<count;i++){
      const size=stream[pos+27+i]
      if(size===width) packets.push(stream.subarray(data,data+size))
      data+=size
    }
    pos=data
  }
  assert.ok(packets.length>=125)
  const mux=new OpusPages(width)
  const pages=[]
  for(let i=0;i<packets.length;i+=50){
    const block=Buffer.concat(packets.slice(i,i+50))
    pages.push(...mux.encode(block,i+50>=packets.length))
  }
  const decoded=ffmpeg(['-f','ogg','-i','pipe:0','-ar','16000','-ac','1','-f','s16le','pipe:1'],Buffer.concat(pages))
  assert.equal(decoded.length,640*packets.length)
  assert.ok(decoded.some(x=>x!==0))
})
