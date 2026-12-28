import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { IntervalOptions: options } = arkts('features/settings/IntervalOptions', ['IntervalOptions'],
  { DIGEST_INTERVAL_MIN: 15, DIGEST_INTERVAL_MAX: 720 })

test('转写实时和整理 60 分钟各占一个选项，已保存的自定义分钟数可恢复', () => {
  assert.deepEqual([...options.choices(true)], [0,15,30])
  assert.deepEqual([...options.choices(false)], [15,30,60])
  assert.equal(options.index(true,true,45), 0)
  assert.equal(options.index(true,false,60), 3)
  assert.equal(options.index(false,false,60), 2)
  assert.equal(options.index(false,false,45), 3)
})

test('自定义间隔只接受完整的范围内整数', () => {
  for (const v of ['15','19','100','720']) assert.ok(options.valid(v))
  for (const v of ['','1','14','721','60m','1.5','-16','1e2']) assert.equal(options.valid(v),false)
})

test('技能列表读取一次历史，匹配技能，跳过试跑，保留最近失败状态', () => {
  const { Skills } = arkts('core/Skills',['Skills'])
  let reads = 0
  Skills.runs = () => {
    reads++
    return [
      {skillId:'b',at:2,trigger:'trial',result:'failed',detail:'preview'},
      {skillId:'a',at:3,result:'failed',detail:'failed'},
      {skillId:'a',at:1,result:'ok',detail:'ok'}
    ]
  }
  const [b,a] = Skills.listStatus({},[{id:'b',triggerType:'Manual'},{id:'a',triggerType:'Manual'}])
  assert.equal(reads,1)
  assert.equal(b.lastRunAt,0)
  assert.equal(a.lastFailed,true)
  assert.equal(a.lastResult,'failed')
})
