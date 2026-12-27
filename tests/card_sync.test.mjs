import assert from 'node:assert/strict'
import { test } from 'node:test'
import { createHash } from 'node:crypto'
import { crc32 } from 'node:zlib'
import fs from 'node:fs'
import { arkts } from './arkts.mjs'
import { io, work } from './backup_host.mjs'
import { device, discovery, transport } from './card_host.mjs'

const at=Date.parse('2026-12-04T07:06:08Z')
const ctxFor=t=>({filesDir:work(t)})
function wave(n=16000) {
  const b=Buffer.alloc(44+2*n)
  b.write('RIFF')
  b.writeUInt32LE(36+2*n,4)
  b.write('WAVEfmt ',8)
  b.writeUInt32LE(16,16)
  b.writeUInt16LE(1,20)
  b.writeUInt16LE(1,22)
  b.writeUInt32LE(16000,24)
  b.writeUInt32LE(32000,28)
  b.writeUInt16LE(2,32)
  b.writeUInt16LE(16,34)
  b.write('data',36)
  b.writeUInt32LE(n*2,40)
  for(let i=0;i<n;i++)b.writeUInt16LE(i%65536,44+2*i)
  return b
}

function environment(t) {
  const ctx=ctxFor(t),hooks=[]
  const h={...transport,...discovery,ctx,hooks,
    fileIo:{...io,fsyncSync:fs.fsyncSync,truncateSync:fs.ftruncateSync},
    statfs:{getFreeSize:async()=>1e10},
    textHash:s=>createHash('sha256').update(s).digest('hex'),
    Runtime:{asrHook:key=>hooks.push(key)},
    audioInfo:async(path,dir)=>{
      if (h.mockWave) fs.writeFileSync(dir+'/0.wav',h.mockWave)
      else fs.copyFileSync(path,dir+'/0.wav')
      return {count:1}
    },
    hilog:{info(){}},AppStorage:{get:()=>false}
  }
  const core=(name,items)=>Object.assign(h,arkts('core/'+name,items.split(' '),{...h}))
  const add=(name,items)=>Object.assign(h,device(name,items,h))
  core('AtomicFile','AtomicFile')
  core('FileUse','FileUse')
  core('SegmentStore','SegmentStore')
  add('RecorderBook','cardDirectory readCardState partialPath prunePartials')
  add('BeanProtocol','validOpus20')
  add('PacketAudio','crc32 OpusPages')
  add('Timeline','mergeCoverage missingSamples placeSamples wavSlice')
  add('TransferFile','TransferFile packetAudio yieldTransfer')
  add('LiveLedger','liveKey savedLive confirmedLive consumedLive')
  add('CardQueue','receipt publishCard recoverCard reloadCardQueue')
  add('CardSync','CardSync transferKey')
  const bytes=wave()
  const rec={id:'synthetic',kind:h.SONI}
  const file={name:'recording',format:'wav',size:bytes.length,start:at,duration:1000,revision:'1'}
  const driver={
    pulls:[],acks:0,
    async pull(item,sink){this.pulls.push(sink.offset);sink.write(bytes.subarray(sink.offset))},
    async accept(){this.acks++}
  }
  const root=h.cardDirectory(ctx)
  const sync=(coverage=[],fn=()=>{})=>new h.CardSync().start(ctx,rec,driver,file,'local',fn,coverage)
  const pending=()=>h.SegmentStore.loadPending(ctx)
  const key=()=>h.transferKey(rec.id,file)
  return Object.assign(h,{root,rec,file,bytes,driver,sync,pending,key})
}

test('同时间手机录音保留，补传只跳过同源已确认采样，重复与同名新版本分开',async t=>{
  const h=environment(t)
  const path=h.ctx.filesDir+'/phone.wav'
  fs.writeFileSync(path,h.bytes)
  h.SegmentStore.savePending(h.ctx,[{id:'phone',path,startMs:at}])
  const sync=await h.sync([{from:4000,to:12000}])
  assert.equal(sync.added,2)
  assert.equal(sync.confirmed,true)
  assert.deepEqual([...h.pending().map(j=>j.startMs)],[at,at,at+750])
  const [,left,right]=h.pending()
  assert.equal(left.cardKind,h.SONI)
  assert.equal(left.source,'local')
  assert.equal(h.SegmentStore.findSegment(h.ctx,{id:right.id+'#1',day:right.day}),right.path)
  assert.deepEqual(fs.readFileSync(right.path).subarray(44),h.bytes.subarray(44+12000*2))
  assert.equal((await h.sync()).duplicate,true)
  assert.equal(h.driver.pulls.length,1)
  h.file.revision='2'
  assert.equal((await h.sync()).added,1)
  h.rec.id='different'
  assert.equal((await h.sync()).added,1)
  assert.equal(h.pending().length,5)
})

