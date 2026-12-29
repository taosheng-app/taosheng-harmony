import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const env = {hilog:{info(){},error(){},warn(){}}, AppFlags:{includeSituation:false}}
const core = (name, imports={}) => arkts('core/'+name,[name],{...env,...imports})[name]
const day = '2026-12-29'
const row = (id, sec, attrs={}) => ({id,day,startMs:1800000000000+sec*1000,durMs:700,spkName:'',text:id,...attrs})

test('补识别媒体尾句只影响本音源，不扩张时间区间，不拦截人工放行或对话链', () => {
  const a = core('Attribution',{MediaGuard:core('MediaGuard')})
  const seed = Array.from({length:15},(_,i)=>row('剧'+i,i*13,{spkProfile:'P2',durMs:12000}))
  const voice = (extra={}) => row('尾句',1000,{spkProfile:'P2',...extra})
  const overflow = [...seed,voice()].map(r=>({...r,spkProfile:'U7'}))
  assert.equal(a.admit(overflow).filed.at(-1).id,'尾句')
  const visitor = row('访客',920,{spkProfile:'U8'})
  const result = a.admit([...seed,visitor,voice()])
  assert.deepEqual(Array.from(result.filed,r=>r.id),['访客'])
  assert.equal(result.ranges[0].to,seed.at(-1).startMs+12000)
  for (const attrs of [{playbackDigest:2},{spkManual:true},{spkNotMe:true},{importId:'file'},{spkName:'家人'}]) {
    assert.equal(a.admit([...seed,voice(attrs)]).filed.at(-1).id,'尾句')
  }
  assert.equal(a.admit([...seed,row('家人',995,{spkName:'家人'}),voice()]).filed.length,2)
  assert.equal(a.admit([...seed,row('间隔过长',1100,{spkProfile:'P2'})]).filed.length,1)
})

test('满额溢出只在结算时允许充分、纯净、领先的唯一证据，不回写实时名称', () => {
  const Voiceprint = {ready:true,matchVec:vec=>({name:'甲',score:vec[0],second:'乙',secondScore:vec[1]})}
  const p = core('SpeakerProfile',{Voiceprint})
  const profile = (id,attrs={}) => ({day,id,locked:true,mixed:false,cen:[.75,.3],n:7,simSum:6,...attrs})
  p.rows = [profile('U7'),profile('U8',{cen:[.69,.3]}),profile('U9',{mixed:true,cen:[.91,.2]})]
  const result = p.resolve(day)
  assert.deepEqual(Array.from(result.values(),v=>v.name),['甲','',''])
  assert.ok(p.rows.every(r=>!r.name && !r.seeded))
  for (const attrs of [{mixed:undefined},{simSum:undefined},{simSum:4},{mixed:true},{n:3,simSum:3},{cen:[.7,.55]}]) {
    p.rows = [profile('U7',attrs)]
    assert.equal(p.resolve(day).get('U7').name,'')
  }
  p.rows = [profile('U7',{day:'yesterday'}),profile('P1',{locked:false,seeded:true}),profile('U7')]
  Voiceprint.norm = vec => vec
  assert.equal(p.resolve(day).get('U7').mergeInto,'P1')
  assert.equal(p.rows[0].day,'yesterday')
  assert.equal(p.rows.length,2)
})

test('重建时档案号复用不让未覆盖的句子继承新身份，重评保留人工与外放', () => {
  const j = core('Rejudge')
  const rows = [{},{spkManual:true,spkName:'手动'},{spkNotMe:true,spkName:''},{spkName:'外放'},{playbackDigest:2,spkName:'外放'},{}]
    .map((extra,i)=>row(String(i),i,{spkProfile:'P2',spkName:'旧',...extra}))
  const before = structuredClone(rows)
  const names = new Map([['P2',{name:'新',score:.8}],['U1',{mergeInto:'P2',name:'新',score:.8}]])
  assert.equal(j.applyProfiles(rows,names,new Map([['5','U1']])),1)
  assert.equal(j.applyProfiles(rows,names),1)
  assert.equal(rows[0].spkName+rows[0].spkProfile,'')
  assert.deepEqual(rows.slice(1,5),before.slice(1,5))
  assert.equal(rows[5].spkName+rows[5].spkProfile,'新P2')
})

test('导入讲座跨越现场专题，文件不占用专题，也不把同一时段的现场对话判成媒体',()=>{
  const topic = core('Topic')
  const lecture = Array.from({length:15},(_,i)=>row('讲座'+i,i*13,{importId:'audio',durMs:12000}))
  const session = {status:'Done',spans:[{startAt:lecture[0].startMs,endAt:lecture[4].startMs}]}
  topic.load=()=>[session]
  const live = row('现场',80)
  const rows = [...lecture.slice(0,8),live,...lecture.slice(8),row('专题内',20)]
  const outside = topic.outside({},rows)
  assert.equal(outside.length,16)
  assert.equal(topic.includesRow(session,lecture[0]),false)
  const a = core('Attribution',{MediaGuard:core('MediaGuard')})
  const input = a.digestInput(outside)
  assert.deepEqual(Array.from(input.filed,r=>r.id),rows.slice(0,-1).map(r=>r.id))
  assert.equal(input.ranges.length,0)
})
