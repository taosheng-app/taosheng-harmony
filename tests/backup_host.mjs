// Test only. Run the production ArkTS codecs and the actual N-API ZIP module
// against synthetic data. Platform file and crypto calls are adapted to Node.
import { arkts } from './arkts.mjs'
import { documentHost } from './push_host.mjs'
import * as crypto from 'node:crypto'
import { createRequire } from 'node:module'
import { randomBytes, randomUUID, createHash, createCipheriv, createDecipheriv, pbkdf2Sync } from 'node:crypto'
import fs from 'node:fs'
import { StringDecoder } from 'node:string_decoder'
import os from 'node:os'
import path from 'node:path'

export const io = {
  OpenMode: { CREATE: fs.constants.O_CREAT, TRUNC: fs.constants.O_TRUNC, READ_ONLY: 0,
    WRITE_ONLY: fs.constants.O_WRONLY, APPEND: fs.constants.O_APPEND, READ_WRITE: fs.constants.O_RDWR },
  mkdirSync: (name, recursive) => fs.mkdirSync(name, {recursive}),
  rmdirSync: name => fs.rmSync(name, {recursive:true}),
  accessSync: fs.existsSync, statSync: path => typeof path === "number" ? fs.fstatSync(path) : fs.statSync(path), listFileSync: fs.readdirSync,
  readTextSync: name => fs.readFileSync(name,'utf8'), copyFileSync: fs.copyFileSync,
  openSync: (name,mode) => ({fd:fs.openSync(name,mode)}),
  closeSync: f => fs.closeSync(f.fd), renameSync: fs.renameSync, unlinkSync: fs.unlinkSync,
  readSync: (fd,bytes,opts) => fs.readSync(fd,Buffer.from(bytes),0,opts?.length ?? bytes.byteLength,opts?.offset ?? null),
  writeSync: (fd,bytes,opts) => fs.writeSync(fd,Buffer.from(bytes),0,opts?.length ?? Buffer.from(bytes).length,opts?.offset ?? null),
  *readLinesSync(name) {
    const fd = fs.openSync(name, 'r')
    const buf = Buffer.alloc(65536), decoder = new StringDecoder('utf8')
    let partial = ''
    try {
      for (;;) {
        const count = fs.readSync(fd,buf)
        if (!count) break
        const parts = (partial + decoder.write(buf.subarray(0,count))).split('\n')
        partial = parts.pop()
        yield *parts
      }
      partial += decoder.end()
      if (partial) yield partial
    } finally {
      fs.closeSync(fd)
    }
  }
}

const cryptoFramework = {
  createMd(alg) {
    const md = createHash(alg)
    return { updateSync: x => md.update(x.data), digestSync: () => ({data:md.digest()}) }
  },
  createKdf: () => ({generateSecretSync:s=>({data:pbkdf2Sync(s.password,s.salt,s.iterations,s.keySize,'sha256')})}),
  createSymKeyGenerator: () => ({convertKeySync: k=>k.data}),
  createRandom: () => ({generateRandomSync: n=>({data:randomBytes(n)})}),
  CryptoMode: {ENCRYPT_MODE:1,DECRYPT_MODE:2},
  createCipher() {
    let cipher, encrypt
    return {
      initSync(mode,key,spec) {
        encrypt = mode === 1
        cipher = (encrypt ? createCipheriv : createDecipheriv)('aes-256-gcm',key,spec.iv.data)
        cipher.setAAD(spec.aad.data)
        if (!encrypt) cipher.setAuthTag(spec.authTag.data)
      },
      updateSync: x=>({data:cipher.update(x.data)}),
      doFinalSync: ()=>({data:Buffer.concat([cipher.final(),encrypt ? cipher.getAuthTag() : Buffer.alloc(0)])})
    }
  }
}

