import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID, createHash } from 'node:crypto'
import fs from 'node:fs'
import { arkts } from './arkts.mjs'
import { io, work } from './backup_host.mjs'
import { device, discovery, driver, MockLink } from './card_host.mjs'

function environment(t){
  const ctx={filesDir:work(t),getApplicationContext(){return this}}
  const d={name:'D3200',kind:discovery.BEAN,handle:'one',identity:'stable',ready:true,rssi:-40}
  const runtime={now:1e9,source:'local',ready:true,ask:[],open:[],auth:[],copied:[],devices:[d],cancel:false,
    files:[{name:'one',revision:'1',format:'wav',size:9},{name:'two',revision:'2',format:'wav',size:9}]}
  const vault=new Map(),confirmed=new Set()
  const h={ctx,...discovery,...driver,util:{generateRandomUUID:randomUUID},fileIo:{...io,fsyncSync:fs.fsyncSync},
    hilog:{info(){}},AppStorage:{setOrCreate(){}},
    DeviceVault:{
      get:(_,k)=>vault.get(k),
      put:(_,v)=>{const id=randomUUID();vault.set(id,v);return id},
      release:k=>vault.delete(k)
    },
    textHash:s=>createHash('sha256').update(s).digest('hex'),
    AsrRouter:{current:()=>runtime.source,ready:()=>runtime.ready},CloudAsr:{endpoint:'https://example.invalid/a'},
    ensureBluetooth:async ask=>{runtime.ask.push(ask);if(runtime.denied)throw Error('card_permission')},
    Date:{now:()=>runtime.now},
    CardScanner:class {
      async search(ms,found){runtime.devices.forEach(ad=>found(ad,runtime.devices))}
      async resolve(item){return runtime.devices[0]}
      stop(){}
    },
    RecorderGatt:class extends MockLink {
      constructor(peer){super();this.peer=peer}
      async open(){runtime.open.push(this.peer.handle)}
    },
    transferKey:(id,file)=>id+'/'+file.name+'/'+file.revision,
    receipt:(ctx,key)=>confirmed.has(key),
    CardSync:class {
      async start(ctx,item,driver,file,source,fn){
        const key=h.transferKey(item.id,file)
        if(confirmed.has(key))return {duplicate:true,confirmed:true}
        if(runtime.during)await runtime.during()
        if(this.cancelled)throw Error('card_cancelled')
        fn(file.size)
        runtime.copied.push([source,file.name])
        confirmed.add(key)
        return {duplicate:false,confirmed:true}
      }
      cancel(){this.cancelled=true}
    }
  }
  class Driver {
    constructor(link,saved){this.link=link;this.saved=saved;this.status=driver.blankStatus()}
    async open(){
      if(this.link.peer.kind===discovery.TAG){
        if(!this.saved.read()){
          if(!this.saved.allow)throw Error('card_pair')
          this.saved.prompt()
          this.saved.save('sample')
        }
      } else {
        runtime.auth.push(this.saved)
        this.status.serial='synthetic'
        if(runtime.badSerial)throw Error('card_identity')
      }
    }
    async unpair(){runtime.unpaired=true}
    async refresh(){this.status.percent=72}
    async files(){return runtime.files}
    async close(){this.link.close()}
  }
  Object.assign(h,{BeanDriver:Driver,SoniDriver:Driver,TagDriver:Driver})
  Object.assign(h,arkts('core/AtomicFile',['AtomicFile'],h))
  Object.assign(h,device('RecorderBook','RecorderBook cardDirectory prunePartials',h))
  Object.assign(h,device('RecorderHub','RecorderHub',h))
  const reset=()=>{h.RecorderHub.current=undefined;return h.RecorderHub.use(ctx)}
  const hub=reset()
  const tick=()=>runtime.now+=60000
  return {hub,d,tick,reset,runtime,ctx,vault,h}
}

test('无绑定不请求权限，不创建设备目录，手动发现后才连接，不默认补传',async t=>{
  const {hub,runtime,ctx,tick}=environment(t)
  await hub.foreground()
  assert.deepEqual(runtime.ask,[])
  assert.equal(fs.existsSync(ctx.filesDir+'/device-private'),false)
  await hub.scan()
  assert.equal(hub.view.nearby.length,1)
  await hub.pair(hub.view.nearby[0])
  assert.ok(hub.view.connected,hub.view.error)
  assert.equal(hub.view.nearby.length,0)
  await hub.refresh()
  assert.equal(hub.view.info.percent,72)
  tick()
  await hub.foreground()
  assert.deepEqual(runtime.ask,[true,true])
  assert.deepEqual(runtime.copied,[])
  await hub.list()
  await hub.sync('local',hub.view.recordings[1].audio)
  assert.deepEqual(runtime.copied,[['local','two']])
  await hub.sync('local')
  assert.equal(hub.view.copied,1)
  await hub.sync('local')
  assert.equal(hub.view.note,'current')
})

