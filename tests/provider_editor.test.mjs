import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const catalog = arkts('core/ModelCatalog', ['MODEL_CATALOG', 'templateUrl'])
const opts = arkts('core/ModelOptions', [
  'endpoint', 'editCredential', 'lookupTemplate', 'modelIds', 'balanceAllowed', 'balanceField', 'readBalance'
], catalog)
const row = { id: 'example', baseUrl: 'https://provider.example/v1', apiKey: 'synthetic', model: 'demo' }

test('编辑沿用同一地址的凭据，只改名称或模型不需要重填，地址变更后不转用', () => {
  assert.equal(opts.editCredential(row, row.baseUrl + '///', ''), 'synthetic')
  for (const url of ['http://provider.example/v1', 'https://provider.example/api', 'https://provider.example.invalid/v1']) {
    assert.equal(opts.editCredential(row, url, ''), '')
  }
  assert.equal(opts.editCredential(row, 'https://new.example/v1', ' new '), 'new')
  assert.equal(opts.editCredential(row, row.baseUrl, 'a\r\nX: b'), '')
  assert.equal(opts.endpoint('https://owner@example.org'), '')
  assert.equal(opts.endpoint('https://user.example/path?auth=x'), '')
  assert.equal(opts.endpoint('http://[::1]:8282/v1/'), 'http://[::1]:8282/v1')
})

test('可按旧地址识别预设，模板 ID 不得将其他域名当成预设', () => {
  for (const t of catalog.MODEL_CATALOG) {
    const base = catalog.templateUrl(t, 'example-02')
    assert.equal(opts.lookupTemplate({ baseUrl: base + '/' }).id, t.id)
    assert.equal(opts.lookupTemplate({ baseUrl: 'https://example.invalid/v1', templateId: t.id }), undefined)
    if (t.balanceUrl) assert.ok(opts.balanceAllowed(base, t.balanceUrl, t.balancePath))
  }
})

test('模型列表去重并过滤异常 ID，余额只读指定数字字段，保留真实零值', () => {
  assert.deepEqual([...opts.modelIds('{"data":[{"id":"abc/2:free"},{"id":"abc/2:free"},{"id":"invalid\\nname"},null]}')], ['abc/2:free'])
  assert.equal(opts.modelIds('<html>').length, 0)
  assert.equal(opts.balanceField('{"items":[{"remaining":"0.000"}]}', 'items.0.remaining'), '0.000')
  assert.equal(opts.balanceField('{"available":0}', 'available'), '0')
  assert.equal(opts.balanceField('{"data":{"v":-0.1}}', 'data.v'), '-0.1')
  for (const bad of ['<html>', 'null', '{}', '{"v":true}', '{"v":"NaN"}', '{"v":"message"}', '{"v":{}}']) {
    assert.equal(opts.balanceField(bad, 'v'), '')
  }
})

test('余额查询拒绝跨域和重定向，模型列表使用选中端点且不传录音或上下文', async () => {
  const calls = []
  let closed = 0
  const http = { HttpDataType: { STRING: 'string' }, RequestMethod: { GET: 'GET' },
    createHttp: () => ({
      request: async (url, data) => {
        calls.push({ url, data })
        return { responseCode: 200, result: '{"balance":0,"data":[{"id":"demo"}]}' }
      }, destroy: () => { closed++ }
    })
  }
  const { ModelQuery } = arkts('core/ModelQuery', ['ModelQuery'], { ...opts, http })
  for (const url of ['https://provider.example.fake/balance', 'https://provider.example:888/balance',
    'https://provider.example@other.example/', 'http://provider.example/balance', 'https://a.example/']) {
    assert.equal(await ModelQuery.balance({ ...row, balanceUrl: url, balancePath: 'balance' }), '')
  }
  assert.equal(calls.length, 0)
  assert.equal(await ModelQuery.balance({ ...row, balanceUrl: 'https://provider.example/balance', balancePath: 'balance' }), '0')
  assert.deepEqual([...await ModelQuery.models(row)], ['demo'])
  assert.equal(calls[1].url, 'https://provider.example/v1/models')
  assert.equal(closed, 2)
  for (const { data } of calls) {
    assert.equal(data.method, 'GET')
    assert.equal(data.maxRedirects, 0)
    assert.equal(data.usingCache, false)
    assert.equal(data.extraData, undefined)
  }
})

