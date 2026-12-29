import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { harness, idle, rules, root } from './import_harness.mjs'
import { arkts } from './arkts.mjs'
import { promptHarness } from './prompt_harness.mjs'

function scenario() {
  const h = harness(), { PromptPack, ContentLanguage, ctx } = promptHarness()
  const sent = []
  const requests = []
  const Digest = {
    load: () => true,
    async run(_ctx, rows, day, _todos, _ignored, marks, persist, provider, tracked, dayRows) {
      assert.equal(marks.length, 0)
      assert.equal(persist, false)
      assert.equal(dayRows, rows)
      sent.push(...rows.map(r => r.text))
      return { events: [{ points: ['P'], title: 'Topic', scene:'', summary: 'Checked', people: [] }], items: [] }
    },
    async ask(_ctx, system, user) {
      requests.push({ system, user })
      return { provider: 'test', content: JSON.stringify({ topic: 'Exhibit', conclusion: 'Approved',
        points: ['p'], mine: ['Confirm'], homework: ['Read'], summary: 'Exhibit today' }) }
    }
  }
  const cryptoFramework = {
    createMd() {
      const hash = createHash('sha256')
      return { updateSync: blob => hash.update(blob.data), digestSync: () => ({ data: hash.digest() }) }
    }
  }
  h.AtomicFile.encodeUtf8 = str => new TextEncoder().encode(str).buffer
  const Stars = { listOf: () => [], spansOf: () => [], covers: () => false }
  Object.assign(h, { PromptPack, ContentLanguage, ctx, sent, requests, Digest, DigestRun:{ running:false }, cryptoFramework,
    util:{TextEncoder:{create:()=>({encodeInto: s=>new TextEncoder().encode(s)})}},
    KIND_NORMAL: 'Normal', KIND_TRAINING:'Training', KIND_CALL:'Call', KIND_MEETING:'Meeting', Stars })
  for (const [module, names] of Object.entries({
    'recordings/RecordingFile':['recordingFile'], TopicDigest:['TopicDigest','fieldsOf'], AudioProtection:['AudioProtection'],
    'imports/NotesFingerprint':['notesFingerprint'],
    'imports/ImportRecords':['ImportRecords','groupId','settled'],
    'imports/ImportNotes':['ImportNotes'],
    AudioImport:['receiveRecordings']
  })) Object.assign(h, arkts('core/' + module, names, h))
  return h
}

const when = new Date(2025, 1, 2, 9, 0).getTime()
const choice = { kind: 'meeting', source: 'local', organize: false }
const uri = n => 'file://docs/private-party-' + n + '.wav'

async function confirmed(h) {
  const { ctx, ImportManager: m } = h
  h.write(uri(1),'a')
  h.write(uri(2),'b')
  const chosen = await h.receiveRecordings(ctx, [uri(1),uri(2),uri(3),uri(1)])
  assert.equal(chosen.failed.length, 1)
  assert.equal(chosen.duplicates.length, 1)
  const times = chosen.added.map((id, n) => ({ id, startMs: when + n*30000, durationMs: 1e9 }))
  assert.throws(() => m.confirmBatch(ctx, [...times,times[1]], choice, true), /invalid_choice/)
  assert.ok(h.ImportLibrary.load(ctx).every(item => item.state === 'review'))
  m.confirmBatch(ctx, times, choice, true)
  await idle(m)
  const pending = h.SegmentStore.loadPending(ctx)
  assert.equal(pending.length, 4)
  assert.equal(h.ImportRecords.progress(ctx)[0].pending, 2)
  const group = h.ImportRecords.members(h.ImportRecords.progress(ctx),times[0].id)
  assert.equal(group.length, 2)
  return { pending, times, group }
}

async function transcribed(h) {
  const { group, times, pending } = await confirmed(h)
  const day = pending[0].day
  const path = root + '/transcripts/' + day + '.jsonl'
  const rows = pending.map((job,i) => ({ ...job, startMs: job.startMs, durMs: 1000, text: 'file '+i, spkName: '' }))
  rows.push({...rows[0], id:'live', importId: undefined, text: 'do not send live speech'})
  rows.push({...rows[1], id:'other', text:'do not send mismatched id'})
  h.write(path, rows.map(row => JSON.stringify(row)).join('\n')+'\n')
  h.SegmentStore.savePending(h.ctx, [])
  return { group, times, pending, rows, path }
}

test('相差五分钟以内的录音可合组，乱序、嵌套与超出边界分别处理', () => {
  const times = [0, 10, 900000, 1201001].map((startMs, id) => ({ startMs, id, durationMs:id === 0 ? 600000 : 1000 }))
  assert.equal(JSON.stringify(rules.nearbyGroups(times.reverse(), true)), '[[0,1,2],[3]]')
  assert.equal(rules.nearbyGroups(times, false).length, 4)
})

test('导入纪要只使用本组原话，使用实际英文提示词，不发送文件名，删除时取消衍生内容', async () => {
  const h = scenario()
  const { group, times, rows } = await transcribed(h)
  h.ContentLanguage.use('en-US')
  const ctx = h.ctx
  const own = h.ImportRecords.rows(ctx, group)
  assert.equal(own.length, 4)
  h.ImportNotes.tick(ctx)
  await idle({busy:()=>h.ImportNotes.running})
  assert.equal(h.sent.length, 0)
  h.ImportNotes.request(ctx,times[0].id,'meeting')
  await idle({busy:()=>h.ImportNotes.running})
  assert.deepEqual(h.sent, ['file 0','file 1','file 2','file 3'])
  assert.equal(h.requests.length, 1)
  assert.match(h.requests[0].system, /explicit decisions only/)
  assert.doesNotMatch(h.requests[0].user, /private-party-/)
  assert.match(h.ImportRecords.load(ctx,group,own).summary, /Conclusions — Approved/)
  h.ImportRecords.forget(ctx,rows,[false,true])
  assert.equal(h.ImportRecords.load(ctx,group,own), undefined)
})

