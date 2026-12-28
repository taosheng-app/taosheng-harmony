import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { VoiceTap, QuickVoice } = arkts('core/QuickVoice', ['VoiceTap', 'QuickVoice'])

test('待办波形读取实际录音电平，不影响录音内容', () => {
  const tap = new VoiceTap()
  assert.equal(tap.level(), 0)
  tap.onPcm(new Float32Array([0.25, -0.25]), 1)
  assert.equal(tap.level(), 0.25)
  tap.onPcm(new Float32Array(320), 2)
  assert.equal(tap.level(), 0)
  assert.equal(tap.samples().length, 322)
  assert.equal(tap.samples()[1], -0.25)
})

test('倒计时按收到的样本数计算，最后十秒显示到零，空闲不残留', () => {
  const tap = new VoiceTap()
  const block = new Float32Array(16000).fill(0.1)
  for (let i = 0; i < 60; i++) {
    assert.equal(tap.secondsLeft(), 60 - i)
    tap.onPcm(block, i)
  }
  assert.equal(tap.secondsLeft(), 0)
  assert.equal(tap.level(), 0)
  assert.equal(QuickVoice.level(), 0)
  assert.equal(QuickVoice.secondsLeft(), 60)
})
