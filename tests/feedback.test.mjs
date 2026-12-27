import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { arkts } from './arkts.mjs'
import { serviceHost, feedbackStore } from './official_host.mjs'

function testStore() {
  const host = serviceHost()
  const { store, helpers } = feedbackStore(host)
  const api = helpers.OfficialSession.get(host.ctx)
  api.registered = () => true
  return { api, store, host, helpers }
}

const id = 'FB-ABA12345'
const now = 1700000000000
const message = (i,from,text) => ({ id: String(i), from, at: now + i, text, hasDiagnostics: false, screenshots: 0 })
const response = (messages, updatedAt = now, status = 'open') => JSON.stringify({
  tickets: [{ id, createdAt: now, updatedAt, status, messages }], serverTime: updatedAt + 10
})

test('An interrupted submission is restorable with its original id and no screenshot history', async () => {
  const { api, store, host } = testStore()
  const draft = store.draft('','settings')
  draft.text = 'Test'
  draft.screenshots = ['/9j/2Q==']
  draft.diagnostics = 'sample report'
  let sent
  api.request = async input => { sent = input; throw Error('offline') }
  await assert.rejects(store.send(draft), /offline/)
  assert.equal(sent.allowRegistration, true)
  const again = feedbackStore(host).store
  const recovered = again.draft('','settings')
  assert.equal(recovered.clientRequestId, draft.clientRequestId)
  assert.deepEqual(JSON.parse(JSON.stringify(recovered)), JSON.parse(JSON.stringify(draft)))
  api.request = async input => {
    assert.equal(sent.body, input.body)
    return JSON.stringify({ ticketId: id, createdAt: now })
  }
  assert.equal(await again.send(recovered), id)
  const text = host.records.get('/private/device-private/feedback.json')
  assert.ok(!text.includes(draft.screenshots[0]) && !text.includes(draft.diagnostics))
  assert.equal(again.view().tickets[0].messages[0].screenshots, 1)
  assert.equal(again.view().drafts.length, 0)
})

test('Replies do not duplicate temporary messages, read state survives polling, removal waits for an acknowledgment', async () => {
  const { api, store, host } = testStore()
  const draft = store.draft('', 'settings')
  draft.text = 'first'
  api.request = async () => JSON.stringify({ ticketId: id, createdAt: now+1 })
  await store.send(draft)
  const list = [message(1,'me','first'), message(2,'team','reply')]
  api.request = async () => response(list, now+2)
  assert.equal(await store.refresh(false), true)
  assert.equal(store.view().tickets[0].messages.length,2)
  assert.equal(host.state.feedbackUnread,true)
  store.read(id)
  assert.equal(host.state.feedbackUnread,false)
  assert.equal(await store.refresh(false),false)
  const more = store.draft(id,'settings')
  more.text = 'follow up'
  api.request = async input => {
    assert.equal(input.path,'/v1/feedback/'+id+'/messages')
    return JSON.stringify({ messageId:'3',at:now+3 })
  }
  await store.send(more)
  api.request = async () => response([...list,message(3,'me','follow up')], now+3, 'closed')
  assert.equal(await store.refresh(false), false)
  assert.equal(store.view().tickets[0].status,'closed')
  assert.equal(store.view().tickets[0].messages.length,3)
  api.request = async () => '{"ok":false}'
  await assert.rejects(store.remove(id), /INVALID_REPLY/)
  assert.equal(store.view().tickets.length,1)
  api.request = async input => {
    assert.equal(input.path,'/v1/feedback/'+id+'/delete')
    return '{"ok":true}'
  }
  await store.remove(id)
  assert.equal(feedbackStore(host).store.view().tickets.length,0)
})

test('Clock rollback, stale inbox and malformed pulls preserve local drafts and cursor', async () => {
  const { api, store, helpers, host } = testStore()
  const d = store.draft('','settings')
  d.text = 'saved'
  store.remember(d)
  const list = [message(1,'team','welcome')]
  api.request = async () => response(list)
  assert.equal(await store.refresh(false),false)
  const before = store.view().since
  assert.equal(helpers.feedbackDue(store.view(),now),true)
  assert.equal(helpers.feedbackDue(store.view(),Date.now()),false)
  api.request = async () => '{"serverTime":123,"tickets":[]}'
  await assert.rejects(store.refresh(false),/INVALID_REPLY/)
  assert.equal(store.view().since,before)
  assert.equal(store.view().drafts[0].text,'saved')
  assert.throws(()=>helpers.decodeFeedback('{"since":0}'), /LOCAL_STATE_INVALID/)
  host.records.set('/private/device-private/feedback.json','broken')
  assert.throws(()=>feedbackStore(host).store.view(),/LOCAL_STATE_INVALID/)
  assert.equal(host.records.get('/private/device-private/feedback.json'),'broken')
})

test('A later edit survives an old response, missing consent never starts a background request', async () => {
  const { api, store, helpers } = testStore()
  const d = store.draft('','settings')
  d.text = 'first'
  api.registered = () => false
  api.request = async () => { throw Error('unexpected') }
  assert.equal(await store.refresh(true),false)
  api.request = async () => {
    store.remember({ ...d, text: 'edited', clientRequestId: randomUUID() })
    return JSON.stringify({ ticketId: id, createdAt: now })
  }
  await store.send(d)
  assert.equal(store.view().drafts[0].text, 'edited')
  assert.equal(helpers.canSend({ ...d, text:' '.repeat(30) }), false)
  assert.equal(helpers.validDraft({ ...d, screenshots:['bad'] }), false)
  assert.equal(helpers.validDraft({ ...d, ticket:'../test' }), false)
})

test('The preview is byte-bounded and masks authorization, private URLs and keys', () => {
  const { reportPreview } = arkts('core/feedback/FeedbackText',['reportPreview'],{utf8: text=>Buffer.from(text)})
  const masked = reportPreview('Authorization: Bearer testvalue\napiKey=short-value\nhttps://example.invalid/private\n' +
      '合成文本\n'.repeat(12000))
  assert.doesNotMatch(masked, /testvalue|short-value|example.invalid/)
  assert.ok(Buffer.byteLength(masked) <= 65536)
  assert.ok(masked.endsWith('…'))
})

test('当前尚未恢复的心跳缺口和已恢复的中断在大报告裁剪后仍按原序保留', () => {
  const { reportPreview } = arkts('core/feedback/FeedbackText', ['reportPreview'], { utf8: text => Buffer.from(text) })
  const gap = '心跳缺口 100..200'
  const active = '当前尚未恢复的心跳缺口 400..500'
  const result = reportPreview('设备与版本\n' + '日志'.repeat(70000) + '\n' + '普通记录\n'.repeat(14000) +
    gap + '\n' + active + ' apiKey=notpublic\n')
  assert.ok(result.startsWith('设备与版本\n'))
  assert.ok(result.indexOf(gap) > 0 && result.indexOf(gap) < result.indexOf(active))
  assert.doesNotMatch(result, /notpublic/)
  assert.ok(Buffer.byteLength(result) <= 65536)
  assert.ok(result.endsWith('…'))
})
