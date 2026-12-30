import test from 'node:test'
import assert from 'node:assert/strict'
import {arkts} from './arkts.mjs'

const ctx={filesDir:'files',cacheDir:'cache'}
const path='files/env_sounds.jsonl'
const day='2026-12-30'
const midnight=new Date(2026,11,30).getTime()

function row(id,start,extra={}) {
  return {segmentId:id,startAt:start,endAt:start+2000,path:'',verdict:'Media',tags:['Water'],sounds:[],
    hold:true,skipped:false,reason:'中文记录🎧'.repeat(14),...extra}
}

function history(count=1450) {
  const list=Array.from({length:count},(_,i)=>row('片段'+i,midnight-(count-i)*864000))
  list.push(row('跨天',midnight-1000),row('今天',midnight+20000),row('早期',midnight-3000000000))
  const files=new Map([[path,Buffer.from(list.map(r=>JSON.stringify(r)).join('\n')+'\n')]])
  const info={read:0,short:false,stamp:1}
  const fileIo={
    OpenMode:{READ_ONLY:1,CREATE:2,READ_WRITE:4,TRUNC:8,WRITE_ONLY:16,APPEND:32},WhenceType:{SEEK_SET:0},
    accessSync:p=>files.has(p),statSync:f=>({size:files.get(f.p??f).length,ino:123,mtimeNs:info.stamp}),
    openSync(p,flags){if(flags&8)files.set(p,Buffer.alloc(0));return {fd:{p,pos:0}}},
    lseek:(f,at)=>f.pos=at,
    readSync(f,b){
      const n=b.byteLength-(info.short&&f.p===path?1:0)
      const part=files.get(f.p).subarray(f.pos,f.pos+n)
      new Uint8Array(b).set(part)
      if(f.p===path)info.read+=part.length
      return part.length
    },
    readTextSync:p=>files.get(p).toString(),
    writeSync(f,b){
      const data=Buffer.from(b)
      files.set(f.p,Buffer.concat([files.get(f.p)??Buffer.alloc(0),data]))
      return data.length
    },
    closeSync(){},fsyncSync(){},unlinkSync:p=>files.delete(p),
    renameSync(from,to){files.set(to,files.get(from));files.delete(from)}
  }
  const {AtomicFile}=arkts('core/AtomicFile',['AtomicFile'],{fileIo})
  const util={TextDecoder:{create:()=>({decodeToString:bytes=>new TextDecoder().decode(bytes)})}}
  const {EnvPages}=arkts('core/EnvPages',['EnvPages'],{fileIo,AtomicFile,util})
  function open() {
    const {EnvSound:e}=arkts('core/EnvSound',['EnvSound'],{fileIo,AtomicFile,EnvPages,
      EnvSoundRules:{defaultSettings:()=>({})},hilog:{info(){}},ENV_VERDICT_KEEP:'Keep', ENV_VERDICT_MEDIA:'Media'})
    info.read=0
    e.init(ctx)
    return e
  }
  return {files,info,open,list}
}

test('首屏不读历史，重启按天读页，跨天、补录、段号和整理过滤与原文件一致',()=>{
  const {open,files,info}=history()
  let e=open()
  assert.equal(info.read,0)
  assert.equal(e.flagged(ctx,day).length,1)
  assert.ok(e.pages)
  e=open()
  assert.equal(info.read,0)
  assert.deepEqual(Array.from(e.flagged(ctx,day),x=>x.row.segmentId),['今天'])
  assert.ok(info.read>0&&info.read<files.get(path).length/3)
  const read=info.read
  assert.equal(e.firstRowEndingAfter(midnight),e.rows.findIndex(r=>r.segmentId==='跨天'))
  assert.equal(e.findRow(ctx,'今天').startAt,midnight+20000)
  assert.equal(info.read,read)
  assert.equal(e.findRow(ctx,'片段1').segmentId,'片段1')
  const input=[{id:'片段88#1'},{id:'片段900#2'},{id:'今天',playbackDigest:2},{id:'其他'}]
  assert.deepEqual(Array.from(e.filterForDigest(ctx,input)),input.slice(2))
  const late=row('补录',midnight+5000)
  e.insertRow(late)
  e.appendRowDisk(ctx,late)
  e=open()
  assert.deepEqual(Array.from(e.flagged(ctx,day),x=>x.row.segmentId),['补录','今天'])
  assert.ok(info.read<files.get(path).length/3)
})

test('按页纠错必须完整读取，短读不覆盖文件，缓存损坏或同尺寸替换后重新索引',()=>{
  const {open,files,info,list}=history()
  let e=open()
  const first=e.findRow(ctx,'今天')
  const original=files.get(path)
  info.short=true
  assert.equal(e.saveCorrection(ctx,first,true,true),false)
  assert.equal(files.get(path),original)
  info.short=false
  e=open()
  const target=e.findRow(ctx,'今天')
  assert.equal(e.saveCorrection(ctx,target,true,true),true)
  assert.deepEqual([target.restored,target.reportedWrong,target.hold],[true,true,false])
  const rows=files.get(path).toString().trim().split('\n').map(JSON.parse)
  assert.equal(rows.length,list.length)
  assert.equal(rows.find(r=>r.segmentId==='今天').reportedWrong,true)
  assert.ok(rows.find(r=>r.segmentId==='片段1').hold)
  e=open()
  assert.ok(e.findRow(ctx,'今天').reportedWrong)
  files.set(path,Buffer.from(files.get(path).toString().replace('今天','当日')))
  info.stamp++
  e=open()
  assert.equal(e.findRow(ctx,'今天'),undefined)
  assert.ok(e.findRow(ctx,'当日').reportedWrong)
  files.set('cache/env-pages-v1.jsonl',Buffer.from('{"partial":'))
  e=open()
  assert.ok(e.findRow(ctx,'当日').reportedWrong)
})
