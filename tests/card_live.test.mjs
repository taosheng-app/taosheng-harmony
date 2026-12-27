import {test} from 'node:test'
import assert from 'node:assert/strict'
import {arkts} from './arkts.mjs'
import {device, discovery, sc, transport, SoniDriver, SoniLink} from './card_host.mjs'

function streamType(runtime){
  return device('LiveStream','LiveStream',{
    ...discovery,...sc,...transport,
    liveKey:(row,name)=>row.id+'/'+name,
    setInterval:fn=>{runtime.tick=fn;return 1},
    clearInterval:()=>{runtime.tick=undefined},
    Date:{now:()=>runtime.now},
    newRecorderDecoder:()=>{
      ++runtime.decoders
      return packet=>{
        if(!packet){++runtime.closed;return}
        const x=new Uint8Array(packet)
        if(x[0]===255)throw Error('card_decode')
        return new Float32Array(320).fill(x[0]/256)
      }
    }
  }).LiveStream
}

function fixtures() {
  const runtime={now:new Date(2026,0,10,13,24,35).getTime(),decoders:0,closed:0}
  const states=[],holds=[],chunks=[]
  let off=0
  const input={cardSamples:(samples,origin)=>{
    assert.equal(samples.length,320)
    chunks.push({...origin})
    return true
  },cardEnded:()=>off++}
  const hooks={state:state=>states.push(state),hold:value=>holds.push(value)}
  return {runtime,states,holds,chunks,input,hooks,off:()=>off,Live:streamType(runtime)}
}

async function soni(state=2,held=false,canStart=()=>true) {
  const f=fixtures()
  class Link extends SoniLink {
    async write(uuid,b,response){
      if(b.length!==7 && b[6]===sc.SC_AUDIO) {
        this.commands.push('1/'+b[7])
        return
      }
      return super.write(uuid,b,response)
    }
  }
  const link=new Link()
  link.state=state
  const driver=new SoniDriver(link)
  await driver.open()
  const live=new f.Live({kind:discovery.SONI,id:'sc',held},driver,f.input,f.hooks)
  await live.start(canStart)
  const controls=()=>link.commands.filter(x=>x.startsWith('1/'))
  const file=(name=link.name)=>{
    link.recording=name
    link.state=1
    link.say(sc.SC_AUDIO,0,Buffer.from(name))
  }
  const audio=(n=1,value=1)=>link.say(sc.SC_AUDIO,1,Buffer.alloc(40*n,value))
  return {...f,link,live,driver,file,audio,controls}
}

test('明确优先声云且设备空闲才发启动，收到第一段有效声音后才替换手机，收尾重验文件',async()=>{
  const f=await soni()
  assert.deepEqual(f.controls(),['1/0'])
  f.file()
  f.audio(2,0)
  assert.equal(f.states.at(-1),'waiting')
  f.audio(3)
  assert.equal(f.states.at(-1),'active')
  assert.deepEqual(f.chunks.map(c=>c.from),[640,960,1280])
  assert.ok(f.chunks.every(c=>c.key==='sc/'+f.link.name))
  await f.live.close()
  await f.live.close()
  assert.deepEqual(f.controls(),['1/0','1/2'])
  assert.equal(f.off(),1)
  assert.equal(f.runtime.tick,undefined)
  assert.equal(f.runtime.closed,f.runtime.decoders)
  f.audio()
  assert.equal(f.chunks.length,3)
})

test('已在录、用户暂停、状态未知、连接过程中改选手机、已按键停止均不请求启动',async()=>{
  for(const [state,held,canStart] of [[1,false],[3,false],[0,false],[2,false,()=>false],[2,true]]) {
    const f=await soni(state,held,canStart)
    assert.deepEqual(f.controls(),[])
    if(state===1){
      f.file()
      f.audio()
      assert.equal(f.chunks[0].key,'')
    }
    await f.live.close()
    assert.deepEqual(f.controls(),[])
  }
})

test('按键停止和暂停后丢弃迟到的音频，不自动复录，用户主动重开只监听',async()=>{
  for (const command of [3,5]) {
    const f=await soni()
    f.file()
    f.audio()
    f.live.button(command)
    f.audio()
    assert.equal(f.chunks.length,1)
    assert.equal(f.states.at(-1),'held')
    assert.deepEqual(f.holds,[true])
    f.live.button(1)
    f.audio()
    assert.deepEqual(f.holds,[true,false])
    assert.equal(f.chunks.at(-1).key,'')
    await f.live.close()
    assert.deepEqual(f.controls(),['1/0'])
  }
})

