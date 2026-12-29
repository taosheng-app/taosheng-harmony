import { test } from 'node:test'
import assert from 'node:assert/strict'
import { modelHarness } from './model_harness.mjs'

const model = { id: 'm', name: '自定义', model: 'qwen-flash', baseUrl: 'https://test.cn-beijing.maas.aliyuncs.com/compatible-mode/v1', apiKey: 'example' }
const sample = { events: [{ title: '看图', summary: '内容', evidence: { title: [1], summary: [1] }, from: 1, to: 1 }], items: [{ category: '待办', content: '带地图', line: 1 }] }
const packet = data => JSON.stringify({ choices: [{ message: { content: JSON.stringify(data) } }] })

test('改服务商名字不改变思考方式，未知地址不附带私有字段', () => {
  const { applyModelOptions } = modelHarness()
  function body(url, name, deep = false) {
    const b = { model: name, temperature: 0.2, max_tokens: 12000 }
    applyModelOptions(url, b, deep, true)
    return b
  }
  assert.equal(body(model.baseUrl, 'qwen-plus', true).enable_thinking, true)
  assert.equal(body(model.baseUrl, 'qwen-flash').enable_thinking, false)
  assert.equal(body('https://dashscope.aliyuncs.com.example.org', 'qwen-plus').enable_thinking, undefined)
  assert.equal(body('https://api.deepseek.com', 'deepseek-flash').thinking.type, 'disabled')
  assert.equal(body('https://api.deepseek.com', 'deepseek-flash', true).response_format, undefined)
  assert.equal(body('https://api.siliconflow.cn/v1', 'deepseek-ai/deepseek-v4.1-flash').enable_thinking, false)
  const kimi = body('https://api.moonshot.cn/v1', 'kimi-k3.1-pro')
  assert.equal(kimi.max_tokens, undefined)
  assert.equal(kimi.max_completion_tokens, 16384)
  assert.equal(kimi.temperature, undefined)
  assert.equal(body('https://nowhere.invalid', 'example').reasoning_effort, undefined)
})

test('连通检测拒绝空内容、代理网页、伪成功和错误体，不回显远端原文', async () => {
  for (const content of ['{}', '<html>err</html>', '{"choices":[{"message":{"content":" "}}]}']) {
    const { Providers } = modelHarness(async () => new Response(content))
    const probe = await Providers.test(model)
    assert.equal(probe.ok, false)
    assert.equal(probe.msg.includes(content), false)
  }
  const { Providers } = modelHarness(async () => new Response('private payload', { status: 401 }))
  assert.doesNotMatch((await Providers.test(model)).msg, /private/)
})

test('多批整理按批内编号请求，结果映射回当天的原话和待办', async () => {
  let body
  const { run } = modelHarness(async (url, opts) => {
    body = JSON.parse(opts.extraData)
    return new Response(packet(sample))
  })
  const r = await run(model, ['前一批', '带地图', '下一批'], 1, 2)
  assert.equal(body.enable_thinking, false)
  assert.match(body.messages[1].content, /\[1\].*带地图/)
  assert.doesNotMatch(body.messages[1].content, /前一批|下一批/)
  assert.equal(r.ok, true)
  assert.equal(r.events[0].from, 2)
  assert.equal(r.events[0].to, 2)
  assert.equal(r.items[0].rowId, 'r2')
})

test('错误编号不跨批绑定，失败信息不泄漏原文', async () => {
  for (const s of [{}, { events: [{ from: 1, to: 2 }], items: [] }]) {
    const { run } = modelHarness(async () => new Response(packet(s)))
    const result = await run(model, ['甲', '乙'], 0, 1)
    assert.equal(result.ok, false)
    assert.equal(result.failKind, 'format')
  }
  const { run } = modelHarness(async () => new Response('private', { status: 403 }))
  const denied = await run(model, ['甲'])
  assert.equal(denied.ok, false)
  assert.match(denied.detail, /403/)
  assert.doesNotMatch(denied.detail, /private/)
})

test('并发的流式整理独立保留模型和行号，SSE 在中文半字处分片', async () => {
  const { run } = modelHarness(async (url, opts) => {
    const b = JSON.parse(opts.extraData)
    const label = b.model
    const data = JSON.stringify({ ...sample, events: [{ title: label, summary: '内容', evidence: { title: [1], summary: [1] }, from: 1, to: 1 }] })
    const raw = new TextEncoder().encode('data: ' + JSON.stringify({ choices: [{ delta: { content: data }, finish_reason: 'stop' }] }) + '\n\ndata: [DONE]\n\n')
    if (label === '甲') await new Promise(resolve => setImmediate(resolve))
    return new Response(new ReadableStream({ start(c) { for (const byte of raw) c.enqueue(Uint8Array.of(byte)); c.close() } }), { headers: { 'content-type': 'text/event-stream' } })
  })
  const [a, b] = await Promise.all([run({ ...model, model: '甲' }, ['先说一次', '甲'], 1), run({ ...model, model: '乙' }, ['乙'])])
  assert.equal(a.events[0].title, '甲')
  assert.equal(a.events[0].from, 2)
  assert.equal(b.events[0].title, '乙')
  assert.equal(b.events[0].from, 1)
})

test('重做临时指定的模型不覆盖主用，删除或禁用后不静默改送其他地址', () => {
  const { Digest, Providers } = modelHarness()
  Providers.loaded = true
  Providers.items = [{ ...model, id: 'A', enabled: true }, { ...model, id: 'B', enabled: true }]
  Providers.primary = 'B'
  assert.equal(Digest.candidates({}, 'A')[0].id, 'A')
  assert.equal(Digest.candidates({})[0].id, 'B')
  assert.equal(Providers.primary, 'B')
  Providers.items[0].enabled = false
  assert.throws(() => Digest.candidates({}, 'A'), /停用/)
})
