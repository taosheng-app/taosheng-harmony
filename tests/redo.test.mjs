import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'
import { promptHarness } from './prompt_harness.mjs'

const day = '2026-12-27'
const stamp = 1798387200000
const path = name => '/synthetic/' + name
const digest = 'digest/' + day + '.json'
const tx = 'transcripts/' + day + '.jsonl'
const snapshot = 'redo_snapshot.json'
const other = '2026-12-21'
const json = JSON.stringify
const withIndex = i => ({
  id: day + '_' + (stamp + i * 5000) + '_' + i, day, startMs: stamp + i * 5000,
  durMs: 4000, text: 'sentence ' + i, speaker: 0, spkName: '', spkScore: 0, model: 'old', segments: '[]',
})
const lines = rows => rows.map(row => json(row)).join('\n') + '\n'
const oneEvent = (i, row) => ({
  from: i + 1, to: i + 1, title: 'Title ' + i, summary: 'Summary ' + i, scene: '其他',
  startMs: row.startMs, endMs: row.startMs + row.durMs, people: ['Lee'], points: ['P' + i], place: 'Park'
})
const stage = () => {}

function fixture() {
  const h = promptHarness()
  const { ctx, files } = h
  const p = path
  const put = (name, data) => files.set(p(name), typeof data === 'string' ? data : json(data))
  const get = name => JSON.parse(files.get(p(name)))
  const rows = [0, 1, 2].map(withIndex)
  Object.assign(rows[0], { spkManual: true, spkNotMe: true, spkName: 'Lee', peakDb: -16, textManual: true })
  const events = rows.map((r, i) => oneEvent(i, r))
  const items = rows.map((r, i) => ({
    category: 'todo', kind: '个人', content: 'item' + i, rowId: r.id, due: '', who: '',
  }))
  put(tx, lines(rows))
  put(digest, { events, items, doneIds: [97], hints: [{ itemId: 97, lineId: 3, text: 'sample' }],
    promptVer: { stamp: 'abc', customized: true }, extra: 'opaque' })
  put('items.json', [{ day: other, id: 'unique' }, ...items.map(item => ({
    ...item, day, id: day + '|' + item.content, createdAt: stamp,
  }))])
  put('stars.json', [{ day: other, from: 1, to: 1, title: 'Other', at: stamp },
    ...events.map((e, i) => ({ day, from: e.from, to: e.to, title: e.title, at: stamp + i }))])
  put('todos_state.json', { seeded: true, accepted: [day + '|item1'], order: [], doneAt: {}, merged: {} })
  put(snapshot, { version: 2, day, at: stamp, before: {}, after: {}, title: 'prior' })
  const io = {
    ...h.fileIo,
    mkdirSync: dir => files.set(dir, 'DIR'),
    renameSync(from, to) {
      if (!files.has(from)) throw Error('missing source ' + from)
      files.set(to, files.get(from))
      files.delete(from)
    }
  }
  const ui = { $r: key => key, UiLanguage: { locale: 'zh-Hans', text: (key, args) => key + (args ? ' ' + args.join('/') : '') } }
  const asr = {
    resolve: src => src || 'local', ready: () => true, modelLabel: () => 'local',
    async transcribe(_ctx, _file, _source, _time) {
      return { ok: true, durationMs: 4000, text: 'A. B.', segments: [
        { start: 0, end: 2, text: 'A.', speaker: 1 },
        { start: 2, end: 4, text: 'B.', speaker: 1 }
      ] }
    }
  }
  const model = { load: () => true, mergePromptFor: () => 'Merge', async ask() {
    return { content: json({ merged: { title: 'Merged', summary: 'Both', points: ['together'] } }) }
  } }
  const b = {
    ...h, ...ui, fileIo: io, hilog: { info: () => {} }, AsrRouter: asr, Digest: model,
    AudioPrep: { junkText: () => false }, ...arkts('core/ShortLines', ['ShortLines']),
    MemoryStore: {
      todoId: (day, content) => day + '|' + content, digestTodos: () => [], digestIgnored: () => [],
      applyPeopleEditsToBatch: () => {}, loadDay: () => get(digest),
    },
    SegmentStore: { findSegment: (_ctx, row) => row.id, dropTranscriptCache: () => {},
      loadTranscripts: () => files.get(p(tx)).trim().split('\n').map(s => JSON.parse(s)) },
    Topic: { outside: (_ctx, rows) => rows }, AppFlags: { autoDigestIntervalMin: 15 },
    ...arkts('core/FileUse', ['FileUse']),
    ...arkts('core/Merge', ['checkMerge', 'mergeEvents'], ui),
    ...arkts('core/HomeBatch', ['buildMergeInput', 'parseMergeReply', 'rowsOfEvents', 'mergeConflictReason'], ui)
  }
  Object.assign(b, arkts('core/AtomicBatch', ['AtomicBatch','REDO_SNAPSHOT'], b))
  Object.assign(b, arkts('core/RedoJournal', ['RedoJournal', 'REDO_SNAPSHOT', 'REDO_MAX_AGE_MS'], b))
  Object.assign(b, arkts('core/RedoRows', ['RedoRows', 'RedoPositions'], b))
  Object.assign(b, arkts('core/RedoEdit', ['RedoEdit'], b))
  const { Redo } = arkts('core/Redo', ['Redo'], b)
  const filesNow = () => Object.fromEntries([...files].filter(([name]) => !name.includes('/redo-pending')))
  const original = filesNow()
  return { ...b, get, put, Redo, rows, events, model, asr, filesNow, original, readRows: b.SegmentStore.loadTranscripts }
}

