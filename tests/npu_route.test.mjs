import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

// 驱动与模型是替身，工作线程、样音解析、分块和 CPU 回退走实际代码。
function issue({ cache, clip, shareAudio = false, rejectAudio = false, deferShort = false, seconds = 0.1, failAt = 0, loud = false, autoThreads = false, capturing = false,
  attempts = 1, bundled = false, brokenBase = false, compact = false, shortReady = false, throws = false, flags = '', supported = true, missing = false, reject = '', fail = false, tier = 15, lang = 'auto' } = {}) {
  const sent = [], calls = []
  const port = { postMessage(m, transfer) {
    if (transfer && rejectAudio) throw Error('cannot transfer')
    sent.push(transfer ? structuredClone(m, {transfer}) : m)
  } }
  const bytes = Buffer.alloc(44 + seconds * 32000)
  if (loud) bytes.fill(32, 44)
  let cursor = 0, opens = 0
  let npuCalls = 0
  const views = [], cpuLengths = []
  let now = 100000
  bytes.write('RIFF'); bytes.writeUInt32LE(bytes.length - 8, 4); bytes.write('WAVEfmt ', 8)
  bytes.writeUInt32LE(16, 16); bytes.writeUInt16LE(1, 20); bytes.writeUInt16LE(1, 22)
  bytes.writeUInt32LE(16000, 24); bytes.writeUInt32LE(32000, 28); bytes.writeUInt16LE(2, 32)
  bytes.writeUInt16LE(16, 34); bytes.write('data', 36); bytes.writeUInt32LE(bytes.length - 44, 40)
  arkts('workers/LocalAsrWorker', [], {
    Date: { now: () => now }, cpuLimit: (n, auto, rec) => auto && !rec ? 2 : 1,
    worker: { workerPort: port }, hilog: { info() {} }, TIER_SENSE_VOICE: 15,
    util: { TextDecoder: { create: () => ({ decodeToString: () => 'tokens' }) } },
    hidebug: {
      getPss() { return BigInt(cache.pss) * 1024n },
      getSystemMemInfo() { return { availableMem: BigInt(cache.free) * 1024n } }
    },
    npuTrimShort() { calls.push(['trim']); return cache.ready !== false },
    npuResumeShort(dir, tokens, flags, short, ...base) {
      calls.push(['resume', dir, flags, short, ...base])
      if (cache.throwOnResume) throw Error('unavailable')
      return 'OK\t0'
    },
    npuStatus: () => supported ? 'loaded=0' : 'ERR\tbackend_unavailable',
    groupReady: (root, short, packed) => !missing && (packed === compact) && (!short || shortReady),
    npuInit(dir, tokens, flags, short, ...base) {
      calls.push(['init', dir, flags, short, ...base])
      if (throws) throw Error('bad descriptor')
      return reject || 'OK\t20'
    },
    npuTranscribe(view) {
      calls.push(['npu'])
      views.push(view)
      if (cache?.silenceAt === views.length) return 'OK\tzh\t'
      return fail || ++npuCalls === failAt ? 'ERR\trun' : 'OK\tzh\t样音'
    },
    tierModelConfig: () => ({ senseVoice: {} }), tierModelPath: () => '',
    OfflineRecognizerConfig: class {},
    OfflineRecognizer: class {
      constructor() { calls.push(['cpu']) }
      createStream() { return { acceptWaveform({ samples }) { cpuLengths.push(samples.length) } } }
      decode() {}
      getResult() { return { text: '样音', lang: 'zh' } }
    },
    fileIo: {
      statSync(name) {
        if (name === 'wav' || name === 3) return { size: bytes.length, ino: 4, mtimeNs: 123 }
        throw Error('unexpected file access')
      },
      accessSync: name => !missing && !name.includes('om128'),
      mkdirSync() {}, listFileSync: () => [],
      OpenMode: { READ_ONLY: 1 }, openSync: () => { opens++; return { fd: 3 } },
      WhenceType: {SEEK_SET:0}, lseek(fd,offset){cursor=offset;return cursor},
      readSync(fd, buf, {length}) { new Uint8Array(buf).set(bytes.subarray(cursor,cursor+length)); return length }, closeSync() {}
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
  port.onmessage({ data: { msgType: 'init', context, tier, language: lang, arenaOff: false, npuFlags: flags, deferShort } })
  if (cache) port.onmessage({ data: { msgType: 'trimShort', constrained: cache.warning } })
  for (let i = 0; i < attempts; ++i) {
    if (i === 3 || cache?.gap === i) now += 61000
    port.onmessage({ data: { msgType: 'transcribe', id: i + 1, path: 'wav', autoThreads, capturing, shareAudio, clip,
      constrained: cache?.warningAt === i + 1 } })
    if (sent.at(-1).resumeShort) port.onmessage({ data: { msgType: 'resumeShort' } })
  }
  return { calls, views, cpuLengths, opens, result: sent.at(-1) }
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

test('短句视图共用原音频，第二块失败时只补算同边界的剩余块，标记混合后端', () => {
  const { views, cpuLengths, result } = issue({ seconds: 46, failAt: 2 })
  assert.equal(views[0].buffer, views[1].buffer)
  assert.equal(views[1].byteOffset, views[0].byteLength)
  assert.equal(result.provider, 'npu+cpu')
  assert.equal(result.segments.length, 3)
  assert.equal(result.text, '样音样音样音')
  assert.equal(result.segments.at(-1).end, 46)
  assert.equal(cpuLengths.length, 2)
  assert.equal(cpuLengths[0], views[1].length)
  assert.equal(views[0].length + cpuLengths[0] + cpuLengths[1], 46 * 16000)
  const strict = issue({ seconds: 46, failAt: 2, flags })
  assert.equal(strict.result.ok, false)
  assert.equal(strict.result.text, '')
  assert.equal(strict.cpuLengths.length, 0)
})

test('两条路径的切点不同则整段回退，避免拼接跳字', () => {
  const { result, cpuLengths } = issue({ seconds: 45, failAt: 2, loud: true })
  const cpu = issue({ seconds: 45, supported: false, loud: true })
  assert.equal(result.provider, 'cpu')
  assert.deepEqual(cpuLengths, cpu.cpuLengths)
  assert.equal(JSON.stringify(result.segments), JSON.stringify(cpu.result.segments))
})

test('连续推理故障短暂避开 NPU，冷却后自动探测，单次故障不关闭后端', () => {
  const { views, cpuLengths, calls } = issue({ attempts: 4, fail: true })
  assert.equal(views.length, 3)
  assert.equal(cpuLengths.length, 4)
  assert.equal(calls.filter(c => c[0] === 'cpu').length, 1)
  assert.equal(issue({ attempts: 2, failAt: 1 }).result.provider, 'npu')
})

test('自动线程只在足够长、没有采集的 CPU 请求启用，热模型不重复创建', () => {
  const opts = { autoThreads: true, supported: false }
  assert.equal(issue(opts).result.cpuThreads, 1)
  assert.equal(issue({ ...opts, seconds: 90, capturing: true }).result.cpuThreads, 1)
  const long = issue({ ...opts, seconds: 90, attempts: 2 })
  assert.equal(long.result.cpuThreads, 2)
  assert.equal(long.calls.filter(c => c[0] === 'cpu').length, 1)
})

test('电量、热状态、可用内存和手动线程上限约束 CPU 调度，读不到就保守使用一路', () => {
  const state = { chargingStatus: 1, batterySOC: 70, BatteryChargeState: { ENABLE: 1, FULL: 3 } }
  let kb = 3 * 1024 * 1024, mode = 600, level = 0
  const { cpuLimit } = arkts('core/AsrBudget', ['cpuLimit'], {
    batteryInfo: state,
    power: { getPowerMode: () => mode, DevicePowerMode: { MODE_NORMAL: 600 } },
    thermal: { getLevel: () => level, ThermalLevel: { WARM: 2 } },
    hidebug: { getSystemMemInfo() { if (!kb) throw Error(); return { availableMem: BigInt(kb) } } }
  })
  assert.equal(cpuLimit(1, true, false), 2)
  assert.equal(cpuLimit(1, false, false), 1)
  assert.equal(cpuLimit(4, false, false), 4)
  assert.equal(cpuLimit(4, false, true), 1)
  state.chargingStatus = 2
  assert.equal(cpuLimit(4, false, false), 2)
  assert.equal(cpuLimit(1, true, false), 1)
  state.batterySOC = 20
  assert.equal(cpuLimit(4, false, false), 1)
  state.chargingStatus = 1
  for (level of [2, -1, undefined]) assert.equal(cpuLimit(4, false, false), 1)
  level = 0
  mode = 650
  assert.equal(cpuLimit(2, false, false), 1)
  mode = 600
  for (kb of [1024, 0]) assert.equal(cpuLimit(2, false, false), 1)
})

test('内存严重紧张时只初始化长图，仍执行严格 NPU，下一次正常冷启动恢复双图', () => {
  for (const source of [{ bundled: true }, { compact: true }, {}]) {
    for (const deferShort of [true, false]) {
      const { calls, result } = issue({ ...source, seconds: 3, shortReady: true, deferShort, flags })
      assert.equal(result.provider, 'npu')
      assert.equal(calls.find(c => c[0] === 'init')[3], deferShort ? '' : 'local/om128')
      assert.equal(calls.some(c => c[0] === 'cpu'), false)
    }
  }
})

test('高占用时单独回收短图，第三次密集短句后只恢复一次，长图持续可用', () => {
  const cache = { pss: 1150, free: 4096 }
  for (const source of [{ bundled: true }, { compact: true }, {}]) {
    const opts = { ...source, cache, seconds: 3, shortReady: true, attempts: 6, flags }
    const { calls, result } = issue(opts)
    const names = calls.map(c => c[0])
    assert.deepEqual(names.filter(n => ['init', 'trim', 'npu', 'resume', 'cpu'].includes(n)),
      ['init', 'trim', 'npu', 'npu', 'npu', 'resume', 'npu', 'npu', 'npu'])
    assert.deepEqual(calls.find(c => c[0] === 'resume').slice(1), calls.find(c => c[0] === 'init').slice(1))
    assert.equal(result.provider, 'npu')
    assert.equal(result.text, '样音')
  }
  const failure = issue({ cache: { ...cache, throwOnResume: true }, bundled: true, attempts: 6 })
  assert.deepEqual(failure.calls.filter(c => c[0].startsWith('close')).map(c => c[0]),
    ['close', 'close pack', 'close', 'close pack'])
  assert.equal(failure.calls.filter(c => c[0] === 'resume').length, 1)
  assert.equal(failure.result.provider, 'npu')
})

test('低占用保留双图，内存告警优先，长句、静音、内存不足与稀疏短句不触发重载', () => {
  function path(cache, opts = {}) {
    const { calls } = issue({ attempts: 3, seconds: 3, bundled: true, ...opts,
      cache: { pss: 1150, free: 4096, ...cache } })
    return calls.map(c => c[0]).filter(k => k === 'trim' || k === 'resume')
  }
  assert.deepEqual(path({ pss: 289 }), [])
  assert.deepEqual(path({ pss: undefined }), [])
  assert.deepEqual(path({ pss: 289, warning: true, warningAt: 3 }), ['trim'])
  assert.deepEqual(path({}, { deferShort: true }), [])
  assert.deepEqual(path({}, { supported: false }), [])
  assert.deepEqual(path({}, { seconds: 10 }), ['trim'])
  for (const condition of [{ free: 1024 }, { free: undefined }, { gap: 2 }, { ready: false },
    { warningAt: 2 }, { silenceAt: 2 }]) {
    assert.deepEqual(path(condition), ['trim'])
  }
})

test('分人按需接收本段音频，超限或转移失败仍交付原转写', () => {
  const opts = { seconds: 4, loud: true, shareAudio: true }
  const {result,views} = issue(opts)
  assert.equal(result.audio.byteLength, 4 * 16000 * 4)
  assert.equal(new Float32Array(result.audio)[0], 0x2020 / 32768)
  assert.equal(views[0].byteLength,0)
  for (const extra of [{seconds:31},{shareAudio:false},{rejectAudio:true}]) {
    const {result: r} = issue({...opts,...extra})
    assert.equal(r.ok,true)
    assert.equal(r.audio,undefined)
    assert.ok(r.text)
  }
})

test('本地转写复用同一份环境声采样，NPU 失败转 CPU 后仍交给分人，文件被替换就重读',()=>{
  for(const stale of [false,true]){
    const pcm=new Float32Array(64000).fill(0.375).buffer
    const clip={pcm,path:'wav',stamp:stale?'4:122:128044':'4:123:128044'}
    const {opens,result,cpuLengths}=issue({clip,fail:true,seconds:4,loud:true,shareAudio:true})
    assert.equal(result.ok,true)
    assert.equal(result.provider,'cpu')
    assert.equal(opens,stale?1:0)
    assert.deepEqual(cpuLengths,[64000])
    assert.equal(new Float32Array(result.audio)[0],stale?0x2020/32768:0.375)
  }
})
