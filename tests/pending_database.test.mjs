import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { arkts } from './arkts.mjs'
import { harness, context as ctx, root, idle } from './import_harness.mjs'

const inbox = root + '/asr_pending.json'
function job(i) {
  return { id: 'clip-' + i, path: root + '/' + i + '.wav', startMs: 1700000000000 + i,
    day: '2023-11-14', spkName: '', spkScore: 0, attempts: 0, source: 'custom', night: true }
}

// 运行真实 SQL，系统服务、文件沙箱和 ResultSet 仅作接口适配。
function setup() {
  const h = harness()
  const sql = new DatabaseSync(':memory:')
  const measures = { reads: 0, writes: 0, maxPage: 0 }
  const db = {
    beginTransaction: () => sql.exec('BEGIN'),
    commit: () => sql.exec('COMMIT'),
    rollBack: () => sql.exec('ROLLBACK'),
    executeSync(query, args = []) {
      if (/^(INSERT|UPDATE|DELETE)/.test(query)) measures.writes++
      return sql.prepare(query).run(...args).changes
    },
    querySqlSync(query, args = []) {
      const statement = sql.prepare(query)
      statement.setReturnArrays(true)
      const rows = statement.all(...args)
      if (query.startsWith('SELECT body')) {
        measures.reads += rows.length
        measures.maxPage = Math.max(measures.maxPage, rows.length)
      }
      let i = -1
      return { rowCount:rows.length, goToNextRow:()=> ++i < rows.length, getLong:n=>rows[i][n],
        getString:n=>rows[i][n], close() {} }
    },
  }
  const code = arkts('core/PendingDatabase',['PendingDatabase','JOB_PAGE'],{...h,
    relationalStore:{getRdbStoreSync:()=>db,SecurityLevel:{S2:2}}})
  const store = new code.PendingDatabase()
  h.SegmentStore.installPending(store)
  return {...h, db, sql, store, measures, ...code}
}

test('迁移中断、交接清理失败、重启重放、更新与删除不丢失或复活任务', () => {
  const h = setup()
  h.write(inbox,JSON.stringify([job(1),job(2)]))
  const commit=h.db.commit
  h.db.commit=()=>{throw Error('full')}
  assert.throws(()=>h.store.prepare(ctx))
  assert.equal(h.sql.prepare('SELECT COUNT(*) AS n FROM pending').get().n,0)
  assert.ok(h.files.has(inbox))
  h.db.commit=commit
  const unlink=h.fileIo.unlinkSync
  h.fileIo.unlinkSync=()=>{throw Error('power cut')}
  assert.throws(()=>h.store.prepare(ctx))
  assert.throws(()=>h.store.finish(ctx,job(1),true))
  h.fileIo.unlinkSync=unlink
  const restarted=new h.PendingDatabase()
  assert.equal(restarted.count(ctx),2)
  assert.ok(!h.files.has(inbox))
  restarted.finish(ctx,{...job(1),attempts:2},false)
  const first=restarted.page(ctx,0)[0]
  assert.equal(first.attempts,2)
  assert.equal(first.night,true)
  restarted.finish(ctx,job(1),true)
  assert.equal(new h.PendingDatabase().page(ctx,0)[0].id,job(2).id)
  h.write(inbox,'[')
  assert.equal(h.SegmentStore.pendingCount(ctx),-1)
  assert.equal(h.SegmentStore.appendJob(ctx,job(3)),false)
  assert.equal(h.files.get(inbox),'[')
  h.sql.close()
})

test('4000 段按页消费，越过不可用来源，队列读取不超过一页，每完成一段只删除一行', () => {
  const h=setup(), jobs=Array.from({length:4000},(_,i)=>job(i))
  Object.assign(jobs[260],{source:'local',importId:'abc'})
  h.store.replace(ctx,jobs)
  assert.equal(h.store.count(ctx,'abc'),1)
  assert.equal(h.store.imports(ctx).get('clip-260'),'abc')
  const first=h.store.page(ctx,0)
  assert.ok(h.AsrQueue.selectWindow(ctx,first,4000,'custom',s=>s==='local',true))
  assert.equal(first[0].id,'clip-260')
  assert.equal(first.length,128)
  const before=h.measures.writes
  let i=0
  for (;;) {
    const page=h.store.page(ctx,0)
    if(!page.length)break
    for (const row of page) {
      assert.equal(row.id,'clip-'+i++)
      h.SegmentStore.commitJob(ctx,row,true)
    }
  }
  assert.equal(i,4000)
  assert.equal(h.measures.writes-before,4000)
  assert.equal(h.measures.maxPage,128)
  assert.equal(h.store.count(ctx),0)
  assert.equal(h.files.has(inbox),false)
  h.sql.close()
})