test('转写中途失败、随后整理失败均不写回任何片段，也不破坏先前的撤销记录', async () => {
  for (const failAsr of [true, false]) {
    const h = fixture()
    const transform = h.asr.transcribe
    let n = 0
    h.asr.transcribe = async (...args) => (++n === 2 && failAsr) ? { ok: false } : transform(...args)
    h.model.run = async () => { throw Error('offline') }
    const out = await h.Redo.run(h.ctx, day, h.events, 'transcribeAndDigest', stage)
    assert.equal(out.ok, false)
    assert.equal(n, failAsr ? 2 : 3)
    assert.deepEqual(h.filesNow(), h.original)
  }
})

test('原话重转固定本机来源和录音时间，拆句仍保留手动说话人、星标、出处、完成依据和撤销', async () => {
  const h = fixture()
  const calls = []
  const run = h.asr.transcribe
  h.asr.transcribe = async (...args) => {
    calls.push(args.slice(2))
    h.asr.resolve = () => 'custom'
    return run(...args)
  }
  const out = await h.Redo.retranscribeSegments(h.ctx, day, [h.rows[0].id, h.rows[2].id], stage)
  assert.equal(out.ok, true, out.error)
  assert.deepEqual(calls, [['local', stamp, undefined], ['local', stamp + 10000, undefined]])
  const current = h.readRows()
  assert.equal(current.length, 5)
  for (const row of current.slice(0, 2)) {
    assert.ok(row.spkManual && row.spkNotMe && row.spkName === 'Lee')
  }
  const updated = h.get(digest)
  assert.deepEqual(updated.events.map(e => [e.from, e.to]), [[1, 2], [3, 3], [4, 5]])
  assert.deepEqual(h.get('stars.json').slice(1).map(s => [s.from, s.to]), [[1, 2], [3, 3], [4, 5]])
  assert.equal(updated.items[0].rowId, current[0].id)
  assert.equal(h.get('items.json')[1].rowId, current[0].id)
  assert.equal(updated.extra, 'opaque')
  assert.deepEqual(updated.doneIds, [97])
  assert.equal(updated.hints[0].lineId, 4)
  h.put(tx, lines(current.concat(withIndex(3))))
  assert.equal(h.Redo.undo(h.ctx).ok, true)
  assert.deepEqual(h.readRows(), h.rows.concat(withIndex(3)))
  for (const name of [digest, 'items.json', 'todos_state.json', 'stars.json']) {
    assert.deepEqual(h.get(name), JSON.parse(h.original[path(name)]))
  }
  assert.equal(h.files.has(path(snapshot)), false)
})

