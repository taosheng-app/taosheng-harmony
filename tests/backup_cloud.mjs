import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import * as crypto from 'node:crypto'
import { documentHost } from './push_host.mjs'
import { day, time } from './backup_fixture.mjs'
import { application, work, write } from './backup_host.mjs'

const profile = {kind:'s3',account:'example',endpoint:'https://objects.example.invalid',preset:'aws',
  region:'us-east-1',bucket:'sample-a',prefix:'resound/',pathStyle:false}

test('backup credentials stay in the device vault, are independent per backend and never follow another destination',()=>{
  const {add,runtime:r,keys,files,ctx,fail}=documentHost(crypto)
  r.Nutstore={load:()=>false}
  add('backup/CloudProfile','CloudProfiles checkedProfile newProfile OBJECT_PRESETS')
  const p=new r.CloudProfiles(ctx)
  assert.equal(p.profile(),undefined)
  assert.equal(p.save(profile,'fixture-secret'),true)
  assert.equal(p.login().secret,'fixture-secret')
  assert.equal(p.save(profile,''),false)
  assert.equal(r.OBJECT_PRESETS.length,9)
  for (const fields of [{account:'different'},{endpoint:'https://other.invalid'},{bucket:'sample-b'},
    {prefix:'another'},{pathStyle:true},{region:'us-east-2'}]) {
    assert.throws(()=>p.save({...profile,...fields},''),/secret/)
  }
  assert.equal(keys.size,1)
  const dav={...r.newProfile('webdav'),endpoint:'https://dav.example.invalid/dav',account:'alice'}
  assert.equal(p.save(dav,'fixture-password'),true)
  assert.equal(p.login().profile.kind,'webdav')
  assert.equal(keys.size,2)
  assert.equal(p.save(profile,''),true)
  assert.equal(p.login().secret,'fixture-secret')
  assert.equal(p.profile('webdav').account,'alice')
  fail.write=true
  assert.throws(()=>p.save({...profile,bucket:'sample-b'},'replacement'),/vault/)
  assert.equal(keys.size,2)
  assert.equal(p.login().secret,'fixture-secret')
  assert.equal(p.profile().bucket,'sample-a')
  assert.doesNotMatch([...files.values()].join(''),/fixture|example|sample-a/)
  for(const fields of [{endpoint:'http://objects.example.invalid'},{endpoint:'https://example.invalid/bucket'},
    {endpoint:'https://example.invalid?secret'},{endpoint:'https://a@b.invalid'},{region:'a\nb'},
    {bucket:'../../foo'},{prefix:'a/../b'},{endpoint:'https://sample-a.example.invalid'},
    {endpoint:'http://192.168.1.2:9000',pathStyle:true,preset:'obs'}]) {
    assert.throws(()=>r.checkedProfile({...profile,...fields}),/fields/)
  }
})

test('all nine S3 configurations map to the correct object name, addressing and payload mode',async t=>{
  const h=application(), ctx={filesDir:work(t)}, r=h.cloud
  const path=ctx.filesDir+'/original.zip'
  fs.writeFileSync(path,'synthetic sample')
  const digest=h.fileHash(path)
  for(const preset of r.OBJECT_PRESETS){
    const region=preset.regions[0]??'custom-1'
    const endpoint=r.endpointFor(preset,region,preset.id==='r2'?'sample':'192.168.5.2')||'https://objects.example.invalid'
    const p=r.checkedProfile({...profile,region,endpoint,pathStyle:preset.pathStyle,preset:preset.id,prefix:'一个 目录/'})
    const archive=new r.RemoteArchive(ctx,{profile:p,secret:'fixture'})
    const req=[]
    r.transferBackup=async request=>{
      req.push(request)
      return {status:request.method==='GET'?404:200,etag:'',text:''}
    }
    await archive.verify()
    await archive.upload('a.zip',path,'')
    const root=p.pathStyle ? endpoint+'/sample-a/' : endpoint.replace('://','://sample-a.')+'/'
    assert.equal(req[0].url,root)
    assert.equal(req[1].url,root+encodeURIComponent('一个 目录')+'/Resound-Backup/history/a.zip')
    assert.equal(req[1].headers['x-amz-content-sha256'],preset.id==='obs'?'UNSIGNED-PAYLOAD':digest)
    assert.ok(req[1].headers.Authorization.includes('/'+region+'/s3/aws4_request'))
    assert.equal(req[1].headers['If-None-Match'],'*')
    assert.equal(req[3].headers['If-None-Match'],'*')
  }
})

