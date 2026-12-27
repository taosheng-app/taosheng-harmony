// Only the keystore, OS file IO and HTTP boundary are substituted.
import { arkts } from './arkts.mjs'
import { generateKeyPairSync, createHash, sign, verify, randomBytes, randomUUID } from 'node:crypto'
import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

export const wire = arkts('core/official/OfficialWire', ['ServiceFailure','parseEndpoint','servicePath',
  'signatureMessage','resumeMessage','serviceFailure','validDevice','validChallenge'])
const manifestKey = Buffer.from(readFileSync(new URL('../entry/src/main/resources/rawfile/device-cards-public-key.hex',
  import.meta.url),'utf8').trim(), 'hex')

export function serviceHost({ signed, send, switches, modules } = {}) {
  const records = new Map(), requests = []
  const ctx = {
    filesDir: '/private', getApplicationContext() { return ctx },
    resourceManager: { getRawFileContent: async () => Buffer.from(publicDer.toString('hex')) }
  }
  const local = generateKeyPairSync('ec', { namedCurve: 'prime256v1' })
  const publicDer = signed ? manifestKey : local.publicKey.export({ format: 'der', type: 'spki' })
  const config = signed?.config ?? Buffer.from(JSON.stringify({ api: 'https://service.example.invalid', switches }))
  const signature = signed?.signature ?? sign('sha256', config, local.privateKey)
  const state = { key: null, config, signature, registrations: 0, generators: 0, signed: 0, device: randomUUID() }
  const slots = new Map()
  const keyAt = alias => alias.endsWith('.v1') ? state.key : slots.get(alias)
  const huks = {
    HuksKeyAlg: {}, HuksKeyPurpose: {}, HuksKeySize: {}, HuksTag: {}, HuksKeyDigest: {},
    async hasKeyItem(alias) { return !!keyAt(alias) },
    async generateKeyItem(alias) {
      assert.ok(!keyAt(alias))
      state.generators++
      const key = generateKeyPairSync('ec', { namedCurve: 'prime256v1' })
      if (alias.endsWith('.v1')) state.key = key
      else slots.set(alias, key)
    },
    async exportKeyItem(alias) { return { outData: keyAt(alias).publicKey.export({format:'der',type:'spki'}) } },
    async initSession(alias) { return { handle: alias } },
    async abortSession() {},
    async finishSession(alias, options) {
      state.signed++
      return { outData: sign('sha256', options.inData, keyAt(alias).privateKey) }
    }
  }
  const cryptoFramework = {
    createMd() {
      const hash = createHash('sha256')
      return { updateSync: blob => hash.update(blob.data), digestSync: () => ({ data: hash.digest() }) }
    },
    createRandom: () => ({ generateRandomSync: n => ({ data: randomBytes(n) }) }),
    createAsyKeyGenerator: () => ({ convertKey: async blob => ({ pubKey: blob.data }) }),
    createVerify() {
      let key
      return {
        init: async bytes => { key = { key: Buffer.from(bytes), type: 'spki', format: 'der' } },
        verify: async (msg, sig) => verify('sha256',msg.data,key,sig.data)
      }
    }
  }
  const util = {
    TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) },
    TextDecoder: { create: () => ({ decodeToString: b => Buffer.from(b).toString() }) },
    Base64Helper: class {
      encodeToStringSync(bytes, type) { return Buffer.from(bytes).toString(type ?? 'base64') }
      decodeSync(s) { return Buffer.from(s, 'base64') }
    },
    Type: { BASIC_URL_SAFE: 'base64url' }, generateRandomUUID: () => randomUUID()
  }
  const crypto = arkts('core/official/OfficialCrypto', ['utf8','asText','base64','unbase64','uniqueNonce',
    'hexDigest','verifyServiceFile','DeviceSigner'], { huks, cryptoFramework, util, ...wire })
  const files = arkts('core/official/DeviceFiles', ['DeviceFiles'], { ...wire,
    fileIo: { accessSync: path => records.has(path), mkdirSync() {} },
    AtomicFile: { writeText(path, data) { records.set(path,data) }, readText(path) { return records.get(path) ?? '' } }
  })
  const ServiceTransport = {
    async send(url, headers, data, limit=4*1024*1024) {
      const target = new URL(url)
      const path = target.pathname + target.search
      const method = data === undefined ? 'GET' : 'POST'
      if (path.endsWith('/official-service.json')) return { status: 200, data: state.config, ref: '' }
      if (path.endsWith('/official-service.json.sig')) return { status: 200, data: state.signature, ref: '' }
      const request = { method, path, headers, data }
      requests.push(request)
      if (path === '/v1/devices/register') state.registrations++
      const answer = await send(request, state)
      const bytes = Buffer.from(typeof answer.body === 'string' ? answer.body : JSON.stringify(answer.body))
      assert.ok(bytes.length <= limit)
      return { status: answer.status ?? 200, data: bytes, ref: '' }
    }
  }
  const deps = { ...wire, ...files, ...crypto, ServiceTransport, UiLanguage: { locale: 'zh-Hans' }, BuildInfo: { versionCode: () => 1000000 }, util }
  if (modules) deps.Modules = modules
  Object.assign(deps, arkts('core/official/ServiceDiscovery', ['ServiceDiscovery'], deps))
  Object.assign(deps, arkts('core/official/ServiceIdentity', ['ServiceIdentity'], deps))
  Object.assign(deps, arkts('core/official/OfficialSession', ['OfficialSession'], deps))
  const fresh = () => new deps.OfficialSession(ctx)
  return { fresh, api: fresh(), requests, state, records, ctx, deps }
}

