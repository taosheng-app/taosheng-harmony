import assert from 'node:assert/strict'
import { test } from 'node:test'
import { arkts } from './arkts.mjs'

const ctx = { filesDir: '/app' }
const day = '2026-01-03'
const now = new Date(2026, 0, 10, 18).getTime()
const old = new Date(2026, 0, 3, 10).getTime()
function dayOf(ms) {
  const d = new Date(ms)
  return [d.getFullYear(), String(d.getMonth() + 1).padStart(2, '0'), String(d.getDate()).padStart(2, '0')].join('-')
}

function sandbox() {
  const nodes = new Map()
  const state = { jobs: [], readable: true, reviewing: false, removed: [], fail: '', writes: 0 }
  const put = (p, data = '', size = 1, time = old, kind = 'file') => {
    const parent = p.slice(0, p.lastIndexOf('/'))
    if (parent && !nodes.has(parent)) put(parent, '', 0, old, 'dir')
    nodes.set(p, {
      ino: (nodes.get(p)?.ino ?? 0) + 1, data, size, mtime: time / 1000,
      isFile: () => kind === 'file', isDirectory: () => kind === 'dir', isSymbolicLink: () => kind === 'link'
    })
    return p
  }
  const fileIo = {
    accessSync: p => nodes.has(p), lstatSync: p => nodes.get(p),
    listFileSync: dir => [...nodes.keys()].filter(p => p.startsWith(dir + '/') &&
      !p.slice(dir.length + 1).includes('/')).map(p => p.slice(dir.length + 1)),
    unlinkSync: p => {
      if (state.fail === p) throw Error('in use')
      assert.ok(nodes.delete(p))
      state.removed.push(p)
    }
  }
  const AtomicFile = {
    readText: p => nodes.get(p)?.data ?? '', recover() {},
    writeText: (p, data) => { state.writes++; put(p, data) }
  }
  const rows = []
  const add = (n, since = old, transcribed = true) => {
    const stamp = since + 5000 * n
    const id = `${dayOf(stamp)}_${stamp}_${n}`
    const path = put(`/app/segments/${dayOf(stamp)}/10-10-10-001_${stamp}_${n}.wav`, '', 32044, since)
    const row = { id, startMs: stamp, day: dayOf(stamp), durMs: 1000, text: 'synthetic' }
    if (transcribed) {
      rows.push(row)
      put(`/app/transcripts/${row.day}.jsonl`, rows.filter(x => x.day === row.day).map(x => JSON.stringify(x)).join('\n'))
    }
    return { path, id, day: row.day }
  }
  const SegmentStore = {
    dayOf, pendingReadable: () => state.readable, loadPending: () => state.jobs,
    loadTranscripts: (_c, key) => rows.filter(r => r.day === key)
  }
  const { Stars } = arkts('core/Stars', ['Stars'], {})
  const { FileUse } = arkts('core/FileUse', ['FileUse'], { AppStorage: { get: () => state.reviewing } })
  const env = { AtomicFile, fileIo, FileUse, SegmentStore, Stars, ...arkts('core/recordings/RecordingFile',['recordingFile']) }
  const audio = arkts('core/AudioProtection', ['AudioProtection', 'calendarDay', 'beforeCutoff'], env)
  const { StorageCleanup } = arkts('core/StorageCleanup', ['StorageCleanup'], { ...env, ...audio, AudioHold: class {pending(){return new Set()}} })
  const { Retention } = arkts('core/Retention', ['Retention'], { ...env, StorageCleanup })
  const preview = (kind = 'audio', days = 0, protect = true) => StorageCleanup.plan(ctx, kind, days, protect, now)
  const apply = plan => StorageCleanup.apply(ctx, plan, now)
  return { state, put, nodes, preview, apply, add, FileUse, Retention, StorageCleanup, env: { ...env, ...audio } }
}

test('保留当天、未转写、失败、重点、未识别的文件，仅计算成功移除的字节', () => {
  const { state, put, preview, apply, add, nodes } = sandbox()
  const starred = add(1), failure = add(2), ok = add(3), error = add(4)
  const orphan = add(5, old, false), today = add(6, now - 2 * 3600000)
  put('/app/stars.json', JSON.stringify([{ day, from: 1, to: 1 }]))
  put('/app/asr_failed.jsonl', JSON.stringify(failure))
  put('/app/segments/' + day + '/unknown.wav', '', 500)
  put('/app/segments/' + day + '/unexpected', '', 100, old, 'link')
  const plan = preview()
  assert.equal(plan.starSegs, 1)
  assert.equal(plan.segs, 2)
  assert.equal(preview('audio', 30).bytes, 0)
  state.fail = error.path
  const result = apply(plan)
  assert.deepEqual({ ...result }, { bytes: 32044, removed: 1, skipped: 0, failed: 1, blocked: false })
  assert.deepEqual(state.removed, [ok.path])
  for (const f of [starred, failure, orphan, error, today]) assert.ok(nodes.has(f.path))
  assert.equal(preview('segments', 1, false).segs, 2)
})

