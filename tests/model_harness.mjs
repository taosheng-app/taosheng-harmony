import { promptHarness } from './prompt_harness.mjs'
import { arkts } from './arkts.mjs'

// 仅模拟平台边界。测试走生产请求构造、流式解析、事件与原话关联。
export function modelHarness(request, deep = false, overrides = {}) {
  const { applyModelOptions, modelHost, modelFailure } = arkts('core/ModelProtocol', ['applyModelOptions', 'modelHost', 'modelFailure'])
  const http = {
    RequestMethod: { POST: 'POST' }, HttpDataType: { STRING: 'STRING' },
    createHttp() {
      const events = {}
      return {
        on(name, handler) { events[name] = handler },
        async request(url, opts) {
          const r = await request(url, opts)
          return { result: await r.text(), responseCode: r.status }
        },
        async requestInStream(url, opts) {
          const r = await request(url, opts)
          events.headersReceive(Object.fromEntries(r.headers))
          for await (const slice of r.body) {
            events.dataReceive(slice.buffer.slice(slice.byteOffset, slice.byteOffset + slice.byteLength))
          }
          events.dataEnd()
          return r.status
        },
        destroy() {}
      }
    }
  }
  const hilog = { info() {} }
  const core = { applyModelOptions, modelHost, modelFailure, hilog, http, setInterval, clearInterval }
  const { Providers, acceptsModelResponse } = arkts('core/Providers', ['Providers', 'acceptsModelResponse'], core)
  const locale = promptHarness()
  const { Digest, DigestSession } = arkts('core/Digest', ['Digest', 'DigestSession'], {
    ...core, ...locale, ...arkts('core/DigestReply', ['parseDigestReply']), Providers, OfficialChat: { handles: () => false }, ...overrides,
    AppFlags: { digestDeepThinking: deep, includeSituation: false, digestFailover: true },
    Attribution: { inBackground: () => false },
    Marks: { load: () => [], regionsFor: () => [], promptBlock: () => '' },
    DigestRun: { serving() {}, receiving() {} }, Usage: { record() {} },
    util: { TextDecoder: { create() {
      const decoder = new TextDecoder()
      return { decodeToString: (u8, opts) => decoder.decode(u8, opts) }
    } } }
  })
  const day = '2026-12-27'
  function run(provider, lines, start = 0, end = lines.length, billing) {
    const rows = lines.map((text, i) => ({
      id: 'r' + (i + 1), text, startMs: Date.parse(day + 'T10:00:00+08:00') + i * 5000, durMs: 4800,
      spkName: '我', speaker: 1, day, segments: ''
    }))
    const session = new DigestSession([provider], rows, locale.ctx, day, new locale.PromptPack(locale.ctx))
    session.billing = billing
    return Digest.runBatch(session, {}, rows, day, start, end, [], [], [])
  }
  return { Providers, Digest, DigestSession, locale, acceptsModelResponse, applyModelOptions, run }
}
