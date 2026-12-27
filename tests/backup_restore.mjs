import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { harness, work, read, write } from './backup_host.mjs'

const line = 'transcripts/2026-12-27.jsonl'
const stale = 'digest/2026-12-25.json'
const old = { backupPassphrase:'local-only', oldSetting:42, autoDigestLast:'2010', enabled:true }
const fresh = { prefs:{oldSetting:12, newSetting:false, backupPassphrase:'never-import'} }

function setup(t) {
  const h = harness(), dir = work(t), input = work(t)
  const ctx = {filesDir:dir}
  const values = {...old}
  const prefs = {
    getAllSync:()=>({...values}), putSync:(k,v)=>{values[k]=v}, hasSync:key=>Object.hasOwn(values,key),
    getSync:key=>values[key], deleteSync:key=>{delete values[key]}, flush:async()=>{}
  }
  h.preferences.getPreferencesSync = () => prefs
  write(dir,line,'local')
  write(dir,stale,'existing digest')
  write(dir,'providers.json','local-provider')
  write(dir,'local_secrets.json','private')
  const payload = {
    [line]:'restored',
    'things.json':'new',
    'providers.json':'new-provider',
    'local_secrets.json':'do-not-restore',
    'settings.json':fresh
  }
  const stage = (replace = false,portable = true)=>{
    const files = []
    for (const [path,data] of Object.entries(payload)) {
      write(input,path,data)
      files.push({path,sha256:h.fileHash(input+'/'+path)})
    }
    write(input,'manifest.json',{files,encrypted:true,createdAt:123456789})
    return h.RestorePending.stage(ctx,input,dir+'/snapshot.zip',false,true,replace,files.length,true,portable)
  }
  const apply = ()=>h.RestorePending.applyAtStartup(ctx)
  const raw = rel=>fs.readFileSync(dir+'/'+rel,'utf8')
  const unchanged = ()=>{
    assert.equal(raw(line),'local')
    assert.equal(raw('providers.json'),'local-provider')
    assert.equal(raw('local_secrets.json'),'private')
    assert.equal(raw(stale),'existing digest')
    assert.equal(fs.existsSync(dir+'/things.json'),false)
    assert.deepEqual(values,old)
  }
  return {h,ctx,dir,input,payload,stage,apply,prefs,values,raw,unchanged}
}

test('startup applies portable history once, preserves private files, active imports and device settings',async t=>{
  const {h,ctx,dir,payload,stage,apply,values,raw} = setup(t)
  const id = '1798387200001'
  h.ImportRecords.progress = ()=>[{entry:{id,state:'imported',organize:true,groupId:id},pending:1,failed:0}]
  const live = 'import-notes/'+id+'.json'
  payload[live]='never replace'
  payload['import-library.json']={version:1,records:[]}
  payload['before-restore/pending.json']='do not replace'
  payload['segments/index.jsonl']='foreign audio paths'
  payload['import-pending/'+id+'/source.wav']='foreign'
  for (const rel of [live,'segments/index.jsonl','import-pending/'+id+'/source.wav','voiceprint/speakers.json',
    'sleep/1/clip.aac','unknown/device-local.json','backups/test.zip','import-folders.json','prompts/digest.md']) {
    write(dir,rel,'untouched')
  }
  const desc = stage()
  assert.throws(()=>stage(),/restore_already_pending/)
  assert.equal(await apply(),'applied')
  assert.equal(raw(line),'restored')
  assert.equal(raw('things.json'),'new')
  assert.equal(raw('providers.json'),'local-provider')
  assert.equal(raw('local_secrets.json'),'private')
  assert.equal(values.backupPassphrase,old.backupPassphrase)
  assert.equal(values.autoDigestLast,'')
  assert.equal(values.lastBackupAt,123456789)
  assert.equal(values.newSetting,false)
  assert.equal(read(dir,'import-library.json').records[0].id,id)
  for (const rel of [live,'segments/index.jsonl','import-pending/'+id+'/source.wav','voiceprint/speakers.json',
    'sleep/1/clip.aac','unknown/device-local.json','backups/test.zip','import-folders.json','prompts/digest.md']) {
    assert.equal(raw(rel),'untouched')
  }
  assert.equal(fs.existsSync(dir+'/'+stale),false)
  assert.equal(fs.existsSync(dir+'/before-restore/tx-'+desc.id+'/original'),false)
  assert.equal(h.RestorePending.lastRestoreStatus(ctx).kind,'done')
  assert.equal(await apply(),'')
})

