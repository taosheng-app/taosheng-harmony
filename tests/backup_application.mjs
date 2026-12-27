import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { application, work, write, read } from './backup_host.mjs'
import { fixture, fileId, secret } from './backup_fixture.mjs'

function device(t) {
  return {filesDir:work(t),cacheDir:work(t)}
}

test('the app exports settled imports and notes again after starting up on a new device',async t=>{
  const h=application(), original=work(t), first=work(t), fresh=device(t)
  fixture(h,original)
  await h.PortableBackup.write(original,first+'/work',first+'/backup.zip','')
  const preview=await h.BackupHistory.inspect(fresh,first+'/backup.zip')
  assert.equal(preview.error,'')
  const prepared=await h.BackupHistory.restore(fresh,preview)
  assert.equal(prepared.err,'')
  assert.equal(h.RestorePending.hasPending(fresh),true)
  assert.equal(await h.RestorePending.applyAtStartup(fresh),'applied')
  assert.equal(await h.RestorePending.applyAtStartup(fresh),'')
  assert.equal(h.ImportRecords.progress(fresh).length,1)
  assert.equal(JSON.parse(h.ImportArchive.exportHistory(fresh)).records[0].id,fileId)
  const dest=work(t)+'/backup.zip'
  fs.writeFileSync(dest,'')
  const result=await h.Backup.exportPackage(fresh,dest)
  assert.equal(result.err,'')
  assert.equal(result.bytes,fs.statSync(dest).size)
  assert.deepEqual(fs.readdirSync(fresh.cacheDir),[])
  const other=device(t)
  const second=await h.BackupHistory.inspect(other,dest)
  assert.equal(second.error,'')
  const imports=read(second.tree,'import-library.json').records
  assert.equal(imports.length,1)
  assert.equal(imports[0].id,fileId)
  assert.equal(read(second.tree,'import-notes/'+fileId+'.json').summary,'检查电池')
  assert.equal(second.converted.items,5)
})

for (const password of ['',secret]) test('daily local full and incremental restore without WebDAV '+(password?'encrypted':'plain'),async t=>{
  const h=application(),ctx=device(t)
  h.AppFlags.backupPassphrase=password
  write(ctx.filesDir,'transcripts/2020-04-01.jsonl',JSON.stringify({text:'abc'.repeat(52000)}))
  const first=await h.Backup.run(ctx)
  assert.equal(first.ok,true,first.err)
  assert.equal(first.incremental,false)
  assert.ok(h.AppFlags.lastBackupAt>0)
  assert.equal(h.BackupCrypto.isEncrypted(first.localPath),!!password)
  assert.equal(fs.existsSync(ctx.filesDir+'/backup-staging'),false)
  h.values.lastBackupAt = h.AppFlags.lastBackupAt
  const same = await h.Backup.run(ctx)
  assert.equal(same.unchanged,true)
  write(ctx.filesDir,'items.json','[]')
  const second=await h.Backup.run(ctx)
  assert.equal(second.ok,true,second.err)
  assert.equal(second.incremental,true)
  const p=await h.BackupHistory.inspect(ctx,second.localPath)
  assert.equal(p.error,'')
  assert.equal(p.incremental,true)
  assert.equal(p.encrypted,!!password)
  const file=read(p.tree,'manifest.json').files.find(x=>x.path==='items.json')
  assert.equal(file.sha256,h.fileHash(p.tree+'/items.json'))
  const staged=await h.BackupHistory.restore(ctx,p)
  assert.equal(staged.err,'')
  assert.equal(h.BackupCrypto.isEncrypted(staged.autoBackup),!!password)
  assert.equal(await h.RestorePending.applyAtStartup(ctx),'applied')
  assert.deepEqual(read(ctx.filesDir,'items.json'),[])
  assert.deepEqual(fs.readdirSync(ctx.cacheDir),[])
})

test('locked credential storage prevents a plaintext fallback for all backup actions',async t=>{
  const h=application(),ctx=device(t),dest=work(t)+'/backup.zip'
  h.AppFlags.backupLocked=true
  fs.writeFileSync(dest,'original')
  assert.equal((await h.Backup.run(ctx)).ok,false)
  assert.equal((await h.Backup.exportPackage(ctx,dest)).ok,false)
  assert.equal(fs.readFileSync(dest,'utf8'),'original')
  assert.deepEqual(fs.readdirSync(ctx.filesDir),[])
})
