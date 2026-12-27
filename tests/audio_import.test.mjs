import { test } from 'node:test'
import assert from 'node:assert/strict'
import { rules, root, context as ctx, harness, idle } from './import_harness.mjs'

const uri = 'file://documents/meeting_20261224_090304.M4A'
const source = 'b raw bytes'
const choice = { source: 'local', kind: 'meeting', organize: false }
const records = h => h.ImportLibrary.load(ctx)
const jobs = h => h.SegmentStore.loadPending(ctx)
const pending = root + '/asr_pending.json'
const read = (h, p) => JSON.parse(h.files.get(p))

test('按元数据、文件名、修改时间和接收时间选取录音起点，拒绝无效日期', () => {
  const clock = new Date(2026, 11, 27, 12).getTime()
  const creation = '2026-12-25T00:01:02:345678Z'
  const name = rules.displayName(uri)
  assert.equal(rules.importTime(name, creation, clock, 3000, clock).startMs, Date.parse('2026-12-25T00:01:02.345Z'))
  assert.equal(rules.importTime(name, '', clock, 3000, clock).startMs, new Date(2026, 11, 24, 9, 3, 4).getTime())
  assert.equal(rules.importTime('通话_' + name, creation, clock, 3000, clock).origin, 'filename')
  assert.equal(rules.importTime('20260229_033301.wav', '', clock, 3000, clock).origin, 'modified')
  assert.equal(rules.importTime('unknown', '', 0, 3000, clock).startMs, clock - 3000)
  assert.equal(rules.importTime('unknown', '', 0, 3000, clock).origin, 'received')
  assert.equal(rules.displayName('file://docs/%E8%AF%BE%E7%A8%8B%2Fone.ogg?x=1'), '课程one.ogg')
  assert.equal(rules.suggestKind(name), 'meeting')
  assert.equal(rules.audioName(name), true)
  assert.equal(rules.audioName('.mp3'), false)
  assert.throws(() => rules.validateId('../../other'))
  assert.throws(() => rules.clipTimes(0, [44]))
  assert.deepEqual([...rules.clipTimes(100, [90, 90, 90])], [100, 101, 103])
  assert.throws(() => rules.clipTimes(100, [58,58]))
})

test('同内容改名不重复入队，确认时保留选择，跨天分段可定位原声，并保住同时新增的录音', async () => {
  const h = harness()
  const m = h.ImportManager
  h.write(uri, source)
  h.write(uri + '.wav', source)
  const first = await m.receive(ctx, uri)
  const again = await m.receive(ctx, uri + '.wav')
  assert.equal(first.duplicate, false)
  assert.equal(again.duplicate, true)
  assert.equal(records(h).length, 1)
  assert.equal(jobs(h).length, 0)
  assert.equal(first.entry.state, 'review')
  const when = new Date(2025, 0, 2, 23, 59, 59, 500).getTime()
  m.confirm(ctx, first.entry.id, when, choice)
  h.AppFlags.asrSource = 'custom'
  h.write('/live.wav', 'captured')
  h.write(pending, JSON.stringify([{ path: '/live.wav', id: 'live' }]))
  await idle(m)
  const list = jobs(h)
  assert.equal(list.length, 3, JSON.stringify(records(h)))
  assert.equal(list[0].id, 'live')
  assert.equal(list[1].source, 'local')
  assert.equal(list[1].importKind, 'meeting')
  assert.equal(list[1].day, '2025-01-02')
  assert.equal(list[2].day, '2025-01-03')
  assert.equal(list[2].startMs, when + 1000)
  assert.equal(h.SegmentStore.findSegment(ctx, { day: list[2].day, id: list[2].id + '#2' }), list[2].path)
  assert.equal(records(h)[0].state, 'imported')
  assert.equal(records(h)[0].parts, 2)
  assert.equal(h.files.get(uri), source)
  assert.equal(h.files.has(h.inbox(ctx, first.entry.id) + '/source'), false)
  assert.deepEqual(h.hooks, ['import'])
  const row = { day: list[1].day, id: list[1].id, startMs: when, durMs: 1000, text: 'A' }
  h.SegmentStore.appendImported(ctx, list[1], [row])
  h.SegmentStore.appendImported(ctx, list[1], [row])
  const raw = h.files.get(root + '/transcripts/2025-01-02.jsonl').trim().split('\n')
  assert.equal(raw.length, 1)
  assert.equal(JSON.parse(raw[0]).importId, first.entry.id)
})