test('生成途中删除或编辑原话，迟到的模型回复不能恢复旧纪要', async () => {
  for (const edit of [true,false]) {
    const h = scenario()
    const { group, times, path, rows } = await transcribed(h)
    const ask = h.Digest.ask
    h.Digest.ask = async (...args) => {
      if (edit) h.write(path,h.files.get(path).replace('file 2','updated 2'))
      else h.ImportRecords.forget(h.ctx, rows, [true])
      return ask(...args)
    }
    h.ImportNotes.request(h.ctx,times[1].id,'meeting')
    await idle({busy:()=>h.ImportNotes.running})
    assert.equal(h.requests.length, 1)
    assert.equal(h.files.has(root+'/import-notes/'+times[0].id+'.json'),false)
    assert.ok(h.ImportLibrary.load(h.ctx).every(x=>!x.organize))
  }
})

test('简繁英纪要共用字段顺序，必填项缺失时不接受模型结果', async () => {
  const h = scenario()
  const digest = { events:[{title: 'T',summary:'S',points:[],people:[]}],items:[] }
  for (const tag of ['zh-Hans','zh-Hant','en-US']) {
    const pack = new h.PromptPack(h.ctx,tag)
    for (const kind of ['Meeting','Training','Call','Normal']) {
      const out = await h.TopicDigest.compose(h.ctx,{id:1,kind,name:''},digest,'',pack)
      assert.equal(out.provider,'test')
      assert.ok(out.summary)
      if (kind === 'Meeting') assert.equal(out.sections.map(s=>s.key).join(','),'topic,conclusion,points,decisions,actions,people')
    }
  }
  h.Digest.ask = async () => ({provider:'test',content:'{"topic":"No conclusion"}'})
  assert.equal(await h.TopicDigest.compose(h.ctx,{id:1,kind:'Meeting',name:''},digest,'',new h.PromptPack(h.ctx)),undefined)
})

test('定向重试不会重新发出别的录音，删除本机副本保护待转、星标和同一天的其它来源', async () => {
  const h = scenario()
  const { pending, times } = await transcribed(h)
  const failed = root+'/asr_failed.jsonl'
  h.write(failed, [pending[0],pending[3]].map(x=>JSON.stringify(x)).join('\n'))
  assert.throws(()=>h.ImportRecords.deleteAudio(h.ctx,times[0].id),/in_use/)
  const restored = h.AsrQueue.retryFailed(h.ctx,[],times[0].id)
  assert.equal(restored.length,1)
  assert.equal(restored[0].id,pending[0].id)
  assert.equal(JSON.parse(h.files.get(failed)).id,pending[3].id)
  h.SegmentStore.savePending(h.ctx,[])
  h.Stars.covers = (_stars, start) => start === pending[1].startMs
  assert.equal(h.ImportRecords.deleteAudio(h.ctx,times[0].id),1)
  assert.equal(h.files.has(pending[0].path),false)
  for(const item of pending.slice(1)) assert.equal(h.files.has(item.path),true)
  assert.equal(h.files.has(uri(1)),true)
})

test('换机备份只交付已完成记录，保留目标设备的接收箱，不把整理意图、目录地址或传输队列带去新设备', async () => {
  const h = scenario()
  const {ImportArchive} = arkts('core/imports/ImportArchive',['ImportArchive'],h)
  const {BackupScope} = arkts('core/BackupScope',['BackupScope'],h)
  const {times} = await transcribed(h)
  h.ImportLibrary.update(h.ctx,times[0].id, item=>{
    item.arbitrary='file://secret/path'
    item.folderId='1234'
    item.organize=true
  })
  h.write(uri(4),'d')
  const {entry} = await h.ImportManager.receive(h.ctx,uri(4))
  const archive = ImportArchive.exportHistory(h.ctx)
  assert.equal(JSON.parse(archive).records.length,2)
  assert.doesNotMatch(archive,/secret|organize":true|private-party-4/)
  assert.ok(JSON.parse(archive).records.every(item=>!item.folderId && !item.organize))
  h.ImportLibrary.save(h.ctx,[entry])
  const merged = JSON.parse(ImportArchive.mergeHistory(h.ctx,archive))
  assert.equal(merged.records.length,3)
  assert.equal(merged.records[0].state,'review')
  const invalid = JSON.parse(archive)
  invalid.records[0].state='queued'
  assert.throws(()=>ImportArchive.mergeHistory(h.ctx,JSON.stringify(invalid)),/unreadable/)
  for (const path of ['asr_pending.json','asr_failed.jsonl','import-folders.json',
    'import-pending/plan.json','import-inbox/1/source','import-library.json.bak','import-notes/partial.json.tmp']) {
    assert.equal(BackupScope.deviceQueue(path),true,path)
    assert.equal(BackupScope.shouldCollect(path,true),false,path)
  }
  assert.equal(BackupScope.shouldCollect('import-library.json',true),true)
  assert.equal(BackupScope.shouldCollect('import-notes/1798387200001.json',true),true)
})
