import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const rules=arkts('core/screentime/ScreenRules',[
  'usageSessions','usageMillis','usageMinutes','usageAverage','usageByApp','usageTimeline'
])
const {usageSessions,usageMillis,usageMinutes,usageAverage,usageByApp,usageTimeline}=rules
const event=(id,at,type,pkg='app.test',cls='one')=>({id,at:at*1000,type,pkg,cls})
const same=(a,b)=>assert.deepEqual(JSON.parse(JSON.stringify(a)),b)
const ranges=rows=>rows.map(s=>[s.pkg,s.from/1000,s.until/1000])
const labelled=new Map([['app.test','App'],['b','Browser']])

test('锁屏、息屏和重启关闭使用段，系统桌面不计时',()=>{
  const events=[event(1,1,1),event(2,20,17),event(3,21,16),event(4,22,15),event(5,23,18),
    event(6,60,26),event(7,65,27),event(8,80,1,'com.android.systemui'),event(9,90,1,'com.miui.home'),
    event(10,120,1,'b'),event(11,150,1,'b')]
  same(ranges(usageSessions(events.reverse(),[],10000,260000,168000)),[
    ['app.test',10,20],['app.test',23,60],['b',120,168]
  ])
})

test('同应用短切换合并，用户删除和停用区间不重建',()=>{
  const events=[event(1,1,1),event(2,40,2),event(3,45,1,'app.test','two'),event(4,48,23),event(5,210,2,'app.test','two')]
  const cuts=[{code:'disabled',fromAt:68000,untilAt:74000},{code:'privacy_deleted',fromAt:63000,untilAt:72000},
    {code:'pull_failed',fromAt:180000,untilAt:220000},{code:'coverage_lag',fromAt:1,untilAt:160000}]
  const rows=usageSessions(events,cuts,0,300000,300000)
  same(ranges(rows),[['app.test',1,63],['app.test',74,180]])
  assert.equal(usageMillis(rows,0,300000),168000)
  assert.equal(usageTimeline(rows,labelled)[0].minutes,3)
})

test('分钟舍入、跨小时切割、同分的包名顺序与忽略空白日期',()=>{
  const rows=usageSessions([event(1,3570,1,'b'),event(2,3630,2,'b'),event(3,3640,1),event(4,3700,2)],[],0,7200000,7200000)
  same(usageByApp(rows,labelled,0,7200000),[
    {pkg:'app.test',name:'App',minutes:1},{pkg:'b',name:'Browser',minutes:1}])
  assert.equal(usageMinutes(usageMillis(rows,0,3600000)),1)
  assert.equal(usageMinutes(usageMillis(rows,3600000,7200000)),2)
  assert.equal(usageAverage([0,12,0,21]),17)
  assert.equal(usageAverage([0,0]),-1)
})

test('日历按本地午夜切分，跨日查看时只计算重叠时长',async()=>{
  const first=new Date(2026,2,7).getTime()
  const next=new Date(2026,2,8).getTime()
  const {ScreenArchive,usageDate}=arkts('core/screentime/ScreenArchive',['ScreenArchive','usageDate'],{
    ...rules, fileIo:{accessSync:()=>false}, RecordStream:{visit:async()=>{}}
  })
  const screen=new ScreenArchive('test')
  screen.first=first
  screen.last=next
  screen.through=next+400000
  screen.legacy=[event(1,next/1000-410,1),event(2,next/1000+130,2)]
  const report=await screen.report(next,false)
  assert.equal(report.minutes,2)
  assert.equal(report.previous,7)
  assert.equal(report.bars[0],2)
  assert.equal(report.bars.length,24)
  assert.equal(report.until,usageDate(next,1))
  assert.equal((await screen.appsInHour(next,0))[0].minutes,2)
})

test('无包名的熄屏、锁屏、重启仍切断前台时长，无归属的应用事件不能取代前台',()=>{
  for(const type of [16,17,26,27]) {
    const events=[event(1,1,1),event(2,5,1,'  '),event(3,8,23,''),event(4,10,type,''),event(5,16,15,'')]
    const out=usageSessions(events,[],0,15000,15000)
    same(ranges(out),[['app.test',1,10]])
    assert.equal(usageMillis(out,0,15000),9000)
  }
})

test('只在有迁入历史时展示屏幕时间，空文件或无法访问不会生成无效入口',()=>{
  const fileIo={accessSync:()=>false,statSync:()=>({size:0})}
  const {ScreenArchive}=arkts('core/screentime/ScreenArchive',['ScreenArchive'],{...rules,fileIo})
  const available=()=>ScreenArchive.available('test')
  assert.equal(available(),false)
  fileIo.accessSync=path=>path.endsWith('events.jsonl')
  assert.equal(available(),false)
  fileIo.statSync=()=>({size:28})
  assert.equal(available(),true)
  fileIo.accessSync=path=>path.endsWith('bounds.json')
  assert.equal(available(),true)
  fileIo.accessSync=()=>{throw Error('unreadable')}
  assert.equal(available(),false)
})