test('取消保留断点，进程中断只写入半个 D3200 包时回到完整包边界',async t=>{
  const h=environment(t)
  const job=new h.CardSync(),old=h.driver.pull
  h.driver.pull=async (_,sink)=>{
    sink.write(h.bytes.subarray(0,573))
    job.cancel()
    sink.write(h.bytes.subarray(573))
  }
  await assert.rejects(job.start(h.ctx,h.rec,h.driver,h.file,'local',()=>{}),/card_cancelled/)
  assert.equal(h.driver.acks,0)
  assert.equal(h.pending().length,0)
  h.driver.pull=old
  await h.sync()
  assert.deepEqual(h.driver.pulls,[573])
  assert.deepEqual(fs.readFileSync(h.pending()[0].path),h.bytes)
  const part=h.root+'/partial-test'
  fs.writeFileSync(part,h.bytes.subarray(0,390))
  const sink=new h.TransferFile({...h.file,format:'opus160'},()=>false,()=>{})
  await sink.open(part)
  sink.close()
  assert.equal(fs.statSync(part).size,320)
  assert.equal(sink.offset,320)
})

test('DayoTag 校验、提交和设备确认按顺序完成，断连后只补确认',async t=>{
  const h=environment(t)
  h.rec.kind=h.TAG
  Object.assign(h.file,{format:'ogg',checksum:crc32(h.bytes),durationKnown:true,
    spans:[{at:0,duration:600},{at:5500,duration:400}]})
  let confirmations=0
  h.driver.accept=async()=>{
    assert.equal(h.receipt(h.ctx,h.key()).parts,2)
    assert.equal(h.pending().length,2)
    assert.ok(h.pending().every(j=>fs.existsSync(j.path)))
    if(++confirmations===1) throw Error('disconnected')
  }
  const a=await h.sync()
  assert.equal(a.confirmed,false)
  assert.equal(fs.existsSync(h.partialPath(h.root,h.rec.id,h.key())),false)
  assert.equal(a.added,2)
  assert.equal(h.pending()[1].startMs,at+5500)
  const b=await h.sync()
  assert.equal(b.confirmed,true)
  assert.equal(b.duplicate,true)
  assert.equal(b.added,0)
  assert.deepEqual(h.driver.pulls,[0,0])
  assert.equal(h.pending().length,2)
  assert.equal(confirmations,2)
})

test('校验失败、容量不足或解码截断不得向设备确认',async t=>{
  for (const code of ['card_checksum','card_storage','card_decode']) {
    const h=environment(t)
    h.rec.kind=h.TAG
    Object.assign(h.file,{format:'ogg',checksum:crc32(h.bytes),durationKnown:true})
    if(code==='card_checksum') h.file.checksum=0
    if(code==='card_storage') h.statfs.getFreeSize=async()=>0
    if(code==='card_decode') h.file.duration=60000
    await assert.rejects(h.sync(),new RegExp(code))
    assert.equal(h.driver.acks,0)
    assert.equal(h.pending().length,0)
    assert.equal(h.receipt(h.ctx,h.key()),undefined)
    assert.equal(h.FileUse.busy(),false)
    assert.equal(fs.existsSync(h.partialPath(h.root,h.rec.id,h.key())),false)
  }
})