test('已授权前台同步不弹权限、限频、释放临时连接，主动断开后本次会话不再自动连',async t=>{
  const {hub,d,reset,tick,runtime}=environment(t)
  await hub.pair(d)
  const id=hub.view.connected
  hub.automatic(id,'local')
  await hub.disconnect()
  await hub.foreground()
  assert.deepEqual(runtime.copied,[])
  const fresh=reset()
  runtime.denied=true
  await fresh.foreground()
  assert.equal(fresh.view.error,'')
  assert.deepEqual(runtime.ask,[true,false])
  runtime.denied=false
  await fresh.foreground()
  assert.equal(runtime.open.length,1)
  tick()
  await fresh.foreground()
  assert.deepEqual(runtime.ask,[true,false,false])
  assert.equal(fresh.view.connected,'')
  assert.equal(runtime.copied.length,2)
  fresh.automatic(id,'')
  tick()
  await fresh.foreground()
  assert.equal(runtime.ask.length,3)
})

test('自定义端点、服务、可用性变更时自动补传暂停，重新确认才恢复',async t=>{
  const {hub,d,tick,runtime,h,ctx}=environment(t)
  await hub.pair(d)
  runtime.source='custom'
  hub.automatic(hub.view.connected,'custom')
  assert.equal(hub.authorized(hub.view.remembered[0]),true)
  assert.ok(!fs.readFileSync(ctx.filesDir+'/device-private/recorders/paired.json','utf8').includes('example.invalid'))
  runtime.source='doubao'
  await hub.foreground()
  tick()
  runtime.source='custom'
  runtime.ready=false
  await hub.foreground()
  tick()
  runtime.ready=true
  h.CloudAsr.endpoint='https://example.invalid/b'
  await hub.foreground()
  assert.equal(runtime.copied.length,0)
  assert.equal(hub.authorized(hub.view.remembered[0]),false)
  await hub.sync('local')
  assert.equal(hub.view.error,'card_source')
  hub.automatic(hub.view.connected,'custom')
  tick()
  await hub.foreground()
  assert.equal(runtime.copied.length,2)
})

test('D3200 重新解析广播后仍核对已配对序列号，身份不符不覆盖旧路由',async t=>{
  const {hub,d,runtime}=environment(t)
  await hub.pair(d)
  const id=hub.view.connected
  await hub.disconnect()
  runtime.devices=[{...d,handle:'two'}]
  runtime.badSerial=true
  await hub.connect(id)
  assert.equal(hub.view.connected,'')
  assert.equal(hub.view.error,'card_identity')
  assert.equal(hub.view.remembered[0].handle,'one')
  runtime.badSerial=false
  await hub.connect(id)
  assert.equal(hub.view.connected,id)
  assert.equal(hub.view.remembered[0].handle,'two')
  assert.deepEqual(runtime.auth,['','synthetic','synthetic'])
  await hub.forget(id)
  assert.equal(hub.view.remembered.length,0)
})

test('DayoTag 绑定资料只放设备保险库，离线不能假解绑',async t=>{
  const {hub,runtime,ctx,vault}=environment(t)
  runtime.devices=[{name:'DayoTag',kind:discovery.TAG,handle:'tag',identity:'',ready:true,rssi:-42}]
  await hub.pair(runtime.devices[0])
  assert.equal(vault.size,1)
  assert.ok(!fs.readFileSync(ctx.filesDir+'/device-private/recorders/paired.json','utf8').includes('sample'))
  const id=hub.view.connected
  await hub.disconnect()
  await hub.forget(id)
  assert.equal(hub.view.error,'card_pair')
  assert.equal(vault.size,1)
  await hub.connect(id)
  await hub.forget(id)
  assert.equal(runtime.unpaired,true)
  assert.equal(vault.size,0)
})

test('取消和断连不再处理下一条，损坏的设备记录不会触发蓝牙或被覆盖',async t=>{
  const {hub,d,runtime,ctx,reset}=environment(t)
  await hub.pair(d)
  runtime.during=()=>hub.cancel()
  await hub.sync('local')
  assert.equal(hub.view.note,'cancelled')
  assert.equal(runtime.copied.length,0)
  runtime.during=()=>hub.driver.link.close()
  await hub.sync('local')
  assert.equal(hub.view.error,'card_disconnected')
  assert.equal(runtime.copied.length,1)
  const path=ctx.filesDir+'/device-private/recorders/paired.json'
  fs.writeFileSync(path,'broken')
  const blocked=reset()
  await blocked.scan()
  await blocked.foreground()
  assert.equal(blocked.view.readOnly,true)
  assert.deepEqual(runtime.ask,[true])
  assert.equal(fs.readFileSync(path,'utf8'),'broken')
})