test('多币种优先人民币，字段缺失不能作零处理', () => {
  const url = 'https://api.deepseek.com/user/balance'
  const payload = { balance_infos: [{ currency: 'USD', total_balance: '5' }, { currency: 'CNY', total_balance: '0.05' }] }
  const read = () => opts.readBalance(JSON.stringify(payload), url, 'balance_infos.0.total_balance')
  assert.deepEqual({ ...read() }, { unit: 'CNY', value: '0.05' })
  delete payload.balance_infos[1].total_balance
  assert.equal(read().value, '')
  payload.balance_infos.pop()
  assert.deepEqual({ ...read() }, { unit: 'USD', value: '5' })
})

function monitor() {
  const data = new Map()
  const state = {
    row: { ...row, keyRef: 'ref-1', balanceUrl: 'https://provider.example/balance', balancePath: 'total' },
    reading: { value: '1', unit: '' }, access: true, messages: [], calls: 0
  }
  const { BalanceMonitor, reminderAmount } = arkts('core/BalanceMonitor', ['BalanceMonitor', 'reminderAmount'], {
    ...opts, Providers: { ordered: () => [state.row] }, $r: k => k, UiLanguage: { text: k => k },
    ModelQuery: { async reading() { state.calls++; return state.reading }, label: r => r.value },
    notificationManager: { ContentType: {}, async isNotificationEnabled() { return state.access },
      async publish(n) { state.messages.push(n) } },
    preferences: { getPreferencesSync: () => ({
      getSync: (key, def) => data.get(key) ?? def, putSync: (key, value) => data.set(key, value),
      flushSync: () => { if (state.fail) throw Error('disk') }
    }) }
  })
  return { alert: BalanceMonitor, amount: reminderAmount, state, data }
}

test('余额检查由用户开启，按账号隔离，超限或失败的写入不会覆盖原规则', async () => {
  const { alert, amount, state, data } = monitor()
  const ctx = {}
  for (const s of ['-1', '', '.2', '1e4', 'Infinity', '1.555', '10000.01']) assert.equal(amount(s), -1)
  assert.equal(amount('0.01'), 0.01)
  alert.tick(ctx)
  assert.equal(state.calls, 0)
  assert.ok(alert.save(ctx, state.row, 2))
  assert.equal(alert.amount(ctx, { ...state.row, keyRef: 'ref-2' }), 0)
  assert.equal(alert.amount(ctx, { ...state.row, balancePath: 'other' }), 0)
  state.fail = true
  assert.equal(alert.save(ctx, state.row, 9), false)
  assert.equal(alert.amount(ctx, state.row), 2)
  assert.ok(!JSON.stringify([...data]).includes(state.row.apiKey))
})

test('低余额只报一次，恢复后再次提醒，失败及切换账号时忽略迟到结果', async () => {
  const { alert, state } = monitor()
  const ctx = {}
  alert.save(ctx, state.row, 2)
  const query = async value => {
    state.reading = { value, unit: '' }
    return await alert.query(ctx, state.row)
  }
  state.access = false
  await query('0')
  state.access = true
  await query('')
  assert.equal(state.messages.length, 0)
  await query('1')
  await query('')
  await query('1.99')
  assert.equal(state.messages.length, 1)
  await query('2')
  await query('0')
  assert.equal(state.messages.length, 2)
  await query('5')
  const late = query('1')
  state.row = { ...state.row, keyRef: 'ref-2' }
  assert.equal(await late, '')
  assert.equal(state.messages.length, 2)
})

test('后台同一小时合并查询，关闭后不继续', async () => {
  const { alert, state } = monitor()
  const ctx = {}
  alert.save(ctx, state.row, 2)
  alert.tick(ctx, 1000)
  alert.tick(ctx, 1001)
  await new Promise(resolve => setImmediate(resolve))
  alert.tick(ctx, 3599999)
  assert.equal(state.calls, 1)
  alert.tick(ctx, 3601001)
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(state.calls, 2)
  alert.save(ctx, state.row, 0)
  alert.tick(ctx, 7201002)
  assert.equal(state.calls, 2)
})
