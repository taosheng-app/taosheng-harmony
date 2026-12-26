import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { SpeakerEdits } = arkts('core/SpeakerEdits', ['SpeakerEdits'])
const line = (id, spkTag, extra = {}) => ({ id, spkTag, spkName: 'A', spkProfile: 'P2',
  segments: '[{"start":0.5,"end":1.25}]', spkScore: 0.8, text: 'synthetic', ...extra })
const id = 'day_100_1#1'
const lines = [line(id, 'S0'), line('day_100_1#2', 'S1'), line('day_100_1#3', 'S0'),
  line('day_101_1#1', 'S0'), line('day_101_1#2', 0), line('day_101_1#3', '0')]
const jsonl = rows => rows.map(row => JSON.stringify(row)).join('\n') + '\n'
const parse = source => source.trimEnd().split('\n').map(row => JSON.parse(row))

test('按音频内标签分组，数字零标签有效，缺失标签不相互影响', () => {
  const source = jsonl(lines)
  const edits = new SpeakerEdits(source, id)
  assert.equal(edits.count(), 2)
  const result = parse(edits.change('B', true, false, false))
  assert.deepEqual(result.map(x => x.spkName), ['B', 'A', 'B', 'A', 'A', 'A'])
  assert.equal(result[0].spkScore, 0)
  assert.equal(result[0].spkProfile, '')
  assert.equal(result[0].spkManual, true)
  assert.equal(result[0].text, 'synthetic')
  assert.deepEqual(result[1], lines[1])
  assert.equal(new SpeakerEdits(source, lines[4].id).count(), 2)
  for (const missing of ['', null, undefined, '  ']) {
    assert.equal(new SpeakerEdits(jsonl([line(id, missing), line('day_100_1#2', missing)]), id).count(), 1)
  }
})

test('单句改名、未知或不是本人都解除原分组，后续整组改动不能覆盖人工结论', () => {
  for (const [name, notMe] of [['B', false], ['', false], ['', true]]) {
    const edits = new SpeakerEdits(jsonl(lines), id)
    const changes = edits.change(name, true, notMe, true)
    const remaining = new SpeakerEdits(changes, lines[2].id)
    assert.equal(remaining.count(), 1)
    const result = parse(remaining.change('C', true, false, false))
    assert.equal(result[0].spkTag, '')
    assert.equal(result[0].spkName, name)
    assert.equal(result[0].spkManual, true)
    assert.equal(result[0].spkNotMe, notMe)
    assert.equal(result[2].spkName, 'C')
  }
})

test('无法确定唯一目标或文件不完整时不生成输出，其他行保留原格式和字段', () => {
  for (const data of ['', jsonl(lines) + '{', jsonl(lines) + 'null', jsonl(lines.slice(1)),
    jsonl([line(id, 'S0'), line(id, 'S0')]), jsonl([line(id, 'S1'), {}])]) {
    assert.throws(() => new SpeakerEdits(data, id))
  }
  const other = '{ "id":"other", "opaque" : 9223372036854775807 }'
  const data = jsonl(lines) + other
  assert.ok(new SpeakerEdits(data, id).change('B', true, false, true).endsWith(other + '\n'))
})

test('只学选中窗口，短句、边界丢失或重叠不能退回整段音频', () => {
  const pcm = new Float32Array(32000)
  pcm.fill(1, 8000, 20000)
  const sample = extra => new SpeakerEdits(jsonl([line(id, 'S0', extra)]), id).sample(pcm)
  assert.equal(sample().length, 12000)
  assert.ok(sample().every(x => x === 1))
  for (const segments of ['', '[]', '{', '[{}]', '[{"start":0,"end":0.4}]',
    '[{"start":-4,"end":2}]', '[{"start":4,"end":5}]']) assert.equal(sample({ segments }).length, 0)
  assert.equal(sample({ overlap: true }).length, 0)
  const edit = new SpeakerEdits(jsonl(lines), id)
  assert.equal(edit.sample(pcm, 0.5, 0.6).length, 0)
})

function harness() {
  const ctx = { filesDir: 'files' }
  const path = 'files/transcripts/day.jsonl'
  const files = new Map([[path, jsonl(lines)]])
  const state = { writes: 0, cleared: 0, learned: 0, available: true, fail: false }
  const { Labels } = arkts('core/Labels', ['Labels'], {
    SpeakerEdits, hilog: { info() {} }, fileIo: {
      accessSync: p => files.has(p) || p === 'files/segments/day' && state.available,
      listFileSync: () => ['000_100_1.wav']
    },
    AtomicFile: { recover() {}, readText: p => files.get(p), writeText(p, value) {
      if (state.fail) throw Error('disk')
      files.set(p, value)
      if (p === path) state.writes++
    } },
    Voiceprint: { count: () => 0, readWav: () => new Float32Array(32000), addTemplate: (_c, _n, pcm) => {
      assert.equal(state.writes, 1)
      assert.equal(pcm.length, 12000)
      state.learned++
      return '1:1:1'
    } },
    SegmentStore: { dropTranscriptCache() { state.cleared++ } }
  })
  return { state, files, path, label: (allow = true) => Labels.mark(ctx, 'day', id, 'B', -1, -1, false, true, allow) }
}

