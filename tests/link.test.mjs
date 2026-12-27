import {test} from 'node:test'
import assert from 'node:assert/strict'
import {crypt,rules,testKeys,defaultSelection,utf8} from './link_host.mjs'

test('Android AgentLink348Test fixed interoperability vector',()=>{
  const input=utf8('TaoSheng 348\n')
  const pair=crypt.sealDocument(testKeys,'digest','2026-12-14',input)
  assert.equal(pair.id,'c0024ec0ca62086518a03e3278896939')
  assert.equal(Buffer.from(pair.bytes).toString('hex'),
    '9fe25f132d55baaa870b429fc8e9ca53e7822de37ac1724c82d51c9d20de724f'+
    'fad96c22f7be90dbe173c80dc53fffb150533ce7b6a54e62f2b52df8c46655fe')
  assert(input.every(v=>v===0))
  assert(rules.validLink(crypt.linkId()))
  assert(crypt.keyMaterial(crypt.linkKeys()))
  assert.match(crypt.makeCode(),/^[0-9a-f]{32}$/)
  assert.notDeepEqual(crypt.sealIndex(testKeys,'{}'),crypt.sealIndex(testKeys,'{}'))
})

test('30 分钟开放、成功后续期、两小时绝对上限与校时关闭',()=>{
  const now=Date.now(),m=rules.MINUTE_MS
  const gate=rules.opening(now)
  assert(rules.within(gate,now))
  assert(!rules.within(gate,now-1))
  assert(!rules.within(gate,now+30*m))
  for(const i of [20,40,60,80,100,110]){
    rules.renew(gate,now+i*m)
    assert.equal(gate.until,now+Math.min(120,i+30)*m)
  }
  const later=rules.opening(now+111*m,crypt.linkId(),gate)
  assert.equal(later.latest,now+120*m)
  assert(!rules.renew(later,now+121*m))
})

test('整理优先、周四归月、跨年跨月、早期无数据周跳过，指定日期不回溯至周一',()=>{
  const today='2027-01-02',s=defaultSelection()
  const plans=()=>rules.packSpecs(today,s,['2024-12-10','2026-01-01','2027-01-03'])
  assert.equal(plans().length,15)
  assert.equal(plans()[0].label,'2026年12月第5周')
  assert.equal(plans()[0].to,'2027-01-03')
  assert.equal(plans()[0].from,'2026-12-28')
  assert.equal(plans().at(-1).kind,'library')
  s.range.span='month'
  assert.equal(plans().length,6)
  s.range.span='all'
  assert.equal(plans().length,17)
  s.range={span:'since',since:'2026-12-25'}
  s.requested.transcript=true
  assert.deepEqual([...plans()].map(p=>p.kind),['digest','digest','library','transcript','transcript'])
  assert.deepEqual([...plans()].map(p=>p.from),['2026-12-28','2026-12-25','2026-12-25','2026-12-28','2026-12-25'])
  assert.equal(rules.validDay('2026-02-29'),false)
  assert.equal(rules.weekLabel('2027-01-10'),'2027年1月第1周')
  assert.equal(rules.startOf({span:'month',since:''},'2026-03-15',''),'2026-02-09')
})

test('用户关闭与系统不可用分开标注，原话默认关闭，非法范围不回退为全量',()=>{
  const s=defaultSelection()
  s.available.places=false
  s.requested.screen=false
  const scope=rules.scopeOf(s)
  assert.deepEqual([...scope.closed],['原话','屏幕时间'])
  assert.deepEqual([...scope.disabled],['位置足迹'])
  assert.equal(scope.enabled.sleep,true)
  assert.equal(scope.enabled.places,false)
  s.range.span='since'
  s.range.since='bad'
  assert.throws(()=>rules.scopeOf(s))
})