test('history retries concurrent writes and keeps the previous cache on invalid data or failed reads',async t=>{
  const h=application(),r=h.cloud,ctx={filesDir:work(t)}
  const client=new r.RemoteArchive(ctx,{profile:r.checkedProfile(profile),secret:'fixture'})
  const row=(n)=>({name:n+'.zip',bytes:10,at:100+n,remote:true})
  const lines=[row(1)]
  let puts=0
  r.transferBackup=async req=>{
    if(req.method==='GET')return {status:200,etag:'"v'+lines.length+'"',text:lines.map(it=>JSON.stringify(it)).join('\n')}
    assert.equal(req.headers['If-Match'],'"v'+lines.length+'"')
    if(++puts===1){lines.push(row(2));throw Error('conflict')}
    assert.deepEqual(Buffer.from(req.body).toString().trim().split('\n').map(line=>JSON.parse(line)),[...lines,row(3)])
    return {status:200,text:''}
  }
  assert.equal(await client.record(row(3)),true)
  assert.equal(puts,2)
  for(const text of ['<html>login</html>', '{"name":"../outside.zip","bytes":1,"at":500}', '']){
    r.transferBackup=async req=>{assert.equal(req.method,'GET');return {status:200,etag:'',text}}
    assert.equal(await client.record(row(4)),false)
    assert.equal(client.entries().length,3)
  }
})

test('remote restore streams the full and delta, verifies the remote contents and never overwrites a local namesake',async t=>{
  const h=application(),r=h.cloud,ctx={filesDir:work(t),cacheDir:work(t)}
  h.AppFlags.backupPassphrase=''
  h.Settings.saveLastCloudBackupAt=()=>{}
  new r.CloudProfiles(ctx).save(profile,'fixture')
  const objects=new Map()
  r.rcp={Request:class{constructor(url,method,headers){Object.assign(this,{url,method,headers})}},
    UploadFromFile:class{constructor(path){this.path=path}},
    createSession({requestConfiguration:cfg}){
      assert.equal(cfg.transfer.autoRedirect,false)
      return {close(){},async fetch(req){
        if(req.method==='PUT'){
          const contents=req.content.path?fs.readFileSync(req.content.path):Buffer.from(req.content)
          objects.set(req.url,contents)
          return {statusCode:201,headers:{}}
        }
        const buf=objects.get(req.url)
        if(!buf)return {statusCode:404,headers:{}}
        for(let i=0;i<buf.length;i+=111)req.destination(Uint8Array.from(buf.subarray(i,i+111)).buffer)
        return {statusCode:200,headers:{etag:'"test"'}}
      }}
    }}
  write(ctx.filesDir,'transcripts/2020-04-01.jsonl',JSON.stringify({text:'abc'.repeat(52000)}))
  const first=await h.Backup.run(ctx,true)
  assert.equal(first.ok,true,first.err)
  write(ctx.filesDir,'items.json','[]')
  const next=await h.Backup.run(ctx,true)
  assert.equal(next.ok,true,next.err)
  assert.equal(next.incremental,true)
  assert.equal(await h.BackupHistory.pullIndex(ctx),2)
  const name=next.remotePath.split('/').pop()
  fs.writeFileSync(next.localPath,'local original')
  fs.unlinkSync(first.localPath)
  const path=await h.BackupHistory.fetch(ctx,name,true)
  assert.ok(path.startsWith(ctx.cacheDir+'/'))
  const preview=await h.BackupHistory.inspect(ctx,path,'',true)
  assert.equal(preview.error,'')
  assert.equal(preview.incremental,true)
  assert.equal(fs.readFileSync(next.localPath,'utf8'),'local original')
  assert.equal(fs.existsSync(first.localPath),false)
  const url=[...objects.keys()].find(k=>k.endsWith('/'+name))
  objects.get(url)[2]^=1
  assert.equal(await h.BackupHistory.fetch(ctx,name,true),'')
})