for (const failure of ['copy','flush','commit']) test('rollback on '+failure+' restores preferences, private config, deleted and created files',async t=>{
  const {h,ctx,dir,stage,apply,prefs,unchanged} = setup(t)
  const desc = stage(true)
  if (failure === 'copy') h.fileIo.copyFileSync = (src,dst)=>{
    fs.copyFileSync(src,dst)
    if (dst.endsWith('things.json')) throw Error('interrupted write')
  }
  if (failure === 'flush') {
    let count = 0
    prefs.flush = async()=>{ if (++count===1) throw Error('write fault') }
  }
  if (failure === 'commit') h.fileIo.renameSync = (src,dst)=>{
    if (dst.endsWith('journal.json') && JSON.parse(fs.readFileSync(src,'utf8')).phase==='committed') throw Error('fail to commit')
    fs.renameSync(src,dst)
  }
  assert.equal(await apply(),'failed-rolledback')
  unchanged()
  assert.equal(read(dir,'before-restore/tx-'+desc.id+'/journal.json').phase,'rolledback')
  assert.equal(h.RestorePending.lastRestoreStatus(ctx).kind,'failed')
  assert.equal(await apply(),'')
})

for (const rel of ['manifest.json',line]) test('modified '+rel+' in pending tree fails before any writes',async t=>{
  const {dir,stage,apply,unchanged} = setup(t)
  stage()
  write(dir,'before-restore/pending-tree/'+rel,'changed')
  assert.equal(await apply(),'failed-validation')
  unchanged()
})

test('failed rollback blocks writes until next launch and keeps enough information to recover',async t=>{
  const {h,ctx,dir,stage,apply,prefs,unchanged} = setup(t)
  const desc = stage(true)
  prefs.flush = async()=>{throw Error('disk full')}
  await assert.rejects(apply(),/disk full/)
  const tx = dir+'/before-restore/tx-'+desc.id
  assert.equal(h.RestoreJournal.loadLatestApplying(ctx).phase,'applying')
  fs.renameSync(tx+'/journal.json',tx+'/journal.json.bak')
  fs.unlinkSync(dir+'/before-restore/pending.json')
  prefs.flush = async()=>{}
  assert.equal(await apply(),'rolledback-stuck')
  unchanged()
  assert.equal(fs.existsSync(tx+'/original'),false)
})

test('crash before commit undoes partial writes and replays from the verified source',async t=>{
  const {h,ctx,dir,stage,apply,raw} = setup(t)
  const desc = stage(true)
  const plan = await h.planRestore(ctx,dir+'/before-restore/pending-tree',desc)
  const jr = h.RestoreJournal.begin(ctx,plan.journal)
  jr.saveOriginal(dir,line)
  write(dir,line,'interrupted')
  jr.saveOriginal(dir,stale)
  write(dir,'things.json','interrupted')
  assert.equal(await apply(),'applied')
  assert.equal(raw(line),'restored')
  assert.equal(raw('things.json'),'new')
  assert.equal(raw('providers.json'),'new-provider')
  assert.equal(raw('local_secrets.json'),'private')
  assert.equal(await apply(),'')
})

test('cleanup fault after commit never replays the recovery or overwrites later edits',async t=>{
  const {h,dir,stage,apply,raw} = setup(t)
  stage()
  h.fileIo.unlinkSync = p=>{
    if (p.endsWith('/pending.json')) throw Error('blocked')
    fs.unlinkSync(p)
  }
  assert.equal(await apply(),'applied')
  write(dir,line,'later addition')
  h.fileIo.unlinkSync=fs.unlinkSync
  assert.equal(await apply(),'applied')
  assert.equal(raw(line),'later addition')
  assert.equal(await apply(),'')
})

test('merged recovery uses the delta manifest and confines file operations to its own tree',t=>{
  const h = harness(), base = work(t), delta = work(t), out = work(t)
  write(base,'manifest.json',{format:1})
  write(base,line,'old')
  write(base,stale,'obsolete')
  write(delta,'manifest.json',{format:2})
  write(delta,line,'new')
  h.BackupDelta.merge(base,delta,[line],[stale],out)
  assert.equal(read(out,'manifest.json').format,2)
  assert.equal(fs.readFileSync(out+'/'+line,'utf8'),'new')
  assert.equal(fs.existsSync(out+'/'+stale),false)
  for (const bad of ['../bad','a/../b','manifest.json',line]) {
    assert.throws(()=>h.BackupDelta.merge(base,delta,[line],[bad],out),/invalid_delta/)
  }
})
