import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'
import { context as ctx, harness, idle, rules } from './import_harness.mjs'

const folderRules = arkts('core/imports/FolderRules', [
  'countFolder', 'stable', 'expandHistory', 'refreshedAudio', 'newestFirst'
], rules)
const day = 86400000, uri = 'file://docs/Recordings'
const choice = { source: 'local', kind: 'meeting', organize: false }
function audio(name, at) {
  return { name, size: 1, modified: 1756100000000, startMs: at, durationMs: 2000,
    firstSeen: at, state: '', existing: false, linkedId: '' }
}

function source(targets=[]) {
  const h = harness(), seen = [], store = [], filePath = '/recordings'
  let permission = false
  const adapter = {
    supported: () => true, path: async () => filePath, folderName: () => 'Recordings',
    async persist(u) { assert.equal(u, uri); permission = true; seen.push('persist') },
    async activate(u) { if (u !== uri || !permission) throw Error('revoked'); seen.push('read') },
    async deactivate() { seen.push('close') },
    async revoke() { permission = false; seen.push('revoke') },
    async child(p, name) { return p + '/' + name },
    async list(path, folder, preview) {
      return store.map(item => folderRules.refreshedAudio({...item},
        folder.files.find(old => old.name === item.name), folder.added, folder.history, Date.now(), preview))
    }
  }
  const { FolderWatch: watch } = arkts('core/imports/FolderWatch', ['FolderWatch'], {
    ...h, ...folderRules, RecordingFolders: adapter, MediaBudget: {deferScan:()=>false},
    BackupLocation: {current:()=> "file://backup"},
    ChannelStore: class { usesFolder(uri) { return targets.includes(uri) } },
    setTimeout: () => 1, clearTimeout: () => {}
  })
  return { ...h, watch, adapter, store, seen, folder: () => watch.all(ctx)[0],
    add(name, age, value) { store.push(audio(name, Date.now() - age * day)); h.write(filePath + '/' + name, value) } }
}

test('首次检查只预览。选择近一周时跳过旧文件，手动补转去重，停止后撤销目录授权', async () => {
  const h = source()
  h.add('call_record.wav', 1, 'a')
  h.add('lecture.wav', 20, 'b')
  h.add('old.wav', 60, 'b')
  const before = await h.watch.preview(ctx, uri)
  assert.deepEqual(h.seen, [])
  assert.equal(folderRules.countFolder(before.files,before.added, 'week').total, 1)
  assert.equal(folderRules.countFolder(before.files,before.added, 'month').seconds, 4)
  assert.equal(folderRules.countFolder(before.files,before.added).calls, 1)
  assert.equal(h.ImportLibrary.load(ctx).length, 0)
  await h.watch.add(ctx, before, 'week', choice)
  await idle(h.watch)
  await idle(h.ImportManager)
  assert.deepEqual(h.seen, ['persist','read','close'])
  assert.deepEqual(Array.from(h.folder().files, f => f.state), ['linked','listed','listed'])
  assert.equal(h.ImportLibrary.load(ctx).length, 1)
  await assert.rejects(h.watch.preview(ctx,uri), /same_folder/)
  h.watch.configure(ctx, before.id, 'month', choice)
  await idle(h.watch)
  await idle(h.ImportManager)
  h.watch.queueOne(ctx, before.id, 'old.wav')
  await idle(h.watch)
  assert.equal(h.ImportLibrary.load(ctx).length, 2)
  assert.equal(h.folder().files[2].linkedId, h.folder().files[1].linkedId)
  assert.equal(h.SegmentStore.loadPending(ctx).length, 4)
  await h.watch.remove(ctx,before.id)
  assert.equal(h.seen.at(-1),'revoke')
  assert.equal(h.folder(), undefined)
  assert.equal(h.files.get('/recordings/old.wav'), 'b')
  assert.equal(h.ImportLibrary.load(ctx).length, 2)
})

test('默认既不导入历史文件也不把旧录音改名当成新文件，暂停与授权失效均阻止读取', async () => {
  const h = source()
  h.add('old.wav', 1, 'a')
  const before = await h.watch.preview(ctx,uri)
  await h.watch.add(ctx, before, 'new', choice)
  await idle(h.watch)
  h.add('later.wav', 5, 'b')
  h.watch.tick(ctx,true)
  await idle(h.watch)
  assert.equal(h.folder().files[1].state, 'hidden')
  h.watch.setEnabled(ctx, before.id, false)
  h.watch.tick(ctx,true)
  await idle(h.watch)
  assert.equal(h.seen.filter(s => s === 'read').length, 2)
  await h.adapter.revoke()
  h.watch.setEnabled(ctx,before.id,true)
  await idle(h.watch)
  assert.equal(h.folder().accessible, false)
  assert.equal(h.folder().error, 'import_no_access')
  assert.equal(h.ImportLibrary.load(ctx).length, 0)
})

test('新文件写完两分钟才入队，元数据失真时改从发现时间算', () => {
  const at = Date.now(), added = at - day
  const fresh = folderRules.refreshedAudio({...audio('new.m4a',at),modified:at},undefined,added,'new',at,false)
  assert.equal(fresh.state,'waiting')
  assert.equal(folderRules.stable(fresh, at + 119999), false)
  assert.equal(folderRules.stable(fresh, at + 120000), true)
  const changed = folderRules.refreshedAudio({...fresh,size:2,modified:0},fresh,added,'new',at+day,false)
  assert.equal(folderRules.stable(changed, at+day), false)
  assert.equal(folderRules.stable(changed, at+day+120000), true)
})

test('已用于写入的推送目录不会再次作为导入来源申请长期授权', async()=>{
  const h = source([uri])
  await assert.rejects(h.watch.preview(ctx,uri), /same_folder/)
  assert.deepEqual(h.seen, [])
})

test('已选的备份文件夹不能作为录音监听目录',async()=>{
  const h=source()
  await assert.rejects(h.watch.preview(ctx,'file://backup'), /same_folder/)
  assert.deepEqual(h.seen,[])
})
