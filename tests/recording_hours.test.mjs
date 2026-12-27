import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

function load(writeText = () => {}) {
  return arkts('core/Quiet', ['Quiet', 'ALL_DAYS', 'WORKDAYS'], { AtomicFile: { writeText }, hilog: { info() {} } })
}
test('录音时段按开始日归属，起点可录、终点停录，跨夜不截断', () => {
  const { Quiet, WORKDAYS, ALL_DAYS } = load()
  const monday = new Date(2026, 11, 21).getTime()
  for (const [start, end, days] of [[540,1200,ALL_DAYS],[540,1200,WORKDAYS],[1380,420,WORKDAYS],[0,0,WORKDAYS],[660,660,0x41]]) {
    const rules = Quiet.recordingHours(start,end,days,'test','outside')
    for (let day=0;day<7;day++) {
      for (const t of [0,1,start-1,start,start+1,end-1,end,end+1,1439].filter(v => v>=0 && v<1440)) {
        const previous = end<=start && t<end
        const record = (start===end || (end>start ? start<=t && t<end : start<=t || t<end)) &&
          (days & (1 << ((day+(previous?6:0))%7))) > 0
        assert.equal(!Quiet.windowAt(rules,monday+(day*1440+t)*60000),record,[start,end,days,day,t].join('/'))
      }
    }
  }
  assert.equal(Quiet.recordingHours(0,0,ALL_DAYS,'h','x').length,0)
  assert.equal(Quiet.recordingHours(0,1,0,'h','x').length,0)
})
test('冲突仅在实际重叠时报出，替换一次落盘，失败不改变原时段', () => {
  let data, writes=0, fail=false
  const { Quiet } = load((_,v)=>{if (fail) throw Error(); data=JSON.parse(v); writes++})
  assert.equal(Quiet.overlap(1200,420,420,1200),false)
  assert.equal(Quiet.overlap(1380,420,60,90),true)
  assert.equal(Quiet.overlap(0,0,1380,60),true)
  const make = day => Quiet.recordingHours(500,1100,day,'h'+day,'outside')
  const ctx={filesDir:'/test'}
  assert.equal(Quiet.applyHours(ctx,make(1)),true)
  assert.equal(writes,1)
  fail=true
  assert.equal(Quiet.applyHours(ctx,make(2)),false)
  assert.equal(Quiet.all().filter(r=>r.enabled).length,2)
  fail=false
  assert.equal(Quiet.applyHours(ctx,make(2)),true)
  assert.equal(writes,2)
  assert.deepEqual(data.rules.map(r=>r.enabled),[false,false,true,true])
})
