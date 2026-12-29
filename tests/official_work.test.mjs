import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { modelHarness } from './model_harness.mjs'
import { workHost, serviceHost } from './official_host.mjs'

function wav() {
  const bytes = Buffer.alloc(32044)
  bytes.write('RIFF')
  bytes.writeUInt32LE(32036,4)
  bytes.write('WAVEfmt ',8)
  bytes.writeUInt32LE(16,16)
  bytes.writeUInt16LE(1,20)
  bytes.writeUInt16LE(1,22)
  bytes.writeUInt32LE(16000,24)
  bytes.writeUInt32LE(32000,28)
  bytes.writeUInt16LE(2,32)
  bytes.writeUInt16LE(16,34)
  bytes.write('data',36)
  bytes.writeUInt32LE(32000,40)
  return bytes
}

function receipt(id) {
  return {requestId:id, chargedMillicredits:1, sources:{trial:0,subscription:0,creditPack:1},
    entitlements:{revision:2,trialMillicredits:0,paidMillicredits:9999}}
}

async function fixture(callback, switches={asr:true,ask:true,digest:true}) {
  const policy = { revision:'r1',trainingUse:'none',processors:[{role:'test',country:'CN'}] }
  const wallet = {revision:1, supportId:'TS-T123-4567',trialMillicredits:0,
    paidMillicredits:10000,processorsRevision:'r1',features:[]}
  const host = serviceHost({ switches, send:async (req,state)=>{
    const override = await callback?.(req)
    if (override) return override
    switch(req.path){
      case '/v1/processors': return {body:policy}
      case '/v1/catalog': return {body:{products:[],payments:[],minutesPerCredit:{asr:1}}}
      case '/v1/challenges': return {body:{challenge:randomBytes(32).toString('base64')}}
      case '/v1/devices/register': return {body:{deviceId:state.device}}
      case '/v1/wallet': return {body:wallet}
    }
    if(req.path.startsWith('/v1/asr?')){
      const id = new URLSearchParams(req.path.slice(req.path.indexOf('?')+1)).get('requestId')
      return {body:{sentences:[{startMs:25,endMs:750,speakerTag:'3',text:'ok'}],taoecho_credit_charge:receipt(id)}}
    }
    throw Error('Unexpected '+req.path)
  }})
  const { helpers:g,account,meter,fresh }=workHost(host,wav())
  await account.agree((await account.preview()).revision)
  const run = (explicit=false,allowed=()=>true)=>g.OfficialAudio.request(host.ctx,'test.wav',explicit,123,allowed)
  const audio = ()=>host.requests.filter(req=>req.path.startsWith('/v1/asr?'))
  return {g,account,host,meter,fresh,policy,wallet,run,audio}
}

test('official audio requires consent at dispatch, checks WAV duration, timestamps and wallet receipt',async()=>{
  const {g,account,run,audio}=await fixture()
  assert.equal((await run()).err,'CONSENT_REQUIRED')
  account.choose('asr',true)
  let n=0
  assert.equal((await run(false,()=>++n<3)).err,'CONSENT_REQUIRED')
  assert.equal(audio().length,0)
  const result=await run()
  assert.ok(result.ok,result.err)
  assert.equal(result.segments[0].start,.025)
  assert.equal(result.segments[0].speaker,3)
  assert.equal(result.durationMs,1000)
  assert.match(audio()[0].path,/durationMs=1000/)
  assert.equal(account.wallet.remaining,9999)
  assert.throws(()=>g.audioMillis(wav().subarray(0,200)),/AUDIO_INVALID/)
  assert.throws(()=>g.audioResult('{"sentences":[{"text":"t","startMs":1,"endMs":2000}]}',1000,1),/INVALID_REPLY/)
  account.revoke()
  assert.equal((await run(true)).err,'CONSENT_REQUIRED')
  assert.equal(audio().length,1)
})

test('service switches, changed processors and balance block uploads before dispatch',async()=>{
  const blocked=await fixture(null,{asr:false})
  assert.equal((await blocked.run(true)).err,'FEATURE_DISABLED')
  assert.equal(blocked.audio().length,0)
  const {policy,wallet,run,audio}=await fixture()
  wallet.paidMillicredits=0
  assert.equal((await run(true)).err,'INSUFFICIENT_TOKENS')
  policy.revision='r2'
  assert.equal((await run(true)).err,'PROCESSORS_CHANGED')
  assert.equal(audio().length,0)
})

