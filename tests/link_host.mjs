import {arkts} from './arkts.mjs'
import {createHash,createCipheriv,createHmac,randomBytes} from 'node:crypto'
import assert from 'node:assert/strict'

export const linkModule=(name,keys,imports={})=>arkts('core/link/'+name,keys.split(' '),imports)
export const utf8=s=>new TextEncoder().encode(s)
export const asText=b=>new TextDecoder().decode(b)
export const hexDigest=bytes=>createHash('sha256').update(bytes).digest('hex')
export const testKeys={encryption:Buffer.from(Array.from({length:32},(_,i)=>i)).toString('hex'),
  authentication:Buffer.from(Array.from({length:32},(_,i)=>32+i)).toString('hex')}
const cryptoFramework={
  CryptoMode:{ENCRYPT_MODE:0},
  createRandom:()=>({generateRandomSync:n=>({data:randomBytes(n)})}),
  createSymKeyGenerator:kind=>({convertKeySync:({data})=>({kind,raw:Buffer.from(data),clearMem(){this.raw.fill(0)}})}),
  createMd(name){
    assert.equal(name,'SHA256')
    const md=createHash('sha256')
    return {updateSync:b=>md.update(b.data),digestSync:()=>({data:md.digest()})}
  },
  createMac(name){
    assert.equal(name,'SHA256')
    let mac
    return {
      initSync(secret){assert.equal(secret.kind,'HMAC');mac=createHmac('sha256',secret.raw)},
      updateSync:b=>mac.update(b.data),doFinalSync:()=>({data:mac.digest()})
    }
  },
  createCipher(name){
    assert.equal(name,'AES256|CBC|PKCS7')
    let cipher
    return {
      initSync(mode,secret,params){
        assert.equal(mode,0)
        assert.equal(secret.kind,'AES256')
        assert.equal(params.algName,'IvParamsSpec')
        cipher=createCipheriv('aes-256-cbc',secret.raw,params.iv.data)
      },
      updateSync:b=>({data:cipher.update(b.data)}),
      doFinalSync:b=>({data:Buffer.concat([cipher.update(b.data),cipher.final()])})
    }
  }
}
export const crypt=linkModule('LinkCrypto','linkId makeCode linkKeys keyMaterial sealDocument sealIndex',{cryptoFramework,utf8})
export const rules=linkModule('LinkRules','MINUTE_MS defaultRange defaultShares validLink validPack validJob validDay linkDay nextDay validRange validShares scopeOf startOf weekLabel packSpecs measureLink opening within renew')
export const defaultSelection=()=>({requested:rules.defaultShares(),available:{...rules.defaultShares(),transcript:true},
  range:rules.defaultRange()})

export const format=linkModule('LinkFormat','dailyDoc cardDoc sceneStats eventRange dailyMarkdown transcriptMarkdown cardMarkdown topicMarkdown itemMarkdown',{...rules})

import { io } from './backup_host.mjs'
export function packHost(patch={}) {
  const day=rules.linkDay(Date.now()), at=Date.now()-5
  const results=[]
  const deps={...format,...rules,...crypt, fileIo:io, setTimeout, clearTimeout,
    i18n:{getTimeZone:()=>({getID:()=>Intl.DateTimeFormat().resolvedOptions().timeZone})},
    statvfs:{getFreeSizeSync:()=>2**30},
    AppFlags:{locationOn:false,autoSleep:false,nightIncludeInPush:true},
    ST_DONE:'Done',Topic:{load:()=>[]},Stars:{load:()=>[]},Skills:{allCards:()=>[]},
    ScreenArchive:class { static available(){return false} },
    SegmentStore:{loadTranscripts:(_ctx,d)=>d===day?[{text:'words',spkName:'A',startMs:at,durMs:2}]:[]},
    Diary:{load:()=>undefined},NightTrend:{load(){throw Error('disabled sleep')}},
    FootprintBuilder:{build(){throw Error('disabled location')}},
    MemoryStore:{
      loadState:()=>({accepted:[],done:[],hidden:[],ignored:[],manual:[]}),loadItems:()=>[],allDays:()=>[day],
      loadDay:(_ctx,d)=>({events:d===day?[{scene:'chat',title:'edited',points:['visible'],place:'private',startMs:at,endMs:at+1}]:[]})
    },
    documentZip:async (names,contents)=>{
      const documents=Object.fromEntries(names.map((f,i)=>[f,contents[i]]))
      results.push(documents)
      return utf8(JSON.stringify(documents)).buffer
    }, ...patch}
  const docs=linkModule('LinkDocuments','LinkDocuments availableShares',deps)
  const packs=linkModule('LinkPacks','LinkPacks',{...deps,...docs})
  return {...docs,...packs,results,deps}
}

export const wire=linkModule('LinkWire','LinkFailure LinkEvents displayName readTicket linkList',{...rules,asText})
export const ticket=(options={})=>wire.readTicket(JSON.stringify({
  access:'member',ticket:'mock',expiresAt:Date.now()+900000,memberUntil:Date.now()+3600000,maxLinks:5,
  relay:'https://relay.example.invalid/v1/relay',public:'https://example.invalid/c',...options
}))
export function relayHost(createHttp,patch={}) {
  const http={createHttp,RequestMethod:{GET:'GET',POST:'POST',DELETE:'DELETE'},HttpDataType:{STRING:1}}
  return linkModule('LinkRelay','LinkRelay LinkTransfer',{...wire,...rules,utf8,hexDigest,http,
    setTimeout,clearTimeout,setInterval,clearInterval,...patch})
}

export function agentHost(ctx,transport,patch={}) {
  const secrets=new Map(),files=new Map(),app=new Map()
  const DeviceVault={
    put(scope,value) {
      const ref=randomBytes(20).toString('hex')
      secrets.set(ref,{scope,value})
      return ref
    },
    get(scope,ref) { const record=secrets.get(ref);assert.equal(record?.scope,scope);return record.value },
    release:ref=>secrets.delete(ref)
  }
  const account={accepted:true,removed:false,moved:false,consent:'test',version:0,
    wallet:{supportId:'TS-AAAA-BBBB',features:['agentLink']},
    api:{request:async request=>{
      assert.equal(request.path,'/v1/link/ticket')
      return JSON.stringify(ticket())
    }},reconcile:async()=>{}}
  class DeviceFiles {
    read(name) { return files.get(name)??'' }
    write(name,value) { files.set(name,value) }
  }
  const deps={...rules,...crypt,...wire,...packHost(),...transport,DeviceFiles,DeviceVault,
    AppStorage:{setOrCreate:(k,v)=>app.set(k,v)},OfficialAccount:{get:()=>account},
    setTimeout,clearTimeout,setInterval,clearInterval,...patch}
  const use=(file,names)=>Object.assign(deps,linkModule(file,names,{...deps}))
  use('LinkVault','LinkVault')
  use('LinkState','listAgents emptyLinkState publishProgress linkSizes')
  use('LinkChannel','LinkChannel')
  use('AgentLink','AgentLink')
  const create=()=>new deps.AgentLink(ctx)
  return {secrets,files,app,account,create,agent:create(),deps}
}