test('人工标注只写入一次，落盘成功才学习，重复确认不重复学习', () => {
  const { state, label } = harness()
  assert.equal(label().added, 1)
  assert.equal(state.writes, 1)
  assert.equal(state.cleared, 1)
  assert.equal(label().already, true)
  assert.equal(state.learned, 1)
})

test('存储失败不入库，缺少原声时仍可更正原话且不会误报学习成功', () => {
  const { state, label, files, path } = harness()
  state.fail = true
  assert.equal(label().ok, false)
  assert.equal(state.cleared, 0)
  assert.equal(files.get(path), jsonl(lines))
  state.fail = false
  state.available = false
  assert.equal(label(false).ok, false)
  const result = label()
  assert.equal(result.ok, true)
  assert.equal(result.reason, 'seg_missing')
  assert.equal(state.learned, 0)
  assert.equal(state.writes, 1)
})

function updatesHarness() {
  const ctx = { filesDir: 'work' }
  const day = '2026-01-01'
  const path = ctx.filesDir + '/transcripts/' + day + '.jsonl'
  const files = new Map()
  const writes = []
  const { speakerBatch, applySpeakers } = arkts('core/SpeakerUpdates', ['speakerBatch', 'applySpeakers'], {
    SegmentStore: { dropTranscriptCache: key => writes.push('drop-' + key) },
    AtomicFile: { readText: name => files.get(name), writeText: (name, value) => {
      writes.push(name); files.set(name, value)
    } }
  })
  const patches = lines.map(row => ({ ...row, spkName: 'Rejudged', spkScore: 1, spkProfile: 'P9' }))
  const batch = speakerBatch(day, patches)
  return { files, path, day, batch, writes, apply: () => applySpeakers(ctx, batch) }
}

test('后台重认只合并同一行的说话人字段，新增、删除、人工修改与重转写互不覆盖', () => {
  const { files, path, day, batch, writes, apply } = updatesHarness()
  const current = lines.map(row => ({ ...row }))
  current[0].text = 'Edited while computing'
  current[1].spkManual = true
  current[2].spkNotMe = true
  current[3].at = 99
  current[4].durMs = 15
  current.pop()
  current.push(line('new', 'S1'))
  const before = jsonl(current)
  files.set(path, before)
  assert.ok(!JSON.stringify(batch).includes('synthetic'))
  assert.deepEqual({ ...apply() }, { rows: 1, named: 1 })
  assert.equal(files.get(path + '.rejudge.bak'), before)
  const result = parse(files.get(path))
  assert.equal(result[0].text, 'Edited while computing')
  assert.equal(result[0].spkName, 'Rejudged')
  assert.deepEqual(result.slice(1), current.slice(1))
  assert.deepEqual(writes, [path + '.rejudge.bak', path, 'drop-' + day])
  apply()
  assert.equal(writes.length, 3)
})

test('重认结果重复、文件损坏或日期越界时不写入', () => {
  const { files, path, batch, writes, apply } = updatesHarness()
  files.set(path, jsonl(lines) + '{')
  assert.throws(apply)
  files.set(path, jsonl(lines))
  batch.updates.push(batch.updates[0])
  assert.throws(apply)
  batch.updates.pop()
  batch.day = '../2026-01-01'
  assert.throws(apply)
  assert.equal(writes.length, 0)
})

test('声纹档案损坏或其他线程已更新时不以空档案覆盖', () => {
  const files = new Map()
  const ctx = { filesDir: 'work' }
  let version = 1
  const { SpeakerProfile } = arkts('core/SpeakerProfile', ['SpeakerProfile'], {
    hilog: { info() {} },
    AtomicFile: { writeText: (key, value) => files.set(key, value) },
    fileIo: {
      accessSync: p => files.has(p), readTextSync: p => files.get(p),
      statSync: p => ({ ino: version, size: files.get(p).length, mtime: 1 }),
      openSync: () => ({ tryLock() {} }), OpenMode: {}, mkdirSync() {}, closeSync() {},
      renameSync: (src, dst) => { files.set(dst, files.get(src)); files.delete(src); version++ }
    }
  })
  const path = SpeakerProfile.path(ctx)
  files.set(path, '{')
  SpeakerProfile.load(ctx)
  assert.equal(SpeakerProfile.save(ctx), false)
  assert.equal(files.get(path), '{')
  files.set(path, '{"rows":[]}')
  SpeakerProfile.reloadIfChanged(ctx)
  assert.equal(SpeakerProfile.save(ctx), true)
  version++
  assert.equal(SpeakerProfile.save(ctx), false)
})