test('提交导入队列写失败时撤回已移动的所有段，应用副本可重试，源文件不变', async () => {
  const h = harness()
  h.write(uri, source)
  h.write(pending, '[]')
  const { entry } = await h.ImportManager.receive(ctx, uri)
  const rename = h.fileIo.renameSync
  h.fileIo.renameSync = (from, to) => {
    if (from.endsWith('/1.new')) throw Error('full')
    rename(from, to)
  }
  h.ImportManager.confirm(ctx, entry.id, entry.startMs, choice)
  await idle(h.ImportManager)
  assert.equal(records(h)[0].state, 'failed')
  assert.equal(records(h)[0].error, 'import_queue')
  assert.deepEqual(read(h, pending), [])
  assert.equal([...h.files.keys()].some(k => k.startsWith(root + '/segments/')), false)
  assert.equal(h.files.get(h.inbox(ctx, entry.id) + '/source'), source)
  h.fileIo.renameSync = rename
  h.ImportManager.confirm(ctx, entry.id, entry.startMs, choice)
  await idle(h.ImportManager)
  assert.equal(jobs(h).length, 2)
  assert.equal(h.files.get(uri), source)
})

test('设备重启只回收未提交的片段，已确认文件续传，取消确认只丢私有副本', async () => {
  const h = harness()
  h.write(uri, source)
  const { entry } = await h.ImportManager.receive(ctx, uri)
  const dir = h.inbox(ctx, entry.id)
  const dest = '2026-12-24/09-03-04-000_' + entry.startMs + '_' + entry.id + '.wav'
  h.write(dir + '/moving.json', JSON.stringify({ id: entry.id, names: [dest] }))
  h.write(root + '/segments/' + dest, 'unpublished')
  h.ImportLibrary.recover(ctx)
  assert.equal(h.files.has(root + '/segments/' + dest), false)
  assert.equal(h.files.get(dir + '/source'), source)
  h.ImportManager.discard(ctx, entry.id)
  assert.equal(h.files.has(dir + '/source'), false)
  assert.equal(h.files.get(uri), source)
  assert.equal(records(h).length, 0)
})

test('转写重试保留来源，未配置的云任务不能挡住本地，按任务而非全局来源检查网络', () => {
  const h = harness()
  const path = root + '/clip.wav'
  h.write(path, 'local')
  h.write(root + '/asr_failed.jsonl', JSON.stringify({ at: 1, path, id: 'imported',
    source: 'local', importId: '1700023333333', importKind: 'call' }) + '\n')
  const restored = h.AsrQueue.retryFailed(ctx, [])
  assert.equal(restored[0].source, 'local')
  assert.equal(restored[0].importKind, 'call')
  const list = [{ id: 'disabled', source: 'custom' }, restored[0]]
  assert.equal(h.AsrQueue.selectReady(list, 'custom', source => source === 'local'), true)
  assert.equal(list[0].id, 'imported')
  h.AsrSchedule.onWifi = () => false
  assert.equal(h.AsrSchedule.gate(0, false, 'custom'), 'wifi')
  h.AppFlags.asrSource = 'custom'
  assert.equal(h.AsrSchedule.gate(0, false, 'local'), 'ok')
})

test('定时队列只提前转写用户选中的文件，离线时不允许一次性强制标记越过文件的 Wi-Fi 限制', () => {
  const h = harness()
  h.AppFlags.asrRealtime = false
  h.AppFlags.asrNextFlushAt = 4000
  h.AppFlags.asrSource = 'local'
  h.AsrSchedule.onWifi = () => false
  const list = [{ id: 'mic' }, { id: 'cloud', importId:'1', source:'doubao' },
    { id: 'local', importId:'2', source:'local' }]
  assert.equal(h.AsrSchedule.gate(1000, false), 'wait')
  const available = src => h.AsrSchedule.gate(1000, true, src, true) === 'ok'
  assert.equal(h.AsrQueue.selectReady(list,'local',available,true), true)
  assert.equal(list.shift().id,'local')
  h.Runtime.asrForceRunOnce = true
  assert.equal(h.AsrSchedule.gate(1000, true, 'doubao', true), 'wifi')
  assert.equal(h.Runtime.asrForceRunOnce, false)
  assert.equal(h.AsrQueue.selectReady(list,'local',available,true), false)
  assert.equal(list[0].id,'mic')
  h.AsrSchedule.onWifi = () => true
  assert.equal(h.AsrQueue.selectReady(list,'local',available,true), true)
  assert.equal(list[0].id,'cloud')
  assert.equal(h.AsrSchedule.gate(4100, false), 'ok')
})