test('重连文件变化、文件轮转和状态不明都不发错误停止命令', async()=>{
  for(const event of ['other','rotate','unknown','disconnect','held']) {
    const f=await soni()
    f.file()
    f.audio()
    if(event==='other')f.link.recording='different'
    if(event==='rotate')f.file('other')
    if(event==='unknown')f.link.state=0
    if(event==='disconnect')f.link.close()
    if(event==='held')f.link.say(sc.SC_AUDIO,4,[1])
    await f.live.close()
    assert.deepEqual(f.controls(),['1/0'])
    assert.equal(f.off(),1)
    if(event!=='held')assert.ok(f.states.includes('unconfirmed'))
  }
})

test('时间过旧、音频先到、丢帧或断流后停止推算文件偏移，恢复后只监听',async()=>{
  for(const event of ['old','early','gap','stale','clock']) {
    const f=await soni()
    if(event==='early')f.audio()
    f.file(event==='old'?'note20260110-132422':undefined)
    f.audio()
    if(event==='gap')f.link.seq++
    if(event==='stale'||event==='clock') {
      f.runtime.now+=event==='clock'?-5000:2000
      f.runtime.tick()
      assert.equal(f.states.at(-1),'lost')
    }
    f.audio()
    assert.equal(f.states.at(-1),'active')
    assert.equal(f.chunks.at(-1).key,'',event)
    await f.live.close()
  }
})

test('六秒全零、异常长度、解码异常都释放手机输入，后到的 PCM 不冒充连续原声',async()=>{
  for(const event of ['zeros','bad','decode']) {
    const f=await soni()
    f.file()
    f.audio()
    if(event==='zeros')for(let i=0;i<30;i++)f.audio(10,0)
    if(event==='bad')f.link.say(sc.SC_AUDIO,1,[1])
    if(event==='decode')f.audio(1,255)
    assert.equal(f.states.at(-1),'lost',event)
    f.audio()
    assert.equal(f.chunks.at(-1).key,'')
    f.live.detach()
    f.audio()
    assert.equal(f.states.at(-1),'')
    await f.live.close()
  }
})

test('录音豆重连从前一秒取包，文件内按序号去重，传输期间可中断',async()=>{
  const f=fixtures()
  let resolve
  const driver={link:{connected:true},stream:()=>new Promise(r=>{resolve=r}),interruptStream:()=>resolve()}
  const live=new f.Live({kind:discovery.BEAN,id:'bean'},driver,f.input,f.hooks)
  await live.start(()=>true)
  for(const seq of [124,125,124,125,126])live.packet('f',seq,Buffer.alloc(160,1))
  live.packet('b',0,Buffer.alloc(160,1))
  assert.deepEqual(f.chunks.map(c=>c.from),[124*320,125*320,126*320,0])
  assert.equal(f.chunks[0].key,'bean/f')
  assert.equal(f.chunks[3].key,'bean/b')
  await live.close()
  assert.equal(f.runtime.decoders,f.runtime.closed)
  assert.equal(f.runtime.tick,undefined)
})

test('手机与录音卡始终只有一路输入送入采集，播放器暂停优先于设备状态',()=>{
  const jobs=[],emitted=[]
  let local=false
  const {Recorder}=arkts('core/Recorder',['Recorder'],{
    PlaybackStore:{localPlaying:()=>local},setTimeout:cb=>jobs.push(cb),hilog:{info(){}}
  })
  const r=new Recorder()
  r.running=true
  r.gate={accepting:true}
  r.addSink({onPcm:(samples,seq,time,card)=>emitted.push(card?.kind||'phone')})
  const phone=()=>r.handle(new Int16Array(320).buffer)
  const packet=()=>r.cardSamples(new Float32Array(320),{kind:'d3200'})
  phone()
  assert(packet())
  phone()
  r.gate.accepting=false
  assert(!packet())
  phone()
  r.gate.accepting=true
  r.cardEnded()
  local=true
  assert(!packet())
  local=false
  phone()
  while(jobs.length)jobs.shift()()
  assert.deepEqual(emitted,['phone','d3200','phone'])
})

test('设备核对期间按下暂停键优先于应用停止和恢复动作',async()=>{
  const f=await soni()
  f.file()
  f.audio()
  const current=f.driver.current.bind(f.driver)
  f.driver.current=async state=>{
    const name=await current(state)
    f.live.button(5)
    return name
  }
  await f.live.close()
  assert.deepEqual(f.controls(),['1/0'])
  assert.deepEqual(f.holds,[true])
  assert.equal(f.live.canResume(),false)
})