export function harness() {
  const zip = createRequire(import.meta.url)(process.env.TAO_ZIP)
  const env = {
    fileIo:{...io,fsyncSync:fs.fsyncSync}, cryptoFramework, AppFlags:{ backupPassphrase:'' }, hilog:{info(){}},
    util: { generateRandomUUID:()=>randomUUID(),
      Base64Helper:class {
        encodeToStringSync(value) {return Buffer.from(value).toString('base64')}
        decodeSync(value) {return new Uint8Array(Buffer.from(value,'base64'))}
      }, TextEncoder:{ create:()=>({encodeInto: s=>new TextEncoder().encode(s)}) } },
    readZip:zip.readZip, writeZip:zip.writeZip, setTimeout, clearTimeout,
    cryptVolume: async (encrypt,src,dst,stored,supplied) => {
      if (encrypt) env.BackupCrypto.encryptFile(src,dst,supplied)
      else env.BackupCrypto.decryptAny(src,dst,stored,supplied)
    }
  }
  for (const [mod,names] of Object.entries({
    SleepOnset:'SleepOnset', Coop:'Slicer',BackupScope:'BackupScope BACKUP_SCOPE_VERSION SETTINGS_EXPORT_NAME', BackupCrypto:'BackupCrypto',
    'backup/ProviderTransfer':'transferProviders restoreProviders',
    OrigSettings:'mapSettings mapMarks mapDigestRules mapRetention mapEnvSound buildSecrets parseObj',
    'imports/ImportRules':'validateId ownsSegment IMPORT_KINDS clipTimes', 'imports/AudioFingerprint':'audioFingerprint',
    'imports/NotesFingerprint':'notesFingerprint'
  })) Object.assign(env,arkts('core/' + mod,names.split(' '),env))
  for (const [mod,names] of Object.entries({
    VolumeSchema:'MAX_SCHEMA DAY_SCHEMA VOLUME_FORMAT recordOf volumeKey encodeVolumeRow parseVolumeRow volumeDate volumeDay',
    VolumeFiles:'MAX_UNPACKED fileHash textHash fileInfo volumeFiles writeVolumeText portableAsset readVolumeJson packVolume unpackVolume',
    RecordStream:'RecordStream', VolumeWriter:'VolumeWriter', VolumeRows:'RowStore', VolumeReader:'readState readVolumes',
    NativeSnapshot:'NativeSnapshot dayAt dueMillis putIf',
    ExportImports:'ExportImports', ExportMemories:'MemoryLinks exportMemories',
    RestoreValues:'pad2 dayKey epochDayToDay normalDay rec txt boolOf intOf strArr writeNative',
    RestoreImports:'RestoreImports', RestoreMemories:'restoreMemories',
    ExportCollections:'exportCollections', ConversationRows:'exportConversations restoreCitations',
    SkillRows:'exportCard exportSkillRows restoreCard restoreSections', SkillAssets:'exportAssets restoreAssets',
    SleepRows:'sleepKind exportSleep restoreSleepHistory',
    ContextRows:'exportContext restoreEnvironment restorePlayback restoredSegmentIds',
    RecordingHistory:'exportRecordingHistory restoreRecordingHistory restoreQuietSegments',
    ScreenHistory:'exportScreenHistory restoreScreenHistory screenShard', VoiceprintRows:'exportSpeakers restoreSpeakers', ExportPreferences:'exportPreferences', PortableBackup:'PortableBackup'
  })) Object.assign(env,arkts('core/backup/' + mod,names.split(' '),env))
  Object.assign(env,{
    preferences:{}, STORE_NAME:'test', LocationStore:{invalidate(){}}, Origin:{invalidate(){}},
  })
  for (const [mod,names] of Object.entries({
    AtomicFile:'AtomicFile',FileUse:'FileUse',BackupDelta:'BackupDelta',
    'imports/ImportLibrary':'ImportLibrary',AsrQueue:'AsrQueue','imports/ImportRecords':'ImportRecords settled groupId',
    'imports/ImportArchive':'ImportArchive IMPORT_INDEX', RestoreJournal:'RestoreJournal',
    'backup/RestorePlan':'planRestore','backup/RestoreSettings':'RestoreSettings',RestorePending:'RestorePending'
  })) Object.assign(env,arkts('core/' + mod,names.split(' '),{...env}))
  Object.assign(env,arkts('core/OrigRestore',['OrigRestore'],env))
  Object.assign(env,arkts('core/backup/BackupCatalog',['BackupCatalog','backupName','nameStamp'],{...env}))
  Object.assign(env,arkts('core/backup/RestorePreview',
    ['restoreTemp','removeSession','removeStaleSessions','previewRestore'],{...env}))
  Object.assign(env,{Backup:{},Nutstore:{load:()=>false},Settings:{saveLastBackupAt(_ctx,at){env.AppFlags.lastBackupAt=at}}})
  const cloud=documentHost(crypto)
  const r=cloud.runtime
  Object.assign(r,{Nutstore:env.Nutstore, fileIo:env.fileIo, AtomicFile:env.AtomicFile,
    MAX_UNPACKED:env.MAX_UNPACKED, fileHash:env.fileHash, backupName:env.backupName, nameStamp:env.nameStamp})
  cloud.add('backup/CloudProfile','CloudProfiles newProfile cloudKey checkedProfile OBJECT_PRESETS endpointFor NUTSTORE_DAV CLOUD_KINDS')
  cloud.add('backup/BackupTransport','transferBackup INDEX_LIMIT')
  cloud.add('backup/ArchiveLedger','ArchiveLedger')
  cloud.add('backup/RemoteArchive','RemoteArchive historyRows')
  Object.assign(r,{util:env.util, PortableBackup:env.PortableBackup})
  cloud.add('backup/BackupLocation','BackupLocation')
  cloud.add('backup/FolderArchive','FolderArchive')
  Object.assign(env,{RemoteArchive:r.RemoteArchive,cloud:r,BackupLocation:r.BackupLocation,FolderArchive:r.FolderArchive})
  Object.assign(env,arkts('core/BackupHistory',['BackupHistory'],{...env}))
  return env
}

export function work(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(),'tao-test-'))
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}))
  return dir
}
export function write(dir,rel,data) {
  const p = path.join(dir,rel)
  fs.mkdirSync(path.dirname(p),{recursive:true})
  fs.writeFileSync(p,typeof data === 'string' ? data : JSON.stringify(data))
}
export function read(dir,rel) { return JSON.parse(fs.readFileSync(path.join(dir,rel),'utf8')) }
export function lines(dir,rel) { return fs.readFileSync(path.join(dir,rel),'utf8').trimEnd().split('\n').map(s=>JSON.parse(s)) }

export function application() {
  const h=harness()
  const values={}
  const prefs={
    getAllSync:()=>({...values}), putSync:(k,v)=>{values[k]=v}, hasSync:key=>Object.hasOwn(values,key),
    getSync:(key,def)=>values[key]??def, deleteSync:key=>{delete values[key]}, flush:async()=>{}
  }
  h.preferences.getPreferencesSync=()=>prefs
  h.AppFlags.backupLocked=false
  const taskpool={
    Priority:{MEDIUM:0},
    Task: class {
      constructor(fn,...args) {this.run=()=>fn(...args)}
    },
    execute:async task=>task.run()
  }
  Object.assign(h,arkts('core/BackupStage',['BackupStage'],{...h,taskpool}))
  Object.assign(h,arkts('core/Backup',['Backup'],{...h}))
  Object.assign(h,arkts('core/BackupHistory',['BackupHistory'],{...h}))
  h.values=values
  return h
}