test('导入发布与已有录音共存，交接完成前可重启，写失败不撤回已入库的 WAV',async()=>{
  const h=setup()
  h.write('/meeting.wav','a'.repeat(101))
  h.store.append(ctx,job(3))
  const {entry}=await h.ImportManager.receive(ctx,'/meeting.wav')
  h.ImportManager.confirm(ctx,entry.id,entry.startMs,{source:'local',kind:'meeting',organize:false})
  await idle(h.ImportManager)
  assert.equal(JSON.parse(h.files.get(inbox)).length,2)
  h.ImportLibrary.recover(ctx)
  const recovered=new h.PendingDatabase()
  assert.equal(recovered.count(ctx),3)
  assert.equal(recovered.count(ctx,entry.id),2)
  assert.equal(recovered.page(ctx,0)[0].id,job(3).id)
  for(const row of recovered.page(ctx,0).slice(1)) assert.ok(h.files.has(row.path))
  h.sql.close()
})

test('原话写入之后数据库删除失败，恢复只补缺失行，健康统计直接计数',()=>{
  const h=setup(),j=job(7)
  h.store.append(ctx,j)
  assert.equal(h.store.olderThan(ctx,j.startMs),0)
  assert.equal(h.store.olderThan(ctx,j.startMs+1),1)
  const out=new Map()
  const path=root+'/transcripts/'+j.day+'.jsonl'
  h.SegmentStore.appendTranscript=(_ctx,row)=>{
    assert.ok(!out.has(row.id))
    out.set(row.id,row)
    h.AtomicFile.appendLine(path,JSON.stringify(row))
  }
  const rows=[1,2].map(i=>({id:j.id+'#'+i,day:j.day,text:'ok',startMs:j.startMs+i,durMs:1}))
  h.SegmentStore.appendResult(ctx,j,rows.slice(0,1))
  const execute=h.db.executeSync
  h.db.executeSync=()=>{throw Error('full')}
  assert.throws(()=>h.SegmentStore.commitJob(ctx,j,true), /pending_save_failed/)
  h.db.executeSync=execute
  const restarted=new h.PendingDatabase()
  const reloaded=restarted.page(ctx,0)[0]
  assert.equal(reloaded.writing,true)
  h.write(path,h.files.get(path)+'{"id":"clip-7#2",\n')
  const read=h.AtomicFile.readText
  h.AtomicFile.readText=()=>{throw Error('short_read')}
  assert.throws(()=>h.SegmentStore.appendResult(ctx,reloaded,rows),/short_read/)
  assert.equal(out.size,1)
  h.AtomicFile.readText=read
  h.SegmentStore.appendResult(ctx,reloaded,rows)
  h.SegmentStore.commitJob(ctx,reloaded,true)
  assert.equal(out.size,2)
  assert.equal(h.store.count(ctx),0)
  h.sql.close()
})

test('导入多句中途短写后只补缺失句，同时兼容旧版未标写入状态的队列',()=>{
  for(const legacy of [false,true]) {
    const h=setup(),j={...job(11),importId:'meeting'}
    const path=root+'/transcripts/'+j.day+'.jsonl'
    if(!legacy)j.writing=false
    h.store.append(ctx,j)
    const rows=[1,2,3].map(i=>({id:j.id+'#'+i,day:j.day,text:'ok',startMs:j.startMs+i,durMs:1}))
    const partial=JSON.stringify(rows[0])+'\n{"id":"clip-11#2",\n'
    const append=h.AtomicFile.appendLine
    if(legacy)h.write(path,partial)
    else {
      h.AtomicFile.appendLine=()=>{h.write(path,partial);throw Error('short_write')}
      assert.throws(()=>h.SegmentStore.appendResult(ctx,j,rows),/short_write/)
      h.AtomicFile.appendLine=append
    }
    const reloaded=new h.PendingDatabase().page(ctx,0)[0]
    h.SegmentStore.appendResult(ctx,reloaded,rows)
    h.SegmentStore.appendResult(ctx,reloaded,rows)
    const ids=h.files.get(path).split('\n').filter(s=>s.endsWith('}')).map(s=>JSON.parse(s).id)
    assert.deepEqual(ids,rows.map(r=>r.id))
    assert.ok(h.files.get(path).startsWith(partial))
    h.sql.close()
  }
})