test('retention protects other devices, edited archives and the full ZIP needed by a retained delta',t=>{
  const h=application(),r=h.cloud,ledger=new r.ArchiveLedger(work(t)+'/owned.json')
  const rows=[]
  for(let n=1;n<=7;n++){
    const name=n+'.zip', sha256=String(n).repeat(64),base=n===5?'1.zip':''
    ledger.add(name,sha256,'"v'+n+'"',base)
    rows.push({name,sha256,base})
  }
  rows.push({name:'elsewhere.zip',sha256:'a'.repeat(64)})
  rows[2].sha256='e'.repeat(64)
  const names=()=>Array.from(ledger.expired(3,rows),row=>row.name)
  assert.deepEqual(names(),['4.zip','2.zip'])
  ledger.forget(['4.zip','2.zip'])
  assert.deepEqual(names(),[])
  assert.equal(ledger.latest().name,'7.zip')
})

test('app backups mirror standalone portable ZIPs into an authorized folder, skip unchanged data and leave unrelated files alone',async t=>{
  const h=application(),r=h.cloud,root=work(t),ctx={filesDir:work(t),cacheDir:work(t)}
  const uri='file://docs/example'
  let blocked=false, grants=0
  r.PushFolder={
    async activate(input){ if(blocked || input!==uri)throw Error('no_access'); grants++; return root },
    async deactivate(){ grants-- }
  }
  Object.assign(r.fileIo,{
    listFile:async path=>fs.readdirSync(path),access:async path=>fs.existsSync(path),lstat:async p=>fs.lstatSync(p),
    open:async(...args)=>r.fileIo.openSync(...args),close:async fp=>fs.closeSync(fp.fd),fsync:async fd=>fs.fsyncSync(fd),
    rename:async(...args)=>fs.renameSync(...args),unlink:async name=>fs.unlinkSync(name),
    copyFile:async(src,dst)=>fs.writeFileSync(dst,fs.readFileSync(src))
  })
  r.fileIo.OpenMode.NOFOLLOW=fs.constants.O_NOFOLLOW
  r.BackupLocation.save(ctx,uri)
  h.AppFlags.backupKeep=3
  h.AppFlags.backupPassphrase='fixture passphrase'
  write(ctx.filesDir,'transcripts/'+day+'.jsonl',{id:'test-clip',day,startMs:time,durMs:1000,
    text:'synthetic recording',speaker:-1,at:time+1000,model:'local',segments:'[]'})
  fs.writeFileSync(root+'/my.zip','user')
  const a=await h.Backup.run(ctx,false)
  assert.equal(a.folderSaved,true,JSON.stringify(a))
  const versions=()=>r.FolderArchive.list(ctx)
  const first=(await versions())[0]
  assert.ok(first?.name.endsWith('.zip'))
  const copy=await h.BackupHistory.folderCopy(ctx,first.name)
  assert.equal((await h.BackupHistory.inspect(ctx,copy)).error,'')
  assert.equal((await h.BackupHistory.inspect(ctx,copy,'wrong')).error,'password')
  const unchanged=await h.Backup.run(ctx,false)
  assert.equal(unchanged.unchanged,true)
  assert.equal((await versions()).length,1)
  const edited=root+'/'+first.name
  fs.writeFileSync(edited,'user replacement')
  for(let count=0;count<4;count++){
    write(ctx.filesDir,'items.json','[]'+' '.repeat(count))
    const current=await h.Backup.run(ctx,false)
    assert.equal(current.folderSaved,true)
  }
  assert.equal((await versions()).length,4)
  assert.equal(fs.readFileSync(edited,'utf8'),'user replacement')
  assert.equal(fs.readFileSync(root+'/my.zip','utf8'),'user')
  const link='resound-transfer-2026-01-01-0101-01234-aaaaaaaa.zip'
  fs.symlinkSync(edited,root+'/'+link)
  await assert.rejects(h.BackupHistory.folderCopy(ctx,link),/folder/)
  assert.equal((await versions()).length,4)
  assert.equal(grants,0)
  blocked=true
  const failed=await h.Backup.run(ctx,false)
  assert.equal(failed.ok,false)
  assert.equal(failed.folderIssue,true)
  assert.equal(fs.readdirSync(root).some(name=>name.endsWith('.part')),false)
})