test('daily limit counts only current-day audio debits, walking split rows using the complete cursor',async()=>{
  const now=Date.now()
  const row={at:now,feature:'asr',kind:'chat',deltaMillicredits:-900}
  const rows=Array.from({length:100},(_,i)=>({...row,id:String(200-i),feature:'digest'}))
  rows[99]={...row,id:'101.2'}
  const {account,run,audio}=await fixture(({path})=>{
    if(path==='/v1/wallet?limit=100') return {body:{entries:rows}}
    if(path==='/v1/wallet?limit=100&before=101.2') return {body:{entries:[
      {...row,id:'101.1',deltaMillicredits:-99},{...row,id:'100',at:0}
    ]}}
  })
  account.setAsrCap(1)
  assert.equal((await run(true)).err,'DAILY_LIMIT')
  assert.equal(audio().length,0)
  rows[99].deltaMillicredits=-500
  assert.ok((await run(true)).ok)
  assert.equal(audio().length,1)
})

test('unverified receipt retains the same random request id, no recording or text in the journal',async()=>{
  let once=true
  const {account,run,audio,host,g}=await fixture(({path})=>{
    if(once && path.startsWith('/v1/asr?')){
      once=false
      return {body:{sentences:[],taoecho_credit_charge:receipt('different')}}
    }
  })
  assert.equal((await run(true)).err,'INVALID_RECEIPT')
  assert.equal(account.wallet.remaining,10000)
  const stored=[...host.records].find(([k])=>k.includes('open-work'))[1]
  assert.deepEqual(Object.keys(JSON.parse(stored)[0]).sort(),['at','id','key'])
  assert.ok((await run(true)).ok)
  assert.equal(audio()[0].path,audio()[1].path)
  const wrong=receipt('id')
  wrong.sources.creditPack=2
  assert.throws(()=>g.verifyReceipt(JSON.stringify({taoecho_credit_charge:wrong}),'id'),/INVALID_RECEIPT/)
})

test('duplicate rows and malformed cursors cannot waive the daily limit',async()=>{
  const now=Date.now()
  const entry={id:'102',at:now,feature:'asr',kind:'chat',deltaMillicredits:-1}
  const rows=[entry,{...entry}]
  const {run,audio,account}=await fixture(({path})=>path.includes('?limit=')?{body:{entries:rows}}:undefined)
  account.setAsrCap(1)
  assert.equal((await run(true)).err,'INVALID_REPLY')
  rows[1].id='101.3'
  assert.equal((await run(true)).err,'INVALID_REPLY')
  rows[1].id='101'
  rows[1].at=now+1
  assert.equal((await run(true)).err,'INVALID_REPLY')
  assert.equal(audio().length,0)
})

function chatReply(request, text = 'answer', calls) {
  const msg={content:text,tool_calls:calls}
  return {body:{choices:[{message:msg}],taoecho_credit_charge:receipt(request.requestId)}}
}

test('a later interruption preserves the task identifiers of earlier batches, new work gets new ids',async()=>{
  const seen=[]
  const {g,host,account}=await fixture(req=>{
    if (req.path !== '/v1/chat/completions') return
    const payload=JSON.parse(Buffer.from(req.data))
    seen.push(payload)
    return chatReply(payload,JSON.stringify({events:[{title:'test',summary:'test',evidence:{title:[1],summary:[1]},from:1,to:1}],items:[]}))
  })
  const {Digest,run}=modelHarness(()=>assert.fail('must not use a custom provider'),false,g)
  account.choose('digest',true)
  const provider = Digest.candidates(host.ctx)[0]
  assert.equal(provider.id,g.OFFICIAL_MODEL)
  for (const completed of [false,true,true]){
    const batch=new g.OfficialBatch(host.ctx)
    batch.total=2
    try {
      assert.ok((await run(provider,['example'],0,1,batch)).ok)
    } finally { batch.finish(completed) }
  }
  assert.equal(seen.length,3)
  assert.notEqual(seen[0].requestId,seen[1].requestId)
  assert.equal(seen[0].taskId,seen[1].taskId)
  assert.notEqual(seen[1].taskId,seen[2].taskId)
  assert.equal(seen[0].response_format.type,'json_object')
  assert.equal(seen[0].stream,false)
  assert.equal(seen[0].run.part,1)
  assert.equal(seen[0].run.total,2)
  assert.equal(seen[0].model,undefined)
})