test('部分录音也按完整 WAV 预估并归位。多次重转不会把第一句的延迟反复加到时间轴', async () => {
  const h = fixture()
  const g = h.rows[0]
  const first = { ...g, id: g.id + '#1', startMs: stamp + 250, durMs: 1000, textManual: false }
  const second = { ...g, id: g.id + '#2', startMs: stamp + 2000, durMs: 1500 }
  h.put(tx, lines([first, second]))
  const e = { ...oneEvent(0, first) }
  h.put(digest, { events: [e], items: [] })
  assert.equal(h.Redo.estimate(h.ctx, day, [e], 'transcribe').editedLines, 1)
  const r = await h.Redo.run(h.ctx, day, [e], 'transcribe', stage)
  assert.equal(r.ok, true)
  assert.deepEqual(h.readRows().map(row => row.startMs), [stamp, stamp + 2000])
  assert.equal(h.Redo.undo(h.ctx).ok, true)
  assert.deepEqual(h.readRows(), [first, second])
})

test('分开整理不连续的选择，使用整天行号、指定模型和最新追加行，撤销也还原归档', async () => {
  const h = fixture()
  const seen = []
  h.model.run = async (_ctx, rows, _day, todos, ignored, marks, persist, llm, tracked, projected) => {
    seen.push({ count: rows.length, persist, llm, size: projected.length })
    if (seen.length === 1) h.put(tx, lines(h.rows.concat(withIndex(3))))
    const i = projected.findIndex(r => r.id === rows[0].id)
    return { events: [{ ...oneEvent(i, rows[0]), title: 'updated' + i }],
      items: [{ content: 'new' + i, rowId: rows[0].id, category: 'todo', kind: 'test', due: '', who: '' }] }
  }
  const r = await h.Redo.run(h.ctx, day, [h.events[0], h.events[2]], 'digest', stage,
    { llmProviderId: 'personal' })
  assert.equal(r.ok, true, r.error)
  assert.deepEqual(seen, Array(2).fill({ count: 1, persist: false, llm: 'personal', size: 3 }))
  assert.deepEqual(h.get(digest).events.map(e => e.title), ['updated0', 'Title 1', 'updated2'])
  assert.deepEqual(h.get('items.json').filter(x => x.day === day).map(x => x.content), ['item1', 'new0', 'new2'])
  assert.equal(h.get('stars.json').find(x => x.title === 'updated0').at, stamp)
  assert.equal(h.Redo.undo(h.ctx).ok, true)
  assert.deepEqual(h.readRows(), h.rows.concat(withIndex(3)))
  assert.deepEqual(h.get('items.json'), JSON.parse(h.original[path('items.json')]))
})

test('已处理待办和状态不会被模型的新措辞覆盖。之后用户确认新待办则禁止撤销', async () => {
  const h = fixture()
  h.model.run = async () => ({
    events: h.events, items: h.get(digest).items.map((item, i) => ({ ...item, content: 'new' + i }))
  })
  const r = await h.Redo.run(h.ctx, day, h.events, 'digest', stage)
  assert.equal(r.ok, true, r.error)
  assert.deepEqual(h.get(digest).items.map(x => x.content), ['item1', 'new0', 'new2'])
  assert.equal(h.files.get(path('todos_state.json')), h.original[path('todos_state.json')])
  h.put('todos_state.json', { seeded: true, accepted: [day + '|item1', day + '|new0'] })
  const after = h.get(digest)
  assert.equal(h.Redo.undo(h.ctx).ok, false)
  assert.deepEqual(h.get(digest), after)
})

test('合并按语言组装输入并继承最早标星。等候模型时的用户编辑不可被后到的结果覆盖', async () => {
  for (const edit of [false, true]) {
    const h = fixture()
    h.ContentLanguage.use('en-US')
    let sent = ''
    const ask = h.model.ask
    h.model.ask = async (...args) => {
      sent = args[2]
      if (edit) {
        const d = h.get(digest)
        d.events[1].summary = 'new text'
        h.put(digest, d)
      }
      return ask()
    }
    const r = await h.Redo.run(h.ctx, day, h.events.slice(0, 2), 'merge', stage)
    assert.match(sent, /Title: Title 0/)
    assert.match(sent, /Summary: Summary 1/)
    assert.doesNotMatch(sent, /sentence|Title 2|标题/)
    assert.equal(r.ok, !edit, r.error)
    if (edit) {
      assert.equal(h.get(digest).events[1].summary, 'new text')
      assert.equal(h.get(snapshot).title, 'prior')
    } else {
      assert.equal(h.get(digest).events.length, 2)
      assert.equal(h.get('stars.json').find(x => x.title === 'Merged').at, stamp)
      assert.equal(h.Redo.undo(h.ctx).ok, true)
      assert.deepEqual(h.get(digest), JSON.parse(h.original[path(digest)]))
    }
  }
})