for (const phase of ['moved','queued','processed','tombstone']) test('补传发布中断恢复 '+phase,async t=>{
  const h=environment(t)
  const write=h.AtomicFile.writeText
  let failed=false
  h.AtomicFile.writeText=(path,body)=>{
    if ((phase==='moved' ? path.endsWith('asr_pending.json') : path.endsWith('.done')) && !failed) {
      failed=true
      throw Error('space')
    }
    return write(path,body)
  }
  await assert.rejects(h.sync())
  assert.ok(failed)
  assert.equal(h.driver.acks,0)
  assert.equal(fs.existsSync(h.root+'/publishing.json'),true)
  if (phase==='processed'||phase==='tombstone') {
    const [job]=h.pending()
    h.SegmentStore.savePending(h.ctx,[])
    if (phase==='processed') {
      fs.mkdirSync(h.ctx.filesDir+'/transcripts')
      write(h.ctx.filesDir+'/transcripts/'+job.day+'.jsonl',JSON.stringify({id:job.id+'#1',day:job.day,
        startMs:job.startMs,text:'processed',durMs:1000})+'\n')
    } else {
      h.SegmentStore.markPrivacyDeleted(h.ctx,[job.id])
      fs.unlinkSync(job.path)
    }
  }
  assert.equal(h.recoverCard(h.ctx),true)
  assert.equal(h.recoverCard(h.ctx),false)
  assert.equal(h.receipt(h.ctx,h.key()).parts,1)
  assert.equal(h.pending().length,phase==='processed'||phase==='tombstone'?0:1)
  assert.equal((await h.sync()).duplicate,true)
  assert.equal(h.driver.pulls.length,1)
})

test('损坏的队列或同步收据阻止继续，不会被空数据覆盖', async t=>{
  const h=environment(t)
  const pending=h.ctx.filesDir+'/asr_pending.json'
  fs.writeFileSync(pending,'broken')
  await assert.rejects(h.sync(),/card_queue/)
  assert.equal(fs.readFileSync(pending,'utf8'),'broken')
  assert.equal(h.driver.acks,0)
  fs.writeFileSync(pending,'[]')
  assert.equal(h.recoverCard(h.ctx),true)
  const proof=h.root+'/'+h.key()+'.done'
  fs.writeFileSync(proof,'')
  await assert.rejects(h.sync(),/card_store/)
  assert.equal(fs.readFileSync(proof,'utf8'),'')
  assert.equal(h.pending().length,1)
})

test('清理过期断点、确认收妥和解除绑定，保留其他设备以及仍在提交的工作目录',t=>{
  const h=environment(t)
  const partial=(id,letter)=>{
    const p=h.partialPath(h.root,id,letter.repeat(64))
    fs.writeFileSync(p,'partial')
    return p
  }
  const expired=partial('one','a'),done=partial('two','b'),one=partial('one','c'),two=partial('two','d')
  fs.writeFileSync(h.root+'/'+'b'.repeat(64)+'.done','{}')
  fs.utimesSync(expired,10,10)
  fs.mkdirSync(h.root+'/work')
  const fileIo={...io,statSync:p=>({mtime:fs.statSync(p).mtimeMs/1000})}
  const {prunePartials}=device('RecorderBook','prunePartials',{fileIo,textHash:h.textHash})
  prunePartials(h.root)
  assert.deepEqual([expired,done,one,two].map(p=>fs.existsSync(p)),[false,false,true,true])
  prunePartials(h.root,'one')
  assert(!fs.existsSync(one))
  assert(fs.existsSync(two))
  assert(fs.existsSync(h.root+'/work'))
})

test('补传途中刚确认的实时片段也只裁剪同一设备、同一文件、未转码的音频',async t=>{
  const h=environment(t)
  const key=h.liveKey(h.rec,h.file.name)
  const same={...h.file,format:'opus40'}
  h.savedLive(h.ctx,{key,from:20},300)
  h.savedLive(h.ctx,{key,from:10},240)
  assert.deepEqual([...h.confirmedLive(h.ctx,h.rec,same)].map(s=>[s.from,s.to]),[[10,320]])
  assert.equal(h.confirmedLive(h.ctx,h.rec,h.file).length,0)
  assert.equal(h.confirmedLive(h.ctx,{...h.rec,id:'other'},same).length,0)
  assert.equal(h.confirmedLive(h.ctx,h.rec,{...same,name:'other'}).length,0)
  h.consumedLive(h.ctx,h.rec,same)
  assert.equal(h.confirmedLive(h.ctx,h.rec,same).length,0)
  h.file.format='opus40'
  h.file.size=2000
  h.driver.pull=async (file,sink)=>{
    h.savedLive(h.ctx,{key,from:0},8000)
    sink.write(Buffer.alloc(2000,8))
  }
  h.mockWave=h.bytes
  assert.equal(fs.existsSync(h.root+'/'+key+'.live'),false)
  const result=await h.sync()
  assert.equal(result.added,1)
  assert.equal(h.pending().length,1)
  assert.equal(h.pending()[0].startMs,at+500)
  assert.equal(fs.statSync(h.pending()[0].path).size,16044)
  assert.equal(h.confirmedLive(h.ctx,h.rec,h.file)[0].to,8000)
})
