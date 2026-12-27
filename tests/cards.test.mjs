import test from 'node:test'
import assert from 'node:assert/strict'
import { discovery, sc, transport, SoniDriver, SoniLink, sink } from './card_host.mjs'
const { BEAN_SERVICE,SONI_SERVICE,TAG_SERVICE,Discovery,recognize,RouteLookup,sameRecorder }=discovery
const bean = (handle,last=1,ready=true)=>({handle,name:'same',rssi:-50,ready,services:[BEAN_SERVICE],
  vendors:new Map([[0x0102,new Uint8Array([3,4,5,last])]])})

test('D3200 新地址不重复配对，同名不同身份不重连，旧地址冲突禁止回退',()=>{
  const list=new Discovery()
  const a=list.update(bean('a')), b=list.update(bean('b'))
  assert.equal(a.identity,'02:01:03:04:05:01')
  assert.equal(list.list().length,1)
  assert.equal(list.list()[0].handle,'b')
  assert.equal(sameRecorder(a,b),true)
  const route=new RouteLookup(a)
  assert.equal(route.match(recognize(bean('b',2))),false)
  assert.equal(route.match(recognize(bean('a',2))),false)
  assert.throws(()=>route.fallback(),/identity/)
  assert.equal(route.match(b),true)
  const delayed=new RouteLookup(a)
  assert.equal(delayed.match(recognize(bean('b',1,false))),false)
  assert.throws(()=>delayed.fallback(),/disconnected/)
  assert.equal(delayed.match(recognize(bean('b',1,true))),true)
  assert.equal(new RouteLookup({...a,identity:''}).fallback(),'a')
})

test('DayoTag 服务和设备名都要匹配，分开发出的扫描响应只合并同一设备',()=>{
  const tracker=new Discovery()
  const ad={...bean('a'),services:[TAG_SERVICE],name:''}
  assert.equal(tracker.update(ad),undefined)
  assert.equal(tracker.update({...ad,handle:'b',services:[],name:'Micband-AB12'}),undefined)
  assert.equal(tracker.update({...ad,services:[],name:'Micband-AB12'}).name,'DayoTag AB12')
  assert.equal(recognize({...ad,name:'other'}),undefined)
  assert.equal(recognize({...ad,services:[SONI_SERVICE],name:'CB08'}).kind,'sonicloud')
  assert.equal(recognize({...ad,services:[],name:'CB08'}),undefined)
})

test('通知超时和断连可退出，积压超限拒绝交付残缺数据',async()=>{
  const mailbox=new transport.Mailbox(1)
  await assert.rejects(mailbox.receive(1),/timeout/)
  mailbox.push(123)
  assert.equal(await mailbox.receive(1),123)
  const wait=mailbox.receive(10000)
  mailbox.close()
  await assert.rejects(wait,/disconnected/)
  const full=new transport.Mailbox(1)
  full.push(1); full.push(2)
  await assert.rejects(full.receive(10),/overflow/)
})

test('声云协议与安卓参考向量逐字节匹配，能从坏帧、分帧和粘包中恢复',()=>{
  const packet=sc.scFrame(3,2,2,sc.scDownload('note20260710-162938.wav',0))
  assert.equal(Buffer.from(packet).toString('hex'),'5a039e201e000202000000006e6f746532303236303731302d3136323933382e77617600')
  const parser=new sc.SoniParser()
  const bad=sc.scFrame(2,0,4,[33]);bad[8]=77
  const bytes=Buffer.concat([Buffer.from([1,0x5a]),sc.scFrame(1,0,4,[50]),bad,sc.scFrame(3,3),sc.scFrame(4,0,4,[52])])
  const rows=[...parser.feed(bytes.subarray(0,5)),...parser.feed(bytes.subarray(5))]
  assert.deepEqual(rows.map(x=>x.body[0]),[50,52])
  const varlen=Buffer.concat([Buffer.from([0,0,0,1,0,0,0,4,0,0,31,64]),Buffer.from('old.')])
  assert.equal(sc.scEntries(varlen)[0].name,'old')
})

test('不试读正在写的文件，状态不明时也不碰刚录的或时间无效的文件',()=>{
  const now=new Date(2026,7,30,12,3,0).getTime()
  const data=['note20260830-120000','note20260830-120130','REC1'].map(name=>({name,seconds:4,size:8000}))
  assert.equal(sc.scFinished(data,'recording','',now).length,1)
  assert.equal(sc.scFinished(data,'paused',data[1].name,now).length,2)
  assert.equal(sc.scFinished(data,'stopped','',now).length,3)
  assert.equal(sc.scStart('note20260230-120000',now),0)
})

for (const format of ['opus','wav']) test('声云 '+format+' 缺包重取，续传后每个字节一致且不发录音控制',async()=>{
  const link=new SoniLink(format)
  const driver=new SoniDriver(link)
  await driver.open()
  assert.equal(driver.status.percent,82)
  assert.equal(driver.status.total,524288)
  const files=await driver.files()
  assert.equal(files.length,1)
  assert.equal(files[0].format,format==='opus'?'opus40':'wav')
  const out=sink(link.file.subarray(0,800))
  await driver.pull(files[0],out)
  assert.deepEqual(Buffer.concat(out.data),link.file)
  assert.deepEqual(link.offsets,format==='opus'?[0,800,4800]:[0,0,0])
  assert.equal(link.commands.some(c=>c.startsWith('1/')),false)
  assert.ok(link.acks.length>20)
  await driver.close()
})

test('下载前再次查询录音状态，已重新开始录音的文件不得传输',async()=>{
  const link=new SoniLink()
  const driver=new SoniDriver(link)
  await driver.open()
  const file=(await driver.files())[0]
  link.state=1
  link.recording=link.name+'.opus'
  await assert.rejects(driver.pull(file,sink()),/writing/)
  assert.equal(link.offsets.length,1)
  await driver.close()
})
