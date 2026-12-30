import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { HourIndex } = arkts('features/timeline/HourIndex', ['HourIndex'])
const { answerBlocks, plainAnswer } = arkts('features/ask/AnswerMarkdown', ['answerBlocks', 'plainAnswer'])
const entries = (...hours) => hours.map((hour, i) => ({hour,index:i*2+5,label:String(i)}))

test('少于六个事件或不足三个小时不显示刻度', () => {
  assert.equal(HourIndex.visible(entries(9,10,11,12,13)), false)
  assert.equal(HourIndex.visible(entries(9,9,9,10,10,10)), false)
  assert.equal(HourIndex.visible(entries(9,9,10,10,11,11)), true)
})

test('倒序按刻度跳到首个事件，拖动定位同一小时里的不同事件', () => {
  const list = entries(18,17,17,17,17,10)
  const bands = HourIndex.layout(list, 500)
  assert.equal(bands.length,3)
  assert.equal(bands[0].hour,18)
  assert.ok(bands[1].height > bands[0].height)
  assert.equal(list[HourIndex.pick(bands,bands[1].top + 45,false)].index,7)
  for (let i=0;i<list.length;i++) assert.equal(HourIndex.pick(bands,HourIndex.position(bands,i),true), i)
  assert.equal(HourIndex.pick(bands,-20,true),0)
  assert.equal(HourIndex.pick(bands,2000,true),5)
})

test('受限空间与空数据不会越界', () => {
  const bands = HourIndex.layout(entries(7,8,9,10,11,12), 108)
  assert.equal(bands[5].top+bands[5].height,108)
  assert.equal(HourIndex.pick([],0,true),-1)
  assert.equal(HourIndex.layout([],100).length,0)
})

test('回答的换行、缩进、编号、引用与表格在复制时保留，角标单独显示', () => {
  const text = '## 安排\n1. **周五[^12]**\n  - *导览图*\n2、调整 ~~旧版~~\n> 沿河走查\n---\n|事项|日期|\n|:---|---:|\n|录音|周六|'
  const rows = answerBlocks(text)
  assert.equal(rows[1].spans[0].bold,true)
  assert.equal(rows[1].spans[1].kind,'ref')
  assert.equal(rows[1].spans[1].text,'12')
  assert.equal(rows[2].spans[0].kind,'italic')
  assert.equal(rows[3].spans[1].kind,'strike')
  assert.equal(plainAnswer(text),'安排\n1. 周五\n  • 导览图\n2. 调整 旧版\n> 沿河走查\n\n事项 · 日期\n录音 · 周六')
})

test('代码中的引用符号不被解析，流式未闭合角标不外露', () => {
  assert.equal(plainAnswer('示例 `[^2]`\n第二行[^3'),'示例 [^2]\n第二行')
  assert.equal(answerBlocks('a\r\nb\n\nc').length,2)
  assert.equal(plainAnswer('1.5 倍\n\n**草稿'),'1.5 倍\n草稿')
})

test('保留文件名中连续的下划线', () => {
  assert.equal(plainAnswer('audio__01__raw.wav 和 clip__02.wav'), 'audio__01__raw.wav 和 clip__02.wav')
  assert.equal(plainAnswer('__标题__'), '标题')
})

const { TimelineCategories } = arkts('features/timeline/TimelineEvents', ['TimelineCategories'])
const { filterOptions, eventPeople, toggleFilter, TimelineScope } = arkts(
  'features/timeline/TimelineFilters', ['filterOptions', 'eventPeople', 'toggleFilter', 'TimelineScope'],
  { TimelineCategories })

test('今天和记忆按事件统计人物，忽略媒体、本人及重复姓名，再点选中项取消', () => {
  const events = [
    { scene: '日常', people: [' 小周 ', '小周', ' 我 ', '', '甲', '乙', '丙', '丁', '戊'] },
    { scene: '会议', people: [' 小周 '] },
    { scene: '媒体', people: ['小周'] }
  ]
  for (const scope of [TimelineScope.Today, TimelineScope.Diary]) {
    const opts = filterOptions(scope, events, new TimelineCategories([], new Map()), () => false)
    const names = opts.filter(o => o.key.startsWith('p:'))
    assert.equal(names.length, 5)
    assert.equal(names[0].key, 'p:小周')
    assert.equal(names[0].count, 2)
    assert.equal(events.filter(e => eventPeople(e).includes('小周')).length, names[0].count)
    assert.equal(toggleFilter('all', names[0].key), names[0].key)
    assert.equal(toggleFilter(names[0].key, names[0].key), 'all')
    assert.equal(toggleFilter('meeting', 'all'), 'all')
  }
})

test('跨行分类按原来的提取顺序和次数显示，切换日期不串行', () => {
  const items = [{rowId:'z',category:'灵感'}, {rowId:'a',category:'备忘'},
    {rowId:'a',category:'灵感'}, {rowId:'removed',category:'待办'}, {rowId:'a',category:''}]
  const cats = new TimelineCategories(items, new Map([['a',1],['z',4]]))
  const event = {from:1,to:4,scene:'媒体',people:[]}
  assert.deepEqual(Array.from(cats.counts(event), v=>[v.category,v.count]), [['灵感',2],['备忘',1],['其他',1]])
  assert.equal(cats.has(event,['待办']),false)
  assert.equal(cats.has({from:2,to:3},['灵感']),false)
  assert.equal(filterOptions(TimelineScope.Today,[event],cats,()=>false).some(x=>x.key==='idea'),false)
  assert.equal(filterOptions(TimelineScope.Diary,[event],cats,()=>false).some(x=>x.key==='idea'),true)
  assert.equal(new TimelineCategories(items, new Map()).counts(event).length,0)
})