test('Ask is independent of digest, keeps tool replies intact and only submits the selected purpose',async()=>{
  const seen=[]
  const {g,host,account}=await fixture(req=>{
    if (req.path !== '/v1/chat/completions') return
    const body=JSON.parse(Buffer.from(req.data))
    seen.push(body)
    if (body.tools) return chatReply(body,'',[{id:'call_1',type:'function',function:{name:'lookup',arguments:'{}'}}])
    return chatReply(body)
  })
  let customCalls=0
  const {Digest,Providers}=modelHarness(()=>{customCalls++;throw Error('unexpected')},false,g)
  Providers.loaded=true
  Providers.items=[]
  const ctx=host.ctx
  account.choose('ask',true)
  assert.equal(Digest.candidates(ctx).length,0)
  assert.equal((await Digest.ask(ctx,'s','u')).content,'answer')
  const reply=await Digest.chat(ctx,[{role:'user',content:'u'}],'[{"type":"function","function":{"name":"lookup"}}]')
  assert.equal(reply.calls[0].name,'lookup')
  assert.equal(reply.calls[0].id,'call_1')
  assert.equal(seen[1].taskId,undefined)
  assert.equal(seen[1].response_format,undefined)
  assert.equal(seen[1].messages[0].role,'user')
  account.choose('ask',false)
  account.choose('digest',true)
  await assert.rejects(Digest.ask(ctx,'s','u'))
  for(const label of ['回顾','寻物','手动待办','专题','草稿','技能','合并']) await Digest.ask(ctx,'s','u',label)
  assert.deepEqual(seen.map(r=>r.purpose),['ask','ask','review','things','todo','topic','draft','skill','digest'])
  assert.equal(customCalls,0)
})

test('unavailable tools request prefetch, account changes or revocation cannot reuse the original task',async()=>{
  const {g,host,account,policy}=await fixture(req=>{
    if(req.path==='/v1/chat/completions')return {status:400,body:{error:{code:'INVALID_REQUEST'}}}
  })
  const {Digest}=modelHarness(()=>assert.fail('no fallback'),false,g)
  const ctx=host.ctx
  account.choose('ask',true)
  await assert.rejects(Digest.chat(ctx,[{role:'user',content:'u'}],'[{}]'),/ASK_TOOLS_UNSUPPORTED/)
  account.choose('digest',true)
  const batch=new g.OfficialBatch(ctx)
  const permit=await g.OfficialMeter.get(ctx).authorize('digest')
  account.revoke()
  await account.agree(policy.revision)
  account.choose('digest',true)
  assert.throws(()=>batch.check(),/CONSENT_REQUIRED/)
  await assert.rejects(g.OfficialMeter.get(ctx).send(permit,'old',{path:'/v1/chat/completions',body:'{}'}),/CONSENT_REQUIRED/)
  assert.equal(host.requests.filter(r=>r.path==='/v1/chat/completions').length,1)
})

test('moving wallets pauses automatic work across restarts and does not select an old API key',async()=>{
  const {account,g,host,wallet,fresh}=await fixture()
  account.choose('digest',true)
  account.choose('asr',true)
  wallet.supportId='TS-T123-7777'
  await account.refresh()
  assert.ok(account.needsReview)
  assert.ok(fresh().paused('review'))
  assert.ok(!account.selected('digest'))
  assert.ok(g.OfficialChat.handles(host.ctx,'topic'))
  assert.ok(!g.OfficialChat.handles(host.ctx,'ask'))
  await assert.rejects(g.OfficialChat.text(host.ctx,'digest','s','u'),/CHOICE_PAUSED/)
  assert.equal(host.requests.some(r=>r.path==='/v1/chat/completions'),false)
  account.choose('asr',true)
  account.choose('digest',false)
  assert.ok(!account.needsReview)
  assert.ok(account.selected('asr'))
  assert.ok(!g.OfficialChat.handles(host.ctx,'topic'))
})
