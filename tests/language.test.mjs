import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'
import { promptHarness } from './prompt_harness.mjs'
import { modelHarness } from './model_harness.mjs'

test('系统语言先看书写系统，再看地区，未知语种和旧配置有回退', () => {
  const { effectiveLanguage: select, formatMessage, PromptPack, ContentLanguage } = promptHarness()
  for (const [system, result] of [
    ['zh-Hant-CN', 'zh-Hant'], ['zh-hans-HK', 'zh-Hans'], ['zh_MO', 'zh-Hant'],
    ['zh-HK-u-ca-chinese', 'zh-Hant'], ['zh-SG', 'zh-Hans'], ['en-GB', 'en-US'],
    ['ja-JP', 'zh-Hans'], ['', 'zh-Hans']
  ]) assert.equal(select('default', system), result)
  assert.equal(select('bogus', 'en-CA'), 'en-US')
  assert.equal(select('zh-Hant', 'en-CA'), 'zh-Hant')
  assert.equal(formatMessage('{1}/{0}/{1}', ['A', 'x{0}$&']), 'x{0}$&/A/x{0}$&')
  assert.equal(PromptPack.fill('{{TODAY}} {{NAME}}', { TODAY: '{{NAME}}', NAME: '$&' }), '{{NAME}} $&')
  assert.throws(() => ContentLanguage.file('../outside', 'en-US'))
})

test('切换语言不重建页面，失败时回滚偏好，切回系统后跟随地区变化', () => {
  const h = promptHarness()
  let system = 'zh-CN', pref = 'default', nativePref, fail = false
  const applied = []
  const storage = new Map()
  const ctx = { getApplicationContext: () => ({ setLanguage: v => applied.push(v) }) }
  const { UiLanguage } = arkts('i18n/UiLanguage', ['UiLanguage'], {
    ...h,
    AppStorage: { setOrCreate: (k, v) => storage.set(k, v) },
    preferences: { getPreferencesSync: () => ({
      getSync: () => pref, putSync: (key, v) => { pref = v },
      flushSync: () => { if (fail) throw Error('disk') }
    }) },
    i18n: { System: { getSystemLocale: () => system, setAppPreferredLanguage: v => { nativePref = v } } }
  })
  UiLanguage.init(ctx)
  assert.equal(UiLanguage.select(ctx, 'en-US'), false)
  UiLanguage.onLoaded(ctx)
  assert.equal(UiLanguage.select(ctx, 'en-US'), true)
  assert.equal(nativePref, 'en-US')
  system = 'zh-TW'
  UiLanguage.onConfiguration(ctx)
  assert.equal(storage.get('uiLocale'), 'en-US')
  fail = true
  assert.equal(UiLanguage.select(ctx, 'zh-Hant'), false)
  assert.equal(pref, 'en-US')
  assert.equal(applied.at(-1), 'en-US')
  fail = false
  UiLanguage.init(ctx)
  UiLanguage.onLoaded(ctx)
  assert.equal(UiLanguage.locale, 'en-US')
  assert.equal(UiLanguage.select(ctx, 'default'), true)
  assert.equal(nativePref, 'default')
  assert.equal(storage.get('uiLocale'), 'zh-Hant')
  system = 'zh-CN'
  UiLanguage.onConfiguration(ctx)
  assert.equal(h.ContentLanguage.current, 'zh-Hans')
  assert.equal(applied.at(-1), 'zh-Hans')
})

test('整理、工具问答、来源修复和技能使用同一语种，保留固定协议', () => {
  const h = promptHarness()
  const { AskEngine } = arkts('core/AskEngine', ['AskEngine'], h)
  const { Diary } = arkts('core/Diary', ['Diary'], h)
  for (const [tag, sign] of [['zh-Hans', '简体中文'], ['zh-Hant', '繁體中文'], ['en-US', 'English']]) {
    const pack = new h.PromptPack(h.ctx, tag)
    const today = '2026-12-27'
    const direct = AskEngine.systemPrompt(today, h.ctx, pack)
    const tools = AskEngine.toolsSystem(today, pack)
    for (const prompt of [direct, tools]) {
      assert.ok(prompt.includes(sign), tag)
      assert.ok(prompt.includes(today))
      assert.ok(prompt.includes('[无需记录]'))
      assert.ok(prompt.includes('[^n]'))
    }
    for (const op of ['item_status', 'create_item', 'item_due', 'event_star']) assert.ok(tools.includes(op))
    assert.ok(AskEngine.repairSystem(12, pack).includes('12'))
    assert.equal(AskEngine.draftOf('[无需记录] Hello', [], pack).text, 'Hello')
    for (const key of ['digest', 'merge', 'review', 'skill_card', 'skill_draft', 'script']) assert.ok(pack.template(key))
    assert.ok(pack.template('digest').includes('待办|约定|灵感|关键信息|决定|知识'))
    const data = { brief: sign, sections: [{ title: '一句话', lines: [{ text: sign, eventId: 14 }] }] }
    const parsed = Diary.parse(today, JSON.stringify(data), 'test')
    assert.equal(parsed.ok, true)
    assert.equal(parsed.sections[0].lines[0].eventId, 14)
    assert.equal(parsed.sections[0].lines[0].text, sign)
  }
})

