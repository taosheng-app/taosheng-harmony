import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'
import { rules } from './import_harness.mjs'

const own = 'app.resound.hmos', action = 'ohos.want.action.sendData'
const real = 'file://docs/storage/Users/currentUser/Download/%E4%BC%9A%E8%AE%AE%201.wav'
function setup() {
  const writes = []
  const { sharedFile, SharedRecordings: inbox } = arkts('platform/SharedRecordings', ['sharedFile','SharedRecordings'], {
    ...rules, PICK_LIMIT: 50,
    uniformTypeDescriptor: {getTypeDescriptor: kind => ({belongsTo: parent => kind === 'mpeg' && parent === 'general.audio'})},
    systemShare: {getSharedData: async want => ({getRecords: () => want.records})},
    AppStorage: {setOrCreate: (key,value) => writes.push([key,value])}
  })
  return { writes, sharedFile, inbox }
}

test('仅接收有外部授权主体的本地 URI，拒绝内部文件、路径越界、无效编码与远程链接', () => {
  const {sharedFile} = setup()
  for (const value of ['file:///data/x.wav','file://localhost/data/x.wav','file://app.resound.hmos/data/x.wav',
    'file://docs/d/../x.wav', 'file://docs/%2e%2e/x.wav', 'file://docs/d/%252e%252e/x.wav','file://x/ab%00.mp3',
    '/data/v.wav','file://docs/d/%ZZ.wav','https://example.invalid/demo.mp3','file://docs/']) {
    assert.equal(sharedFile(value,own),false,value)
  }
  assert.equal(sharedFile(real,own),true)
  assert.equal(sharedFile(real,''),false)
})

test('系统分享只展示文件名。二次分享不会在确认前替换内容，不保存地址，不重复跳转', async () => {
  const { inbox, writes } = setup()
  const audio = {uri:real,utd:'general.audio'}
  await inbox.receive({records:[audio]},own)
  assert.equal(inbox.shouldShow(),false)
  await inbox.receive({action,records:[audio,audio, {uri:'file://docs/a.png',utd:'general.image'},
    {uri:'file://external/recorded',utd:'mpeg'}, {content:'hello',utd:'general.plain-text'}]},own)
  const first = inbox.preview()
  assert.deepEqual(Array.from(first.names),['会议 1.wav','recorded'])
  assert.equal(first.skipped,2)
  assert.equal(inbox.shouldShow(),true)
  assert.equal(inbox.shouldShow(),false)
  await inbox.receive({action,records:[{uri:'file://other/ab.ogg',utd:'general.file'}]},own)
  assert.throws(()=>inbox.take(first.sequence), /changed/)
  assert.equal(inbox.take(inbox.preview().sequence).length,3)
  assert.equal(inbox.preview().names.length,0)
  assert.equal(inbox.shouldShow(),false)
  assert.ok(writes.every(([,value])=>typeof value === 'number'))
})

test('共享多选只接收前五十个合法文件，显式计数其余项目', async () => {
  const {inbox} = setup()
  await inbox.receive({action,records:Array.from({length:54},(_,n)=>({uri:'file://docs/'+n+'.m4a',utd:'general.audio'}))},own)
  assert.equal(inbox.preview().skipped,4)
  assert.equal(inbox.preview().names.length,50)
})
