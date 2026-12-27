import assert from 'node:assert/strict'
import { createHash, randomUUID } from 'node:crypto'
import { arkts } from './arkts.mjs'

export function channelHost() {
  const files = new Map(), keys = new Map(), fail = {}
  const key = attrs => new TextDecoder().decode(attrs.get('a'))
  const asset = {
    Tag: { ALIAS: 'a', SECRET: 's', ACCESSIBILITY: 'p', RETURN_TYPE: 'r' },
    Accessibility: { DEVICE_FIRST_UNLOCKED: 1 }, ReturnType: { ALL: 0 },
    addSync(map) {
      assert.equal(map.get('p'),1)
      assert.ok(map.get('s').length<=1024)
      if (fail.add || (fail.limit && keys.size >= fail.limit)) throw Error('locked')
      keys.set(key(map),map)
    },
    querySync(q) { return !fail.read && keys.has(key(q)) ? [keys.get(key(q))] : [] },
    removeSync(q) { keys.delete(key(q)) }
  }
  const AtomicFile = {
    encodeUtf8: text => new TextEncoder().encode(text).buffer, decodeUtf8: b => new TextDecoder().decode(b),
    readText: p => files.get(p) ?? '',
    writeText(p,t) { if(fail.write) throw Error('disk'); files.set(p,t) }
  }
  const runtime = { asset, AtomicFile, util: { generateRandomUUID: () => randomUUID() }, Uint8Array, ArrayBuffer,
    utf8: text => Buffer.from(text), base64: bytes => Buffer.from(bytes).toString('base64'),
    hexDigest: bytes => createHash('sha256').update(bytes).digest('hex'),
    fileIo: { accessSync: p => files.has(p), mkdirSync() {} }, ServiceFailure: Error }
  const add = (file,names) => Object.assign(runtime, arkts('core/'+file,names.split(' '),runtime))
  add('DeviceVault','DeviceVault')
  add('official/DeviceFiles','DeviceFiles')
  add('PushDaily','PushDaily PUSH_RECORD_KINDS')
  add('push/ChannelRules','CHANNEL_KINDS fields formats defaults checkFields customHeaders supportsRecords folderKind channelUrl safeFolder databaseId')
  add('push/Subscription','defaultPlan preset validPlan enabledTopics')
  add('push/ChannelStore','ChannelStore newChannel')
  const ctx = { filesDir:'app' }
  return { keys, files, fail, ctx, runtime, add, store: new runtime.ChannelStore(ctx) }
}

export function messageHost(crypto) {
  const h = channelHost()
  const {runtime:r,add}=h
  r.cryptoFramework = {
    createSymKeyGenerator: () => ({ convertKeySync: ({data})=>({raw:data,clearMem(){}}) }),
    createMac: () => {
      let mac
      return { initSync:key=>{mac=crypto.createHmac('sha256',key.raw)},
        updateSync:({data})=>mac.update(data),doFinalSync:()=>({data:mac.digest()}) }
    }
  }
  r.uniqueNonce = () => crypto.randomBytes(16).toString('base64url')
  r.asText = bytes => Buffer.from(bytes).toString('utf8')
  add('push/PushHttp','post mac256 bytesHex PushHttp httpResult')
  add('push/PushMessage','plain part render renderedFile topicName')
  add('push/MessageChannels','accepted messageRequest sendMessage')
  return h
}

export function documentHost(crypto){
  const h=messageHost(crypto)
  const {add}=h
  add('push/DocumentJournal','DocumentJournal targetKey')
  add('push/ObjectStorage','objectRequest ObjectStorage')
  add('push/NotionChannel','selectDataSource NotionChannel')
  add('push/ImaChannel','noteChanges ImaChannel')
  return h
}