test('撤销比较完整摘要和原文，不能把重做后的手改吞掉', async () => {
  for (const changeText of [false, true]) {
    const h = fixture()
    assert.equal((await h.Redo.retranscribeSegments(h.ctx, day, [h.rows[0].id], stage)).ok, true)
    if (changeText) {
      const rows = h.readRows()
      rows[1].text = 'manual'
      h.put(tx, lines(rows))
    } else {
      const d = h.get(digest)
      d.events[1].summary = 'manual'
      h.put(digest, d)
    }
    const after = h.filesNow()
    assert.equal(h.Redo.undo(h.ctx).ok, false)
    assert.equal(h.files.get(path(tx)), after[path(tx)])
    assert.equal(h.files.get(path(digest)), after[path(digest)])
    assert.equal(h.Redo.undoInfo(h.ctx), undefined)
  }
})

test('文件替换中断可回滚，模拟在每一次 rename 后被杀，重启只恢复白名单原文件', () => {
  for (let crash = 1; crash <= 9; crash++) {
    const h = fixture()
    const writes = [tx, digest, 'items.json', 'stars.json', snapshot].map((name, i) => ({ name, text: 'new' + i }))
    h.files.delete(path(snapshot))
    const before = h.filesNow()
    const rename = h.fileIo.renameSync
    let count = 0
    let killed
    h.fileIo.renameSync = (from, to) => {
      rename(from, to)
      if (++count === crash) {
        killed = new Map(h.files)
        throw Error('interrupted')
      }
    }
    assert.throws(() => h.AtomicBatch.commit(h.ctx, day, writes))
    assert.deepEqual(h.filesNow(), before)
    h.files.clear()
    for (const [k, v] of killed) h.files.set(k, v)
    h.RedoJournal.recover(h.ctx)
    h.RedoJournal.recover(h.ctx)
    assert.deepEqual(h.filesNow(), before)
    assert.equal(h.files.has(path('redo-pending/plan.json')), false)
  }
})

test('清理隐私删除对应的快照，损坏的重做清单不得指向沙箱外文件', () => {
  const h = fixture()
  h.put(snapshot, { day, version: 2, at: Date.now() })
  h.RedoJournal.discard(h.ctx, other)
  assert.ok(h.files.has(path(snapshot)))
  h.RedoJournal.discard(h.ctx, day)
  assert.equal(h.files.has(path(snapshot)), false)
  h.put('redo-pending', 'DIR')
  h.put('redo-pending/plan.json', { day, files: [{ name: '../unrelated', existed: false }] })
  h.put('../unrelated', 'untouched')
  assert.throws(() => h.RedoJournal.recover(h.ctx), /redo_invalid_path/)
  assert.equal(h.files.get(path('../unrelated')), 'untouched')
})

test('记忆页保留本机合并且不加载模型，陈旧撤销按钮不能撤销后来另一笔重做', async () => {
  const h = fixture()
  h.model.load = () => assert.fail('local merge cannot read model settings')
  h.model.ask = () => assert.fail('no remote calls')
  const r = await h.Redo.run(h.ctx, day, h.events.slice(0, 2), 'merge', stage, { localMerge: true })
  assert.deepEqual(h.get(digest).events[0].rowIds,h.rows.slice(0,2).map(r=>r.id))
  assert.equal(r.ok, true)
  assert.equal(h.get(digest).events[0].summary, 'Summary 0；Summary 1')
  assert.equal(h.Redo.undo(h.ctx, r.undoAt - 1).ok, false)
  assert.equal(h.Redo.undo(h.ctx, r.undoAt).ok, true)
})

