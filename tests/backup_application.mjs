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

test('backup destinations isolate local access and require an uploaded full base before cloud deltas',async t=>{
  const h=application(),ctx=device(t)
  h.AppFlags.backupPassphrase=''
  h.AppFlags.cloudBackup=true
  const calls=[]
  const assigned=[]
  h.Settings.saveLastCloudBackupAt=(_,at)=>assigned.push(at)
  let succeed=true
  Object.assign(h.Nutstore,{
    base:'https://example.invalid',account:'fixture',backupRoot:'/t/',password:'example',
    load:()=>{calls.push('load');return true}
  })
  let index=''
  h.cloud.transferBackup=async req=>{
    calls.push(req.url)
    if(req.method==='GET')return {status:index?200:404,text:index,etag:'"index"'}
    if(req.url.endsWith('index.jsonl')){
      if(!succeed)throw Error('network')
      index=Buffer.from(req.body).toString()
    }
    return {status:201,text:'',etag:''}
  }
  write(ctx.filesDir,'transcripts/2020-04-01.jsonl',JSON.stringify({text:'abc'.repeat(52000)}))
  const local=await h.Backup.run(ctx,false)
  assert.equal(local.ok,true,local.err)
  assert.equal(await h.BackupHistory.fetch(ctx,'resound-full-20260412-123456-abcd1234.zip',false),'')
  assert.deepEqual(calls,[])
  const cloud=await h.Backup.run(ctx,true)
  assert.equal(cloud.ok,true,cloud.err)
  assert.equal(cloud.unchanged,false)
  assert.equal(cloud.incremental,false)
  assert.match(cloud.remotePath,/^history\/resound-full-/)
  assert.equal(assigned.length,1)
  write(ctx.filesDir,'items.json','[]')
  calls.length=0
  const next=await h.Backup.run(ctx,false)
  assert.equal(next.incremental,true)
  assert.deepEqual(calls,[])
  succeed=false
  const incomplete=await h.Backup.run(ctx,true)
  assert.equal(incomplete.ok,false)
  assert.equal(incomplete.err,'index_upload')
  assert.equal(assigned.length,1)
  succeed=true
  const delta=await h.Backup.run(ctx,true)
  assert.equal(delta.incremental,true)
  assert.equal(delta.ok,true)
  assert.equal(assigned.length,2)
  assert.equal(h.BackupHistory.readIndex(ctx).length,2)
  h.Nutstore.account='second'
  index=''
  assert.equal(h.BackupHistory.readIndex(ctx).length,0)
  const changed=await h.Backup.run(ctx,true)
  assert.equal(changed.ok,true)
  assert.equal(changed.incremental,false)
  assert.equal(changed.unchanged,false)
  assert.equal(index.trim().split('\n').length,1)
  assert.equal(index.includes(delta.remotePath.split('/').at(-1)),false)
})
