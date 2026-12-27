import { test } from 'node:test'
import assert from 'node:assert/strict'
import { channelHost } from './push_host.mjs'

test('Each channel starts without raw speech or audio and keeps a supported format', () => {
  const {runtime:r}=channelHost()
  assert.equal(r.CHANNEL_KINDS.length,12)
  for (const kind of r.CHANNEL_KINDS) {
    const row = r.newChannel(kind,kind)
    assert.equal(row.plan.sub.lines, 'off')
    assert.equal(row.plan.audio, 'off')
    assert.ok(r.validPlan(kind,row.plan),kind)
    assert.ok(r.formats(kind).includes(row.format))
    assert.ok(r.enabledTopics(row.plan).length>0)
    if (!r.supportsRecords(kind)) {
      row.plan.sub.lines = 'all'
      assert.equal(r.validPlan(kind,row.plan),false)
    }
  }
  assert.equal(r.preset('LocalFolder','archive').sub.lines,'all')
  assert.equal(r.preset('WeCom','archive').sub.lines,'off')
})

test('Secrets are isolated, updates are transactional and stale sends are invalidated', () => {
  const {runtime:r,store,files,fail,keys}=channelHost()
  const cfg = { url: 'https://example.invalid/send?id=private', authorization:'test-only', headers:'X-App: custom' }
  const row = store.save(r.newChannel('Webhook','sample'),cfg,[])
  const path = 'app/device-private/channels.json'
  assert.ok(!files.get(path).includes(cfg.url))
  assert.ok(!files.get(path).includes(cfg.authorization))
  assert.equal(store.resolve(row.id,row.revision).values.url,cfg.url)
  assert.throws(()=>store.prepare(row,{url:'https://other.invalid/submit'},[]), /destination/)
  fail.write=true
  assert.throws(()=>store.save(row, {authorization:'cannot save'},[]))
  fail.write=false
  assert.equal(keys.size,1)
  assert.equal(store.resolve(row.id,row.revision).values.authorization, cfg.authorization)
  const edited=store.save(row, {url:'https://other.invalid/'}, ['authorization','headers'])
  assert.equal(keys.size,1)
  assert.equal(store.resolve(edited.id,edited.revision).values.authorization,'')
  assert.throws(()=>store.resolve(row.id,row.revision), /changed/)
  store.toggle(row.id,false)
  assert.throws(()=>store.resolve(edited.id,edited.revision), /changed/)
  store.remove(row.id)
  assert.equal(keys.size,0)
})

test('Long credentials are segmented without breaking UTF-8 and partial writes are reclaimed', () => {
  const {keys,fail,runtime:{DeviceVault}}=channelHost()
  const value = '非凭据📝'.repeat(500)
  fail.limit=2
  assert.throws(()=>DeviceVault.put('test',value))
  assert.equal(keys.size,0)
  fail.limit=0
  const ref=DeviceVault.put('test',value)
  assert.equal(DeviceVault.get('test',ref),value)
  assert.throws(()=>DeviceVault.get('other',ref))
  DeviceVault.release(ref)
  assert.equal(keys.size,0)
})

test('Invalid records cannot be replaced with an empty channel list', () => {
  const {store,files}=channelHost()
  files.set('app/device-private/channels.json','{"version":1}')
  assert.throws(()=>store.list(),/channel_state/)
  assert.throws(()=>store.remove('old'),/channel_state/)
  assert.equal(files.get('app/device-private/channels.json'),'{"version":1}')
})

test('Local HTTP, header names, provider origins and folder paths match the selected channel', () => {
  const {runtime:r}=channelHost()
  for(const uri of ['http://10.1.2.1/test','http://192.168.8.5:8000','http://100.66.4.7','http://[::1]:2718/a']) {
    assert.equal(r.channelUrl(uri,true),true,uri)
  }
  for(const uri of ['http://10.1.2.300','http://example.invalid','https://a@b','http://192.168.1.1.example.org','https://test#x']) {
    assert.equal(r.channelUrl(uri,true),false,uri)
  }
  for(const h of ['host: a','Authorization: a','Content-Type: b','X-resound-title: x','A: b\na: c','Bad\rName: a']) {
    assert.throws(()=>r.customHeaders(h))
  }
  assert.equal(r.checkFields('WeCom',{webhook:'https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=TEST'}),'')
  assert.equal(r.checkFields('Feishu',{webhook:'https://open.feishu.cn.example.invalid/open-apis/bot/v2/hook/test'}),'webhook')
  assert.ok(r.safeFolder('涛声/笔记'))
  for (const path of ['/abc','../abc','a//b','a/%2F/a','a#b']) assert.equal(r.safeFolder(path),false)
})

test('History-only topics stay hidden without imported data and do not mutate saved choices',()=>{
  const {runtime:r}=channelHost()
  const {plan}=r.newChannel(r.CHANNEL_KINDS[0],'test')
  plan.sub.screenTime=true
  assert.equal(r.enabledTopics(plan,false).includes('screenTime'),false)
  assert.equal(r.enabledTopics(plan,true).includes('screenTime'),true)
  assert.equal(plan.sub.screenTime,true)
})
