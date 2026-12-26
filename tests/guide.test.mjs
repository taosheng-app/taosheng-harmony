import assert from 'node:assert/strict'
import { test } from 'node:test'
import { arkts } from './arkts.mjs'

test('在首个备份时刻之前和刚重设定时后，没有历史失败警告', () => {
  const { healthReport } = arkts('core/SettingsHealth', ['healthReport'])
  const now = new Date(2026, 11, 27, 8).getTime()
  const flags = { now, micGranted: true, notifGranted: true, locationOn: false,
    listening: true, inQuietPeriod: false, manualPaused: false, transcriptReady: true,
    stalePending: 0, modelReady: true, autoBackup: true, autoBackupAt: '23:00',
    lastBackupAt: 0, backupEnabledAt: now - 30000, autoPush: false, lastPushOk: true }
  const problems = data => healthReport(data).issues.map(i => i.id)
  assert.equal(problems(flags).length, 0)
  assert.equal(problems({ ...flags, backupEnabledAt: now - 86400000 }).includes('backup'), true)
  assert.equal(problems({ ...flags, autoPush: true, pushChannel: 'mail', mailReady: false }).includes('push-config'), true)
})

test('服务商模板没有凭据，百炼工作空间必须填完整且不可插入其他网址', () => {
  const { MODEL_CATALOG, templateUrl } = arkts('core/ModelCatalog', ['MODEL_CATALOG', 'templateUrl'])
  assert.equal(new Set(MODEL_CATALOG.map(m => m.id)).size, MODEL_CATALOG.length)
  assert.equal(MODEL_CATALOG[0].id, 'deepseek')
  const ali = MODEL_CATALOG.find(t => t.id === 'dashscope')
  assert.equal(templateUrl(ali, 'demo-01'), 'https://demo-01.cn-beijing.maas.aliyuncs.com/compatible-mode/v1')
  for (const input of ['', '.localhost', 'a/b', 'https://not-allowed.invalid', 'host@x', 'a'.repeat(64)]) {
    assert.equal(templateUrl(ali, input), '')
  }
  for (const template of MODEL_CATALOG) {
    assert.ok(template.models.length && template.models[0].length)
    assert.ok(!template.apiKey)
    assert.equal(new URL(template.keyUrl).protocol, 'https:')
  }
})
