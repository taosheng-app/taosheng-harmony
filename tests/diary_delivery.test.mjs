import assert from 'node:assert/strict'
import test from 'node:test'
import {arkts} from './arkts.mjs'

const day = (d) => new Date(2026, 11, d, 18).getTime()
const hilog = {info() {}}

function setup() {
  const values = new Map()
  class DeviceFiles {
    read(key) { return values.get('files/' + key) ?? '' }
    write(key, value) { values.set('files/' + key, value) }
  }
  const store = {
    putSync: (k, v) => values.set(k, v),
    getSync: (k, v) => values.get(k) ?? v,
    deleteSync: k => values.delete(k),
    hasSync: k => values.has(k),
    flushSync: () => {}
  }
  const preferences = {getPreferencesSync: () => store}
  const {Settings, AppFlags} = arkts('core/Settings', ['Settings', 'AppFlags'],
    {PLAYBACK_NORMAL: 'Digest', preferences, hilog, DeviceFiles})
  const {Nutstore} = arkts('core/Nutstore', ['Nutstore'], {hilog})
  Nutstore.loaded = true
  Nutstore.account = 'test'
  const sent = []
  Nutstore.ensureDir = async () => true
  Nutstore.put = async (_, name, text) => {
    sent.push(name.slice(0, -3))
    assert.equal(text, 'sample')
    return {ok: true}
  }
  const {DayDiary, diaryDays} = arkts('core/DayDiary', ['DayDiary', 'diaryDays'],
    {AppFlags, Settings, Nutstore, hilog})
  DayDiary.buildMarkdown = (_ctx, a, b, lines) => {
    assert.equal(a, b)
    assert.equal(lines, false)
    return 'sample'
  }
  assert.equal(Settings.saveDiaryCloudSync({}, true), true)
  return {Settings, DayDiary, diaryDays, Nutstore, sent, values}
}

test('按自然日补到今天，首次两天且不超过今天和前 30 天，损坏进度不改写', async () => {
  const {DayDiary, diaryDays, Settings, sent} = setup()
  assert.equal(diaryDays(day(4), '2025-03-28', 0).length, 31)
  assert.deepEqual([...diaryDays(day(4), '2027-01-02', 0)], ['2026-12-03','2026-12-04'])
  await DayDiary.syncCloud({}, day(1))
  assert.deepEqual(sent.splice(0), ['2026-11-30', '2026-12-01'])
  await DayDiary.syncCloud({}, day(4))
  assert.deepEqual(sent, ['2026-12-01','2026-12-02','2026-12-03','2026-12-04'])
  assert.equal(Settings.diaryFrom({}), '2026-12-04')
  Settings.markDiaryFrom({}, '2026-02-30')
  assert.equal((await DayDiary.syncCloud({}, day(5))).failed, 1)
  assert.equal(Settings.diaryFrom({}), '2026-02-30')
})

test('当日有一份失败不越过缺口，进程中断和网络恢复后仍可重试', async () => {
  const {DayDiary, Settings, Nutstore, sent} = setup()
  const save = Nutstore.put
  Nutstore.put = async () => ({ok:false})
  assert.equal((await DayDiary.syncCloud({}, day(1))).failed, 2)
  assert.equal(Settings.diaryFrom({}), '2026-11-30')
  Nutstore.put = save
  const result = await DayDiary.syncCloud({}, day(3))
  assert.equal(result.ok, 4)
  assert.equal(sent[0], '2026-11-30')
  assert.equal(Settings.diaryFrom({}), '2026-12-03')
})

test('导出后、准备目录后、上传中关闭均阻止后续请求，关闭再开也不会复用旧进度', async () => {
  for (const at of ['export', 'dir', 'sent']) {
    const {DayDiary, Settings, Nutstore, sent} = setup()
    const revoke = () => {
      Settings.saveDiaryCloudSync({},false)
      assert.equal(Settings.diaryFrom({}),'')
      Settings.saveDiaryCloudSync({},true)
    }
    const epoch = Settings.diaryEpoch
    if (at === 'export') DayDiary.buildMarkdown = () => { revoke(); return 'sample' }
    if (at === 'dir') Nutstore.ensureDir = async () => { revoke(); return true }
    if (at === 'sent') {
      const save = Nutstore.put
      Nutstore.put = async (...args) => { const result = await save(...args); revoke(); return result }
    }
    await DayDiary.syncCloud({}, day(1))
    assert.equal(sent.length, at === 'sent' ? 1 : 0)
    assert.equal(Settings.diaryFrom({}),'')
    assert.equal((await DayDiary.syncCloud({}, day(2), epoch)).skipped,true)
    assert.ok(Settings.diarySince({}) > 0)
  }
})

test('同步互斥，切换目标时中止，空内容不冲掉已有文件', async () => {
  const {DayDiary, Nutstore, sent} = setup()
  Nutstore.ensureDir = async () => { Nutstore.account = 'other'; return true }
  const first = DayDiary.syncCloud({}, day(1))
  assert.equal((await DayDiary.syncCloud({}, day(1))).skipped, true)
  await first
  DayDiary.buildMarkdown = () => ''
  await DayDiary.syncCloud({}, day(1))
  assert.equal(sent.length, 0)
})