export function feedbackStore(host) {
  const globals = { ...host.deps, BuildInfo: { version: () => '0.1.0' }, deviceInfo: { productModel: 'Sample' },
    AppStorage: { setOrCreate: (key, value) => {host.state[key] = value} } }
  Object.assign(globals, arkts('core/feedback/FeedbackData', ['emptyFeedback','emptyDraft','replyCount','unread','hasUnread',
    'canSend','validDraft','ticketId','feedbackDue','decodeFeedback','mergePull','acknowledge'], globals))
  const { FeedbackStore } = arkts('core/feedback/FeedbackStore',['FeedbackStore'],globals)
  return { store: new FeedbackStore(host.ctx), helpers: globals }
}

export function accountHost(host = serviceHost(), options = {}) {
  const vault = new Map()
  const globals = { ...host.deps,
    deviceInfo: { productModel: 'Example Device' },
    AppStorage: { setOrCreate: (k,v) => { host.state[k] = v } },
    DeviceVault: {
      put(scope, value) {
        const id = randomUUID()
        vault.set(id, { scope, value })
        return id
      },
      get(scope, id) {
        const item = vault.get(id)
        assert.equal(item?.scope, scope)
        return item.value
      },
      release: id => vault.delete(id)
    }
  }
  const use = (file, names) => Object.assign(globals, arkts('core/official/' + file, names.split(' '), globals))
  use('Wallet','blankWallet validAmount validWallet readWallet settledWallet amount serviceDate')
  use('ServiceInfo','purposeGroup notices trialInfo disclosure')
  use('AccountLedger','AccountLedger parseLedger parseUsage localMidnight')
  Object.assign(globals, arkts('core/modules/StoreBilling', ['Distribution','DISTRIBUTION']))
  use('Checkout','Checkout catalog readCatalog safeWebsite emptyStore')
  use('Toolbox','Toolbox blankCode')
  use('AccountRecovery','AccountRecovery recoveryCode redeemCode groupedCode')
  use('OfficialAccount','OfficialAccount')
  const fresh = () => new globals.OfficialAccount(host.ctx, options.checkout)
  return { account: fresh(), fresh, vault, helpers: globals, host }
}

export function workHost(host, audio, opts = {}) {
  const a = accountHost(host)
  const g = a.helpers
  const use = (file,names) => Object.assign(g,arkts('core/official/'+file,names.split(' '),g))
  Object.assign(g, {
    fileIo: {
      OpenMode:{READ_ONLY:0},openSync:path=>({fd:path}),statSync:()=>({size:audio?.length ?? 0}),
      readSync(_,buffer){new Uint8Array(buffer).set(audio);return audio.length},closeSync(){}
    },
    AppFlags:{hotwordFix:false, asrWifiOnly:false},
    AsrSchedule:{onWifi:()=>true}, explain:err=>err.code, UiLanguage:{text:key=>key}, $r:x=>x, ...opts
  })
  use('WorkJournal','WorkJournal newWorkId')
  use('OfficialMeter','OfficialMeter verifyReceipt')
  use('OfficialAudio','OfficialAudio audioEstimate audioMillis audioResult')
  use('OfficialChat','OfficialChat OfficialBatch officialPurpose readCompletion OFFICIAL_MODEL')
  const account = g.OfficialAccount.get(host.ctx)
  return { ...a,account,meter:g.OfficialMeter.get(host.ctx) }
}