test('路径不变但文件替换、预览后新建文件、新加重点及待转写任务均不能误删', () => {
  const { state, put, preview, apply, add } = sandbox()
  const f = add(1)
  const plan = preview()
  put(f.path, '', 32044, old)
  add(2)
  assert.equal(apply(plan).removed, 0)
  const next = preview()
  state.jobs = [f]
  assert.equal(apply(next).removed, 0)
  state.jobs = []
  put('/app/stars.json', JSON.stringify([{ day, from: 1, to: 2 }]))
  assert.equal(apply(next).removed, 0)
  assert.deepEqual(state.removed, [])
})

test('读取队列、星标、失败日志、转写异常时停止清理，不接受任意路径', () => {
  for (const p of ['/app/stars.json', '/app/asr_failed.jsonl', '/app/transcripts/' + day + '.jsonl']) {
    const { put, preview, apply, add } = sandbox()
    add(1)
    const plan = preview()
    put(p, '{')
    assert.ok(apply(plan).blocked)
  }
  const { state, preview, add } = sandbox()
  add(1)
  for (const key of ['../', 'backups', 'transcripts', 'voiceprint', 'export']) assert.ok(preview(key).blocked)
  state.readable = false
  assert.ok(preview().blocked)
})

test('会话必须存在完整的结束信息，缓存排除近一小时分享、临时事务和符号链接', () => {
  const { put, preview, apply, state } = sandbox()
  const base = '/app/sessions/20260103-100000/'
  const path = put(base + 'audio.wav', '', 32044)
  assert.equal(preview().segs, 0)
  put(base + 'meta.json', JSON.stringify({ startedAt: old, endedAt: old + 1000, dataBytes: 32000 }))
  assert.equal(preview().segs, 1)
  put('/app/export/share/new.png', '', 200, now - 120000)
  put('/app/export/a.wav', '', 500, old, 'link')
  put('/app/export/backup.zip')
  put('/app/export/origflow_report.json')
  const cache = put('/app/export/b.json', '', 40)
  assert.equal(apply(preview('cache')).bytes, 40)
  assert.equal(apply(preview()).bytes, 32044)
  assert.deepEqual(state.removed, [cache, path])
})

test('安全副本不得影响个人备份、近期文件、待恢复记录和回滚所需的快照', () => {
  const { put, preview, apply, state } = sandbox()
  const base = '/app/before-restore/'
  const archive = put(base + 'snapshot-2026-01-03-1030-00123-abcdef12.zip.enc', '', 600)
  put(base + 'snapshot-2026-01-03-1031-00123-abcdef12.zip', '', 600, now)
  put('/app/backups/user.zip')
  const journal = put(base + 'tx-1/journal.json', '{"phase":"applying"}')
  assert.ok(preview('safety').blocked)
  put(journal, '{"phase":"committed"}')
  const plan = preview('safety')
  assert.equal(plan.segs, 1)
  put(base + 'pending.json', '{}')
  assert.ok(apply(plan).blocked)
  assert.ok(!state.removed.includes(archive))
})

test('正在后台重认、备份或导出时保护录音，失败分支也会释放占用', async () => {
  const { FileUse, state, preview, add } = sandbox()
  add(1)
  state.reviewing = true
  assert.ok(preview().blocked)
  state.reviewing = false
  await assert.rejects(FileUse.during(async () => {
    assert.ok(preview().blocked)
    await FileUse.during(async () => {})
    assert.ok(preview().blocked)
    throw Error('test')
  }))
  assert.equal(preview().segs, 1)
})

test('手动与每日保留共用限制，设置变更使旧计划失效，损坏设置不重写', () => {
  const { Retention, state, add, put } = sandbox()
  add(1)
  assert.ok(Retention.configure(ctx, 1, true))
  const plan = Retention.plan(ctx, 1, true, now)
  assert.ok(Retention.configure(ctx, 30, true))
  assert.ok(Retention.apply(ctx, plan, now).blocked)
  assert.equal(state.removed.length, 0)
  assert.ok(Retention.configure(ctx, 1, true))
  assert.match(Retention.sweep(ctx, now), /1files:32044bytes/)
  assert.equal(state.removed.length, 1)
  assert.equal(Retention.sweep(ctx, now + 100), '')
  put('/app/retention.json', '{')
  const writes = state.writes
  assert.equal(Retention.configure(ctx, 1, false), false)
  assert.equal(state.writes, writes)
})