test('环境声音纠错入队失败可重试，标记保存中断后重启仍按用户选择转写',async()=>{
  const h=setup(), j=job(19)
  const {EnvSound:env}=arkts('core/EnvSound',['EnvSound'],{...h,EnvSoundRules:{defaultSettings:()=>({})}})
  const row={segmentId:j.id,path:j.path,day:j.day,startAt:j.startMs,skipped:true,restored:false,
    reportedWrong:false,hold:true,verdict:'media',tags:[],sounds:[]}
  env.init=()=>{}
  env.rowsLoaded=true
  env.findRow=()=>row
  env.notify=()=>{}
  env.audioAvailable=()=>true
  const execute=h.db.executeSync
  h.db.executeSync=()=>{throw Error('full')}
  assert.match(env.reportWrong(ctx,j.id),/重试/)
  assert.equal(row.reportedWrong,false)
  assert.equal(row.hold,true)
  h.db.executeSync=execute
  env.saveRowsDisk=()=>false
  assert.match(env.reportWrong(ctx,j.id),/待恢复/)
  assert.equal(row.reportedWrong,false)
  assert.equal(row.restored,false)
  const restarted=new h.PendingDatabase()
  const current=restarted.find(ctx,j)
  assert.equal(current.envRestore,'wrong')
  await assert.rejects(env.beforeTranscribe(ctx,current),/pending_save_failed/)
  env.saveRowsDisk=()=>true
  assert.equal((await env.beforeTranscribe(ctx,current)).skip,false)
  assert.equal(row.reportedWrong,true)
  assert.equal(row.hold,false)
  assert.equal(row.restored,true)
  assert.equal(restarted.count(ctx),1)
  h.sql.close()
})

test('截断多字节字符后追加，下一行 JSON 不会被吞；环境记录短写保留旧文件',()=>{
  const path=root+'/env_sounds.jsonl',files=new Map()
  let short=false
  const io={
    OpenMode:{READ_ONLY:1,CREATE:2,READ_WRITE:4,TRUNC:8,WRITE_ONLY:16,APPEND:32},
    WhenceType:{SEEK_SET:0},accessSync:p=>files.has(p),
    openSync(p,flags){if(flags&8)files.set(p,Buffer.alloc(0));return {fd:{p,pos:0}}},
    statSync:p=>({size:files.get(p).length}),lseek:(fd,at)=>fd.pos=at,
    readSync(fd,buf){const part=files.get(fd.p).subarray(fd.pos,fd.pos+buf.byteLength);new Uint8Array(buf).set(part);return part.length},
    writeSync(fd,buf){
      const bytes=Buffer.from(buf).subarray(0,short?1:buf.byteLength)
      files.set(fd.p,Buffer.concat([files.get(fd.p)??Buffer.alloc(0),bytes]));return bytes.length
    },
    closeSync(){},fsyncSync(){},unlinkSync:p=>files.delete(p),
    renameSync(from,to){files.set(to,files.get(from));files.delete(from)}
  }
  const {AtomicFile:a}=arkts('core/AtomicFile',['AtomicFile'],{fileIo:io})
  const fresh={id:'clip-19',text:'中文✓🎤'}
  for(const char of ['ü','中','🎤'])for(let n=1;n<Buffer.byteLength(char);n++){
    files.set(path,Buffer.concat([Buffer.from('{"id":"clip-19","text":"'),Buffer.from(char).subarray(0,n)]))
    a.appendLine(path,JSON.stringify(fresh))
    const text=a.readText(path)
    assert.deepEqual(JSON.parse(text.split('\n')[1]),fresh)
  }
  const {EnvSound:env}=arkts('core/EnvSound',['EnvSound'],{AtomicFile:a,fileIo:io,
    hilog:{info(){}},EnvSoundRules:{defaultSettings:()=>({})}})
  const entry={segmentId:'clip-19',startAt:1,endAt:2,restored:false}
  a.writeText(path,JSON.stringify(entry)+'\n')
  const before=Buffer.from(files.get(path))
  env.ctx=ctx
  env.inited=true
  const row=env.findRow(ctx,entry.segmentId)
  short=true
  assert.equal(env.saveCorrection(ctx,row,true,true),false)
  assert.equal(row.restored,false)
  assert.ok(files.get(path).equals(before))
  assert.equal(files.has(path+'.tmp'),false)
  short=false
  io.renameSync(path,path+'.bak')
  env.rowsLoaded=false
  const restored=env.findRow(ctx,entry.segmentId)
  assert.equal(restored.restored,false)
  assert.ok(env.saveCorrection(ctx,restored,true,true))
  assert.equal(JSON.parse(a.readText(path)).reportedWrong,true)
})
