import assert from 'node:assert/strict'
import test from 'node:test'
import { arkts } from './arkts.mjs'

const api = arkts('core/input/InputRules', ['rankInputs','chooseInput','editInput','readPlan','defaultPlan','deviceKey'])
const { rankInputs, chooseInput, editInput, readPlan, defaultPlan } = api
const port = (id,type,address='',name='') => ({ id, type, address, name })
const mic = port(1,'phone'), usb = port(2,'usb'), wire = port(3,'wired')
const anon = port(4,'bt','','ear'), tagged = port(4,'bt','00:11:22:33:44:55','ear')

test('自动选择遵循接入顺序偏好，移除外接时回到手机', () => {
  const plan = defaultPlan()
  const routes = rankInputs(plan,[wire,mic,usb,tagged],[],()=>assert.fail('stable id'))
  assert.equal(chooseInput(plan,routes).key,'usb')
  assert.ok(editInput(plan,'wired','up',routes,'usb'))
  assert.equal(chooseInput(plan,routes).key,'wired')
  assert.ok(editInput(plan,'wired','toggle',routes,'wired'))
  assert.equal(chooseInput(plan,routes).key,'usb')
  assert.equal(chooseInput(plan,rankInputs(plan,[tagged,mic],routes)).key,'phone')
  plan.choice='phone'
  assert.equal(chooseInput(plan,routes).key,'phone')
  assert.deepEqual(JSON.parse(JSON.stringify(readPlan(JSON.stringify(plan)))), JSON.parse(JSON.stringify(plan)))
  assert.throws(()=>readPlan('{"choice":"auto","order":[]}'))
  plan.order.push(plan.order[0])
  assert.throws(()=>readPlan(JSON.stringify(plan)))
})

test('同一端口补授权沿用原开关，改名和多个通道不多加一行，同名无地址不继承', () => {
  const plan = defaultPlan()
  let routes = rankInputs(plan,[anon],[],()=> 'anonymous')
  assert.equal(plan.order.at(-1).enabled,false)
  assert.equal(editInput(plan,'bt:anonymous','toggle',routes,''),true)
  routes = rankInputs(plan,[tagged,port(6,'bt','001122334455','changed')],routes)
  assert.equal(routes.length,1)
  assert.equal(plan.order.length,4)
  const key = 'bt:001122334455'
  assert.equal(plan.order.at(-1).name,'changed')
  assert.equal(chooseInput(plan,routes).key,key)
  assert.equal(editInput(plan,key,'forget',routes,''),false)
  assert.equal(editInput(plan,key,'forget',[],key),false)
  routes = rankInputs(plan,[anon,mic],[],()=> 'another')
  assert.equal(chooseInput(plan,routes).key,'phone')
  assert.equal(editInput(plan,key,'forget',routes,''),true)
  assert.equal(editInput(plan,'usb','forget',routes,''),false)
  assert.equal(plan.order.at(-1).key,'bt:another')
})

function platform(initial) {
  let persisted=initial
  const events=[], callbacks = {}
  const bt = {id:9,deviceType:7,name:'A',address:tagged.address}
  const phone = {id:1,deviceType:15,name:'',address:''}
  let actual = phone
  const service = {
    ports:[phone,bt],
    getAvailableDevices:()=>service.ports, on:(evt,...args)=>{ callbacks[evt]=args.at(-1) },
    selectMediaInputDevice:async d=>{events.push('select'+d.id)},
    clearSelectedMediaInputDevice:async ()=>{events.push('clear')}
  }
  const audio = { DeviceType:{MIC:15,BLUETOOTH_SCO:7}, DeviceUsage:{MEDIA_INPUT_DEVICES:2},
    getAudioManager:()=>({getSessionManager:()=>service}) }
  const { AudioInputs: inputs }=arkts('platform/AudioInputs',['AudioInputs'],{
    ...api,audio,util:{generateRandomUUID:()=> 'port'},fileIo:{accessSync:()=>persisted!==undefined,mkdirSync(){}},
    AtomicFile:{readText:()=>persisted || '',writeText:(_,s)=>{persisted=s}},
    AppStorage:{setOrCreate(){}}
  })
  inputs.start({filesDir:'/mock'})
  return {inputs,events,service,bt,phone,callbacks,
    capturer:{start:async()=>events.push('start'), getCurrentAudioCapturerChangeInfo:()=>({deviceDescriptors:[actual]})},
    setActual:d=>{actual=d; callbacks.currentInputDeviceChanged()}, read:()=>persisted}
}

test('实际收音不随选择冒进，断开回退，离线移除前再次检查设备', async () => {
  const {inputs,events,service,bt,phone,capturer,setActual}=platform()
  await inputs.capture(capturer)
  assert.deepEqual(events,['select1','start'])
  const key='bt:001122334455'
  assert.ok(inputs.change(key,'toggle'))
  await inputs.refresh()
  assert.equal(events.at(-1),'select9')
  assert.equal(inputs.actual,'phone')
  setActual(bt)
  assert.equal(inputs.actual,key)
  service.ports=[phone]
  await inputs.refresh()
  assert.equal(events.at(-1),'select1')
  assert.equal(inputs.change(key,'forget'),false)
  setActual(phone)
  service.ports=[phone,bt]
  assert.equal(inputs.change(key,'forget'),false)
  service.ports=[phone]
  assert.equal(inputs.change(key,'forget'),true)
  inputs.release(capturer)
  await inputs.refresh()
  assert.equal(events.at(-1),'clear')
  assert.equal(inputs.actual,'')
})

test('损坏的偏好不会被系统接入事件覆盖',async()=>{
  const {inputs,read}=platform('{')
  await inputs.refresh()
  assert.equal(inputs.readOnly,true)
  assert.equal(inputs.change('phone','select'),false)
  assert.equal(read(),'{')
})
