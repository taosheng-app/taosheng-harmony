import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { randomBytes } from 'node:crypto'
import { harness, work, read, write } from './backup_host.mjs'
import { fixture, secret } from './backup_fixture.mjs'

function setup(t) {
  const h=harness(), src=work(t), ctx={filesDir:work(t),cacheDir:work(t)}
  const zip=work(t)+'/out.zip'
  const dirs=()=>fs.readdirSync(ctx.cacheDir)
  h.Backup.localSnapshot=async()=>({ok:true,zipPath:src+'/snap.zip'})
  write(ctx.filesDir,'digest/2019-01-01.json','unchanged')
  return {h,ctx,src,zip,dirs}
}

test('shared encrypted preview checks the typed password, discloses scope and stages only the approved selection',async t=>{
  const {h,ctx,src,zip,dirs}=setup(t)
  fixture(h,src)
  await h.PortableBackup.write(src,work(t)+'/export',zip,secret)
  assert.equal((await h.BackupHistory.inspect(ctx,zip)).error,'locked')
  h.AppFlags.backupPassphrase=secret
  const wrong=await h.BackupHistory.inspect(ctx,zip,'incorrect')
  assert.equal(wrong.error,'password')
  assert.deepEqual(dirs(),[])
  const decoded=await h.BackupHistory.inspect(ctx,zip,secret)
  assert.equal(decoded.error,'')
  assert.equal(decoded.converted.events,1)
  assert.equal(decoded.converted.transcripts,2)
  assert.equal(decoded.converted.items,5)
  assert.equal(decoded.deleted,1)
  assert.equal(decoded.hasSecrets,true)
  assert.equal(decoded.encrypted,true)
  assert.equal(fs.existsSync(ctx.filesDir+'/before-restore/pending.json'),false)
  fs.unlinkSync(zip)
  const staged=await h.BackupHistory.restore(ctx,decoded)
  assert.equal(staged.staged,true)
  assert.deepEqual(dirs(),[])
  assert.equal(fs.existsSync(ctx.filesDir+'/before-restore/pending-tree/providers.json'),false)
  assert.equal(fs.readFileSync(ctx.filesDir+'/digest/2019-01-01.json','utf8'),'unchanged')
  assert.equal(read(ctx.filesDir,'before-restore/pending.json').replaceSecrets,false)
})

async function native(t,h,src,zip,pass) {
  const line='transcripts/2026-12-26.jsonl'
  write(src,line,'record')
  const files=[{path:line,sha256:h.fileHash(src+'/'+line),size:6}]
  write(src,'manifest.json',{format:1,files,createdAt:1})
  const plain=pass?work(t)+'/plain.zip':zip
  await h.writeZip(src,[line,'manifest.json'],plain)
  if(pass) h.BackupCrypto.encryptFile(plain,zip,pass)
  return line
}
test('encrypted native file can be picked before entering its password and cancelled without residue',async t=>{
  const {h,ctx,src,zip,dirs}=setup(t)
  await native(t,h,src,zip,secret)
  const picked=await h.BackupHistory.copyPickedToLocal(ctx,zip)
  assert.equal((await h.BackupHistory.inspect(ctx,picked)).error,'locked')
  const ready=await h.BackupHistory.inspect(ctx,picked,secret)
  assert.equal(ready.error,'')
  assert.equal(ready.encrypted,true)
  assert.equal(ready.files,1)
  assert.equal(dirs().length,2)
  h.removeSession(ctx,ctx.cacheDir)
  assert.equal(dirs().length,2)
  h.removeStaleSessions(ctx)
  assert.deepEqual(dirs(),[])
  assert.equal(fs.existsSync(ctx.filesDir+'/before-restore/pending.json'),false)
})

for(const failure of ['snapshot','manifest','changed']) test(failure+' failure discards the preview without staging',async t=>{
  const {h,ctx,src,zip,dirs}=setup(t)
  const line=await native(t,h,src,zip,'')
  const ready=await h.BackupHistory.inspect(ctx,zip)
  assert.equal(ready.error,'')
  if(failure==='snapshot') h.Backup.localSnapshot=async()=>({ok:false})
  if(failure==='manifest') write(ready.tree,'manifest.json',{files:[]})
  if(failure==='changed') write(ready.tree,line,'altered')
  assert.equal((await h.BackupHistory.restore(ctx,ready)).ok,false)
  assert.deepEqual(dirs(),[])
  assert.equal(fs.existsSync(ctx.filesDir+'/before-restore/pending.json'),false)
  assert.equal(fs.existsSync(ctx.filesDir+'/before-restore/pending-tree'),false)
  assert.equal(fs.readFileSync(ctx.filesDir+'/digest/2019-01-01.json','utf8'),'unchanged')
})

test('multi-block crypto, failed authentication and short picker reads leave no usable partial output',async t=>{
  const {h,ctx,src,zip,dirs}=setup(t)
  const path=src+'/input', out=src+'/plain'
  fs.writeFileSync(path,randomBytes(1024*1024+19))
  h.BackupCrypto.encryptFile(path,zip,secret)
  h.BackupCrypto.decryptFile(zip,out,secret)
  assert.equal(h.fileHash(path),h.fileHash(out))
  fs.unlinkSync(out)
  const bytes=fs.readFileSync(zip)
  bytes[90000]^=1
  fs.writeFileSync(zip,bytes)
  assert.throws(()=>h.BackupCrypto.decryptFile(zip,out,secret))
  assert.deepEqual(fs.readdirSync(src),['input'])
  const readBlock=h.fileIo.readSync
  h.fileIo.readSync=(fd,buf,opts)=>opts.offset?0:readBlock(fd,buf,opts)
  await assert.rejects(()=>h.BackupHistory.copyPickedToLocal(ctx,zip),/restore_copy/)
  assert.deepEqual(dirs(),[])
})

test('remote index names cannot select an external path or inject a query',async t=>{
  const {h,ctx}=setup(t)
  for(const name of ['../r.zip','x?z.zip','/file.zip','x/y.zip','..\\a.zip','x#y.zip','a.zip.bad']) {
    assert.equal(await h.BackupHistory.fetch(ctx,name),'')
  }
  for(const name of ['resound-inc-2026-02-02-1109-10303-abc01def.zip.enc','resound-full-old.zip']) {
    assert.equal(h.backupName(name),true)
  }
})
