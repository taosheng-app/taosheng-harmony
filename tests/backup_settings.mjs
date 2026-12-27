import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { randomUUID } from 'node:crypto'
import { arkts } from './arkts.mjs'
import { harness, work, write } from './backup_host.mjs'

function storage() {
  const h=harness(), keys=new Map(), values=new Map()
  const Tag={ALIAS:'id',SECRET:'secret',ACCESSIBILITY:'access',RETURN_TYPE:'return'}
  const id=attrs=>Buffer.from(attrs.get('id')).toString()
  const asset={
    Tag, Accessibility:{DEVICE_FIRST_UNLOCKED:1}, ReturnType:{ALL:0},
    addSync:attrs=>keys.set(id(attrs),attrs), querySync:attrs=>keys.has(id(attrs))?[keys.get(id(attrs))]:[],
    removeSync:attrs=>keys.delete(id(attrs))
  }
  const prefs={
    hasSync:key=>values.has(key), putSync:(key,value)=>values.set(key,value),
    getSync:(key,fallback)=>values.get(key)??fallback, deleteSync:key=>values.delete(key),
    getAllSync:()=>Object.fromEntries(values), flush:async()=>{}
  }
  const {BackupPassword}=arkts('core/backup/BackupPassword',['BackupPassword'],{
    asset, AtomicFile:h.AtomicFile, util:{generateRandomUUID:()=>randomUUID()}, Uint8Array
  })
  h.preferences.getPreferencesSync=()=>prefs
  return {BackupPassword,keys,prefs,values,h}
}

test('password rotation verifies protected storage, removes the old value and never exports its reference',async()=>{
  const {BackupPassword,keys,prefs,values,h}=storage()
  prefs.putSync('backupPassphrase','legacy')
  assert.equal(BackupPassword.read(prefs),'legacy')
  assert.equal(await BackupPassword.replace(prefs,'synthetic-测试-2'),true)
  assert.equal(BackupPassword.read(prefs),'synthetic-测试-2')
  assert.equal(values.has('backupPassphrase'),false)
  assert.equal(values.has('backupPassRef'),true)
  const settings=h.BackupScope.exportSettingsJson({})
  assert.equal(settings.includes('backupPass'),false)
  assert.equal(settings.includes('synthetic'),false)
  assert.equal(await BackupPassword.replace(prefs,'another'),true)
  assert.equal(keys.size,1)
  assert.equal(BackupPassword.read(prefs),'another')
  assert.equal(await BackupPassword.replace(prefs,''),true)
  assert.equal(BackupPassword.read(prefs),'')
  assert.equal(keys.size,0)
})

test('password flush failure retains the old secret and a missing asset cannot decrypt or export in plaintext',async()=>{
  const {BackupPassword,keys,prefs}=storage()
  assert.equal(await BackupPassword.replace(prefs,'synthetic'),true)
  let fail=true
  prefs.flush=async()=>{if(fail){fail=false;throw Error('flush')}}
  assert.equal(await BackupPassword.replace(prefs,'replacement'),false)
  assert.equal(BackupPassword.read(prefs),'synthetic')
  assert.equal(keys.size,1)
  keys.clear()
  assert.throws(()=>BackupPassword.read(prefs),/locked/)
})

test('legacy preferences cannot silently opt a device into new tasks, sharing or cloud recording',async t=>{
  const {h,values}=storage()
  const dir=work(t)
  const blocked=['autoStart','autoBackupV2','cloudBackupV1','lastCloudBackupAt','cloudBackupKeep','autoDiary','autoDigest','autoDigestTimer','locationOn','locationLookup',
    'autoPush','asrRealtime','asrSendHotwords','nightAuto','asrSource','onboarded','backupPassRef','backupPassphrase',
    'diaryCloudSync','diarySyncFrom','diarySyncSince','reviewSince']
  write(dir,'settings.json',{prefs:{theme:'dark',...Object.fromEntries(blocked.map(k=>[k,true]))}})
  await h.RestoreSettings.apply({},dir+'/settings.json',0,dir)
  assert.equal(values.get('theme'),'dark')
  for(const key of blocked) assert.equal(values.has(key),false,key)
})

test('pruning keeps dependencies through a full rotation and removes by date, not archive type',t=>{
  const h=harness(),dir=work(t)
  const full=n=>'resound-full-2026-01-0'+n+'-2100-12345-abbc8001.zip.enc'
  const inc=n=>full(n).replace('full','inc')
  const list=[full(1),inc(2),full(3),inc(4),full(5),inc(6),'manual.zip']
  for (const name of list) write(dir,name,'test')
  h.BackupCatalog.remember(dir,inc(4),full(3))
  h.BackupCatalog.remember(dir,inc(6),full(5))
  h.BackupCatalog.prune(dir,3,full(5))
  assert.deepEqual(fs.readdirSync(dir).filter(x=>!x.endsWith('.base')).sort(),list.slice(2).sort())
  h.BackupCatalog.prune(dir,1,full(5))
  assert.deepEqual(fs.readdirSync(dir).filter(x=>!x.endsWith('.base')).sort(),list.slice(4).sort())
  const mock=work(t)
  write(mock,'backups/base.json','old')
  write(mock,'backups/index.jsonl','old')
  h.BackupCatalog.invalidate({filesDir:mock},false)
  assert.ok(!fs.existsSync(mock+'/backups/base.json')&&fs.existsSync(mock+'/backups/index.jsonl'))
  h.BackupCatalog.invalidate({filesDir:mock},true)
  assert.equal(fs.existsSync(mock+'/backups/index.jsonl'),false)
})
