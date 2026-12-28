import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

// 驱动与模型是替身，工作线程、样音解析、分块和 CPU 回退走实际代码。
function issue({ bundled = false, brokenBase = false, compact = false, shortReady = false, throws = false, flags = '', supported = true, missing = false, reject = '', fail = false, tier = 15, lang = 'auto' } = {}) {
  const sent = [], calls = []
  const port = { postMessage: m => sent.push(m) }
  const bytes = Buffer.alloc(44 + 3200)
  bytes.write('RIFF'); bytes.writeUInt32LE(bytes.length - 8, 4); bytes.write('WAVEfmt ', 8)
  bytes.writeUInt32LE(16, 16); bytes.writeUInt16LE(1, 20); bytes.writeUInt16LE(1, 22)
  bytes.writeUInt32LE(16000, 24); bytes.writeUInt32LE(32000, 28); bytes.writeUInt16LE(2, 32)
  bytes.writeUInt16LE(16, 34); bytes.write('data', 36); bytes.writeUInt32LE(bytes.length - 44, 40)
  arkts('workers/LocalAsrWorker', [], {
    worker: { workerPort: port }, hilog: { info() {} }, TIER_SENSE_VOICE: 15,
    util: { TextDecoder: { create: () => ({ decodeToString: () => 'tokens' }) } },
    npuStatus: () => supported ? 'loaded=0' : 'ERR\tbackend_unavailable',
    groupReady: (root, short, packed) => !missing && (packed === compact) && (!short || shortReady),
    npuInit(dir, tokens, flags, short, ...base) {
      calls.push(['init', dir, flags, short, ...base])
      if (throws) throw Error('bad descriptor')
      return reject || 'OK\t20'
    },
    npuTranscribe() { calls.push(['npu']); return fail ? 'ERR\trun' : 'OK\tzh\t样音' },
    tierModelConfig: () => ({ senseVoice: {} }), tierModelPath: () => '',
    OfflineRecognizerConfig: class {},
    OfflineRecognizer: class {
      constructor() { calls.push(['cpu']) }
      createStream() { return { acceptWaveform() {} } }
      decode() {}
      getResult() { return { text: '样音', lang: 'zh' } }
    },
    fileIo: {
      statSync(name) {
        if (name === 'wav') return { size: bytes.length }
        throw Error('unexpected file access')
      },
      accessSync: name => !missing && !name.includes('om128'),
      mkdirSync() {}, listFileSync: () => [],
      OpenMode: { READ_ONLY: 1 }, openSync: () => ({ fd: 3 }),
      readSync(fd, buf) { new Uint8Array(buf).set(bytes); return bytes.length }, closeSync() {}
    }
  })
  const context = { filesDir: 'local', resourceManager: {
    getRawFdSync(name) {
      if (name === 'kirin/sensevoice.q8') {
        if (!bundled) throw Error('no bundled pack')
        calls.push(['open pack'])
        return { fd: 22, offset: 512, length: 10125872 }
      }
      if (brokenBase) throw Error('bad CPU base')
      assert.match(name, /sense-voice-.*\/model\.int8\.onnx$/)
      calls.push(['open'])
      return { fd: 21, offset: 412, length: 239233841 }
    },
    closeRawFdSync(name) { calls.push([name.endsWith('.q8') ? 'close pack' : 'close']) },
    getRawFileContentSync(name) {
      if (!name.endsWith('tokens.txt')) throw Error('no model')
      return new Uint8Array(1)
    }
  } }
  port.onmessage({ data: { msgType: 'init', context, tier, language: lang, arenaOff: false, npuFlags: flags } })
  port.onmessage({ data: { msgType: 'transcribe', id: 1, path: 'wav' } })
  return { calls, result: sent.at(-1) }
}