test('切换语言不改变执行中批次、内置协议或用户修改的指令', () => {
  const { locale: h, Digest, DigestSession } = modelHarness()
  const start = () => new DigestSession([], [], h.ctx, '2026-12-27', new h.PromptPack(h.ctx))
  Digest.userRules = 'A {{APP_NAME}} $&'
  h.ContentLanguage.use('en-GB')
  const first = start()
  h.ContentLanguage.use('zh-TW')
  const next = start()
  assert.equal(first.version.locale, 'en-US')
  assert.equal(next.version.locale, 'zh-Hant')
  assert.notEqual(first.version.stamp, next.version.stamp)
  assert.equal(first.version.customized, false)
  assert.match(first.system, /Write user-facing prose in English/)
  assert.match(next.system, /繁體中文/)
  assert.ok(first.system.includes('A {{APP_NAME}} $&'))
  const custom = 'Custom {{APP_NAME}} {{CALENDAR}}'
  assert.equal(h.Prompts.save(h.ctx, 'digest', custom), '')
  h.ContentLanguage.use('en-US')
  const manual = start()
  assert.equal(manual.version.customized, true)
  assert.match(manual.system, /^Custom TaoSheng/)
  assert.equal(h.Prompts.text(h.ctx, 'digest'), custom)
  assert.notEqual(h.Prompts.save(h.ctx, 'digest', 'No required placeholders'), '')
  assert.equal(h.Prompts.text(h.ctx, 'digest'), custom)
  h.Prompts.reset(h.ctx, 'digest')
  assert.match(start().system, /Write user-facing prose in English/)
  assert.equal(h.Prompts.versions(h.ctx, 'digest').length, 1)
})

test('转写跟随界面或自选语种，按段区分中文、粤语和日文，转换失败保留原文', () => {
  const h = promptHarness()
  const language = arkts('i18n/SpeechLanguage', ['recognitionCode', 'scriptTransform', 'speechPreference'], h)
  assert.equal(language.recognitionCode('interface', 'en-US'), 'en')
  assert.equal(language.recognitionCode('interface', 'zh-Hant'), 'zh')
  assert.equal(language.recognitionCode('interface', 'de-DE'), 'auto')
  assert.equal(language.recognitionCode('yue', 'en-US'), 'yue')
  assert.equal(language.recognitionCode('auto', 'zh-Hant'), 'auto')
  assert.equal(language.recognitionCode('invalid', 'zh-Hant'), 'auto')
  let runs = 0
  const { SpeechText } = arkts('i18n/SpeechText', ['SpeechText'], { ...language, i18n: { Transliterator: {
    getAvailableIDs: () => ['Hans-Hant'],
    getInstance: () => ({ transform: t => {
      runs++
      if (t === 'error') throw Error('unavailable')
      return t.replaceAll('声', '聲')
    } })
  } } })
  for (const code of ['zh', '<|zh|>', 'zh-CN', 'yue']) {
    assert.equal(SpeechText.render('声音', 'zh-Hant', code, 'auto'), '聲音')
  }
  assert.equal(SpeechText.render('声', 'zh-Hant', '<|ja|>', 'zh'), '声')
  assert.equal(SpeechText.render('声', 'zh-Hans', 'zh', 'auto'), '声')
  assert.equal(SpeechText.render('声', 'zh-Hant', '', 'auto'), '声')
  assert.equal(SpeechText.render('声', 'zh-Hant', '', 'zh'), '聲')
  assert.equal(SpeechText.render('error', 'zh-Hant', 'zh', 'auto'), 'error')
  assert.equal(runs, 6)
})

test('原模板读不全或历史快照写失败时，保存和恢复均保留用户指令', () => {
  const h = promptHarness()
  const custom = 'Custom {{TODAY}}'
  assert.equal(h.Prompts.save(h.ctx, 'ask', custom), '')
  const before = h.AtomicFile.readText
  h.AtomicFile.readText = () => { throw Error('short read') }
  assert.notEqual(h.Prompts.save(h.ctx, 'ask', 'Edited {{TODAY}}'), '')
  assert.notEqual(h.Prompts.reset(h.ctx, 'ask'), '')
  h.AtomicFile.readText = before
  h.AtomicFile.writeText = () => { throw Error('storage full') }
  assert.notEqual(h.Prompts.reset(h.ctx, 'ask'), '')
  assert.equal(h.Prompts.text(h.ctx, 'ask'), custom)
})