test('面板仅提供可用来源，只给出展示字段，缺少配置或原声全部过期时不能开始', () => {
  const a = { name: 'llm', model: 'abc', id: 'one', enabled: true, apiKey: 'synthetic', baseUrl: 'mock' }
  const b = { ...a, id: 'off', enabled: false }
  const h = fixture()
  h.asr.current = () => 'local'
  h.asr.ready = (_ctx, id) => id !== 'doubao'
  const choice = arkts('features/redo/RedoChoices', ['modelChoices', 'speechChoices', 'canRedo', 'LOCAL_MERGE'], {
    ...h, Providers: { load() {}, items: [a, b], ordered: () => [a] },
    OfficialAccount:{get:()=>({accepted:true,wallet:{revision:1},selected:()=>false,paused:()=>false})},OFFICIAL_MODEL:'service:taosheng',
    ASR_LOCAL: 'local', ASR_OFFICIAL: 'official', ASR_DOUBAO: 'doubao', ASR_CUSTOM: 'custom',
    REDO_DIGEST: 'digest', REDO_TRANS: 'transcribe', REDO_MERGE: 'merge', REDO_TRANS_DIGEST: 'both'
  })
  const speech = choice.speechChoices({})
  const models = choice.modelChoices({}, true, true)
  assert.equal(models.find(x => x.current).id, choice.LOCAL_MERGE)
  assert.doesNotMatch(json(models), /apiKey|baseUrl|synthetic/)
  assert.equal(speech.find(x => x.current).id, 'local')
  const est = { lines: 3, events: 2, parts: 2, expiredParts: 1 }
  const ready = (scope, asr, llm) => choice.canRedo(scope, est, speech, asr, models, llm)
  assert.equal(ready('both', 'local', 'one'), true)
  assert.equal(ready('both', 'local', 'off'), false)
  assert.equal(ready('transcribe', 'doubao', ''), false)
  assert.equal(ready('transcribe', 'local', ''), true)
  assert.equal(ready('transcribe', 'official', ''), true)
  est.expiredParts = 2
  assert.equal(ready('both', 'local', 'one'), false)
  assert.equal(ready('digest', '', 'one'), true)
  est.mergeReason = 'gap'
  assert.equal(ready('merge', '', 'one'), false)
})

test('读取损坏的归档、写入磁盘已满或无意义的模型回复，都不覆盖原记录', async () => {
  for (const fault of ['full', 'bad-archive', 'blank', 'invalid-tx']) {
    const h = fixture()
    if (fault === 'full') h.AtomicFile.writeText = () => { throw Error('no space') }
    if (fault === 'bad-archive') h.put('items.json', '{')
    if (fault === 'invalid-tx') h.put(tx, lines(h.rows) + '{')
    if (fault === 'blank') h.model.ask = async () => ({ content: '{"merged":{}}' })
    const before = h.filesNow()
    assert.equal((await h.Redo.run(h.ctx, day, h.events, 'merge', stage)).ok, false)
    assert.deepEqual(h.filesNow(), before)
  }
})

test('文件重转保留来源标记，培训类型传到单次转写，不套用同时间的现场模式', async () => {
  const h = fixture()
  Object.assign(h.rows[0], {importId:'1798387200001', importKind:'training'})
  h.put(tx,lines(h.rows))
  const transcribe = h.asr.transcribe
  const calls = []
  h.asr.transcribe = async (...args) => { calls.push(args.slice(2)); return transcribe(...args) }
  const out = await h.Redo.retranscribeSegments(h.ctx, day, [h.rows[0].id], stage)
  assert.equal(out.ok, true, out.error)
  assert.deepEqual(calls, [['local',stamp,'training']])
  for (const line of h.readRows().slice(0,2)) {
    assert.equal(line.importId,'1798387200001')
    assert.equal(line.importKind,'training')
  }
})

test('重做只送选中成员，撤销不吞掉夹在中间的其他原话',async()=>{
  const h=fixture()
  const e={...h.events[0],rowIds:[h.rows[0].id,h.rows[2].id],to:3,endMs:h.events[2].endMs}
  h.put(digest,{events:[e],items:[]})
  const seen=[]
  h.model.run=async(_,rows)=>{
    seen.push(...rows.map(r=>r.id))
    return {events:[{...e,title:'新事件'}],items:[]}
  }
  const r=await h.Redo.run(h.ctx,day,[e],'digest',stage)
  assert.equal(r.ok,true,r.error)
  assert.deepEqual(seen,e.rowIds)
  assert.deepEqual(h.get(digest).events[0].rowIds,e.rowIds)
  assert.equal(h.Redo.undo(h.ctx).ok,true)
  assert.deepEqual(h.get(digest).events[0].rowIds,e.rowIds)
})