const flags = 'nocompat,par,strictnpu'
test('NPU 验收逐级失败，禁止让 CPU 结果通过', () => {
  for (const [options, reason] of [
    [{ supported: false }, 'unsupported_device'], [{ missing: true }, 'om_missing_or_invalid'],
    [{ lang: 'en' }, 'ineligible'], [{ tier: 14 }, 'ineligible'], [{ reject: 'ERR\tno_hiai' }, 'no_hiai'],
    [{ reject: 'ERR\tload_fail@6|strict_rejected' }, 'strict_rejected'], [{ fail: true }, 'inference_failed']
  ]) {
    const { calls, result } = issue({ ...options, flags })
    assert.equal(result.err, 'npu:' + reason)
    assert.equal(result.ok, false)
    assert.ok(!calls.some(call => call[0] === 'cpu'))
  }
})
test('普通转写保持 CPU 自动回退，明确语种与轻量模型跳过华为执行器', () => {
  for (const options of [{ missing: true }, { supported: false }, { reject: 'ERR\tload_fail@1' },
    { fail: true }, { tier: 14 }, ...['zh', 'en', 'yue', 'ja', 'ko'].map(lang => ({ lang }))]) {
    const { calls, result } = issue(options)
    assert.equal(result.provider, 'cpu')
    assert.equal(result.ok, true)
    if (options.lang || options.tier) assert.deepEqual(calls, [['cpu']])
  }
})
test('短句包缺失时仍能使用标准七段模型，严格参数传给原生初始化', () => {
  for (const value of ['', flags]) {
    const { calls, result } = issue({ flags: value })
    assert.deepEqual(calls, [['init', 'local/om', flags, ''], ['npu']])
    assert.equal(result.provider, 'npu')
    assert.equal(result.text, '样音')
  }
})

test('compact init borrows the ONNX file region and closes it even if native init throws', () => {
  for (const shortReady of [false, true]) {
    const { calls, result } = issue({ compact: true, shortReady, flags })
    assert.equal(result.provider, 'npu')
    assert.deepEqual(calls, [['open'], ['init', 'local/om', flags, shortReady ? 'local/om128' : '',
      21, 412, 239233841], ['close'], ['npu']])
  }
  const { calls, result } = issue({ compact: true, throws: true })
  assert.equal(result.provider, 'cpu')
  assert.deepEqual(calls.slice(-2), [['close'], ['cpu']])
})

test('production rejects mixed execution without suppressing application CPU fallback', () => {
  for (const compact of [true, false]) {
    const { calls, result } = issue({ compact, shortReady: true, reject: 'ERR\tload_fail@0|build=1' })
    assert.equal(calls.find(c => c[0] === 'init')[2], flags)
    assert.equal(calls.some(c => c[0] === 'npu'), false)
    assert.deepEqual(calls.at(-1), ['cpu'])
    assert.equal(result.ok, true)
    assert.equal(result.provider, 'cpu')
  }
  const normal = issue({ compact: true, shortReady: true })
  assert.deepEqual(normal.calls[1].slice(0, 4), ['init', 'local/om', flags, 'local/om128'])
  assert.equal(normal.result.provider, 'npu')
})

test('signed bundle takes priority over existing files and closes both raw descriptors', () => {
  for (const compact of [true, false]) {
    const { calls, result } = issue({ bundled: true, compact })
    assert.deepEqual(calls, [['open pack'], ['open'], ['init', 'local/om', flags, 'local/om128',
      21, 412, 239233841, 22, 512, 10125872], ['close'], ['close pack'], ['npu']])
    assert.equal(result.provider, 'npu')
  }
  const clean = issue({ bundled: true, missing: true })
  assert.equal(clean.result.provider, 'npu')
  assert.equal(clean.calls[2].length, 10)
})

test('bundle failure does not try older graphs or leak raw descriptors', () => {
  for (const options of [{ throws: true }, { reject: 'ERR\tload_fail@0' }, { brokenBase: true }]) {
    const { calls, result } = issue({ bundled: true, ...options })
    assert.equal(result.provider, 'cpu')
    assert.equal(calls.filter(c => c[0] === 'init').length, options.brokenBase ? 0 : 1)
    assert.deepEqual(calls.slice(-2), [['close pack'], ['cpu']])
    if (!options.brokenBase) assert.deepEqual(calls.at(-3), ['close'])
  }
  for (const options of [{ tier: 14 }, { lang: 'en' }, { supported: false }]) {
    assert.deepEqual(issue({ bundled: true, ...options }).calls, [['cpu']])
  }
})