test('文字范围删除要求同一份预览，修改、排队或后台占用后拒绝执行，不触碰待转写录音', () => {
  const { state, env, add } = sandbox()
  const first = add(1)
  const calls = []
  const { RecordCleanup } = arkts('core/RecordCleanup', ['RecordCleanup'], {
    ...env, MemoryStore: { allDays: () => [day] },
    Privacy: {
      hit: (r, start, end) => r.startMs >= start && r.startMs <= end,
      previewRange: () => ({ lines: 1, events: 0, items: 0 }),
      deleteRange: (...args) => { calls.push(args); return { lines: 1 } }
    }
  })
  const check = () => RecordCleanup.review(ctx, old - 1000, old + 60000)
  const original = check()
  add(2)
  assert.equal(RecordCleanup.apply(ctx, original), undefined)
  const next = check()
  state.jobs = [first]
  assert.throws(() => RecordCleanup.apply(ctx, next))
  state.jobs = []
  state.reviewing = true
  assert.throws(check)
  state.reviewing = false
  assert.equal(calls.length, 0)
  assert.equal(RecordCleanup.apply(ctx, next).lines, 1)
  assert.equal(calls[0][3], false)
})

test('转写落盘失败时保留原始录音和人工标记', () => {
  const { env, state, add } = sandbox()
  const first = add(1)
  const SegmentStore = { ...env.SegmentStore, findSegment: () => first.path,
    spliceRows: () => false, markPrivacyDeleted: () => assert.fail('No tombstone on failed write') }
  const { Privacy } = arkts('core/Privacy', ['Privacy'], {
    ...env, ...arkts('core/RedoJournal', ['RedoJournal'], { ...env, REDO_SNAPSHOT: 'redo_snapshot.json' }),
    SegmentStore, MemoryStore: { allDays: () => [day] }, hilog: { info() {} }
  })
  const result = Privacy.deleteRange(ctx, old, now, false)
  assert.equal(result.lines, 0)
  assert.equal(result.parts, 0)
  assert.deepEqual(state.removed, [])
})

test('历史文件从导入日起保留，刚导入的旧录音不会被当天的自动清理过早删除', () => {
  const {put,preview,apply,nodes} = sandbox()
  const captured = old - 80 * 86400000, key = dayOf(captured)
  const ids = [old, now - 2 * 3600000]
  const names = ids.map(id => put(`/app/segments/${key}/10-10-10-001_${captured}_${id}.wav`,'',32044,id))
  put(`/app/transcripts/${key}.jsonl`,ids.map(id => JSON.stringify({
    day:key, id:`${key}_${captured}_${id}`, importId:String(id), startMs:captured, durMs:1000, text:'test'
  })).join('\n'))
  const plan = preview('segments',3)
  assert.equal(plan.segs,1)
  assert.equal(apply(plan).removed,1)
  assert.equal(nodes.has(names[0]),false)
  assert.equal(nodes.has(names[1]),true)
})

test('首次安装采用三天并保留重点，升级、现有录音和损坏的设置不可静默改变', () => {
  const fresh = sandbox()
  fresh.Retention.initIfEmpty(ctx)
  assert.equal(fresh.Retention.load(ctx).days, 3)
  assert.equal(fresh.Retention.load(ctx).keepStarred, true)
  fresh.Retention.configure(ctx, 0, false)
  fresh.Retention.initIfEmpty(ctx)
  assert.equal(fresh.Retention.load(ctx).days, 0)
  assert.equal(fresh.Retention.load(ctx).keepStarred, false)
  const old = sandbox()
  old.add(1)
  old.Retention.initIfEmpty(ctx)
  assert.equal(old.Retention.load(ctx).days, 0)
  assert.equal(old.nodes.has('/app/retention.json'), false)
  old.put('/app/retention.json', '{')
  old.Retention.initIfEmpty(ctx)
  assert.equal(old.nodes.get('/app/retention.json').data, '{')
})
test('手动清除原声按开始时间含首尾，保护无原文和复查期间变化的文件', () => {
  const { StorageCleanup, add, state, nodes, put, apply } = sandbox()
  const before = add(1), low = add(2), mid = add(3), high = add(4), after = add(5)
  const untranscribed = add(9, old - 30000, false)
  const plan = window => StorageCleanup.plan(ctx, 'clips', 0, true, now, window)
  const first = old + 10000, last = old + 20000
  assert.equal(plan().blocked, true)
  assert.equal(plan({ from:first, until:first - 1 }).blocked, true)
  const review = plan({ from:first, until:last })
  assert.equal(review.segs, 3)
  put(mid.path, '', 32444)
  assert.equal(apply(review).removed, 2)
  assert.deepEqual(state.removed.sort(), [low.path, high.path].sort())
  for (const other of [before, mid, after, untranscribed]) assert.ok(nodes.has(other.path))
  assert.ok(nodes.has('/app/transcripts/' + day + '.jsonl'))
})
test('录音设备和外放前缀仍走相同的转写检查，无法辨认的文件保留', () => {
  const { add, put, nodes, preview } = sandbox()
  const named = ['live-d3200-', 'live-sonicloud-', 'text-900-live-d3200-', 'random-']
  for (let i=0; i<named.length; i++) {
    const src = add(i + 1)
    nodes.delete(src.path)
    put(src.path.replace('/10-10-', '/' + named[i] + '10-10-'), '', 32044)
  }
  const plan = preview('segments')
  assert.equal(plan.segs, 3)
  assert.ok(plan.files.every(f => !f.path.includes('random-')))
})
