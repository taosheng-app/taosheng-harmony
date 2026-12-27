import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

import { readFileSync } from 'node:fs'

const labels = JSON.parse(readFileSync(new URL('../entry/src/main/resources/base/element/ui_redo_form.json', import.meta.url))).string

function fixture(current) {
  const calls = []
  const AppFlags = { asrSource: current }
  const driver = source => ({
    load: () => { calls.push('load:' + source); return true },
    transcribe: async () => { calls.push(source); return { ok: true, source } },
  })
  const { AsrRouter } = arkts('core/AsrRouter', ['AsrRouter'], {
    $r: key => key.split('.').pop(), UiLanguage: { text: key => labels.find(x => x.name === key).value },
    AppFlags, LocalAsr: driver('local'), CloudAsr: driver('custom'), DoubaoAsr: driver('doubao'),
  })
  return { AsrRouter, AppFlags, calls }
}

test('未指定或显式「跟随默认」的本机转写均不加载云配置，也不请求云服务', async () => {
  const { AsrRouter, calls } = fixture('local')
  for (const choice of ['', undefined, 'local']) {
    assert.equal(AsrRouter.ready({}, choice), true)
    assert.equal(AsrRouter.label(choice), '本地离线')
    assert.equal(AsrRouter.isLocal(choice), true)
    assert.equal(AsrRouter.isCloud(choice), false)
    assert.equal((await AsrRouter.transcribe({}, 'speech.wav', choice)).source, 'local')
  }
  assert.deepEqual(calls, ['local', 'local', 'local'])
})

test('转写来源可显式覆盖，未知来源拒绝派发', async () => {
  const { AsrRouter, AppFlags, calls } = fixture('doubao')
  assert.equal(AsrRouter.ready({}, ''), true)
  await AsrRouter.transcribe({}, 'speech.wav', '')
  await AsrRouter.transcribe({}, 'speech.wav', 'local')
  await AsrRouter.transcribe({}, 'speech.wav', 'custom')
  AppFlags.asrSource = 'invalid'
  for (const source of ['typo', undefined, '']) {
    assert.equal(AsrRouter.ready({}, source), false)
    assert.equal(AsrRouter.isCloud(source), false)
    assert.equal((await AsrRouter.transcribe({}, 'speech.wav', source)).ok, false)
  }
  assert.deepEqual(calls, ['load:doubao', 'doubao', 'local', 'custom'])
})

test('文件的说话人设置不查同一时间的现场专题，培训不分人，全局关闭仍优先', () => {
  const { AsrRouter, AppFlags } = fixture('local')
  AppFlags.separateSpeakers = true
  assert.equal(AsrRouter.separateAt({},100,'training'), false)
  assert.equal(AsrRouter.separateAt({},100,'meeting'), true)
  AppFlags.separateSpeakers = false
  assert.equal(AsrRouter.separateAt({},100,'call'), false)
})
