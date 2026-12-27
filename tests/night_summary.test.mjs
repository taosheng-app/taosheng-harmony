import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const totals = { nights: 5, avgSleepMs: 450 * 60000, snoreMs: 17 * 60000, cough: 2, talk: 4, awake: 3,
  md: 'not for the model', raw: 'excluded', at: 888 }
function load(ask) {
  return arkts('core/NightSummary', ['nightSummary', 'summaryText', 'nightStats'],
    { Digest: { ask }, Prompts: { text: (_, key) => key } })
}
test('夜里周报使用已配置的回顾模型和当前语言模板，只提交六项统计', async () => {
  let sent
  const { nightSummary } = load(async (_, prompt, raw, kind) => {
    sent = [prompt, JSON.parse(raw), kind]
    return { content: '{"text":"记录了 5 晚，平均每晚约 450 分钟。"}' }
  })
  assert.equal(await nightSummary({}, totals), '记录了 5 晚，平均每晚约 450 分钟。')
  assert.deepEqual(sent, ['night_week', { nights: 5, averageSleepMinutes: 450, possibleSnoringMinutes: 17,
    possibleCoughCount: 2, voiceCount: 4, wakingCount: 3 }, '回顾'])
})
test('未配置模型、异常统计、数字编造、诊断或嵌入链接时保留原周报', async () => {
  const { nightSummary } = load(async () => { throw Error('no provider') })
  assert.equal(await nightSummary({}, totals), '')
  let count = 0
  const invalid = load(async () => { count++; return { content: '{"text":"test"}' } })
  assert.equal(await invalid.nightSummary({}, { ...totals, cough: NaN }), '')
  assert.equal(count, 0)
  for (const text of ['约 600 分钟', '记录了 5.5 晚', '确诊睡眠障碍', '请访问 https://example.invalid', 'a\nb']) {
    const model = load(async () => ({ content: JSON.stringify({ text }) }))
    assert.equal(await model.nightSummary({}, totals), '')
  }
})
