import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { arkts } from './arkts.mjs'

const ui = { $r: key => key.slice('app.string.ui_'.length), UiLanguage: {
  locale: 'zh', text: (key, args = []) => [key, ...args].join(' ')
} }
const rules = arkts('core/link/LinkRules', ['validDay','linkDay','nextDay','defaultRange','opening','within','renew'])
const crypto = {
  utf8: s => new TextEncoder().encode(s), hexDigest: bytes => createHash('sha256').update(bytes).digest('hex')
}
const wire = arkts('core/claw/WeChatWire',
  ['trustedHost','nonempty','qrAddress','loginFor','parseResponse','readMessages','uploadAddress','WeChatFailure'], crypto)
const language = arkts('core/claw/ClawLanguage', ['intentPrompt','clawGuide'], { ...ui, ...rules })
const { validWindow, ClawRequests } = arkts('core/claw/ClawRequests', ['validWindow','ClawRequests'], { ...ui,...rules,...language })
const login = { token: 'mock', host: 'ilinkai.weixin.qq.com', owner: 'paired' }
const supportId = 'TS-TEST-0001'
const binding = () => ({ login, supportId, account:'one', cursor:'', handled:[] })
const now = new Date(2026,2,31,12).getTime()

test('只接收配对后的单人纯文本，登录与文件地址限制在微信 HTTPS 服务', () => {
  const base = { from_user_id:'paired', message_type:1, context_token:'context', create_time_ms:now,
    message_id:'a', item_list:[{type:1,text_item:{text:'test'}}] }
  const msgs = [base, base, ...[{from_user_id:'other'},{group_id:'group'},{message_type:2},
    {create_time_ms:now-1},{create_time_ms:now+60000},{item_list:[]},{item_list:[...base.item_list,...base.item_list]},
    {item_list:[{type:2,text_item:{text:'test'}}]},{context_token:''}].map(p => ({ ...base,...p }))]
  const result = wire.readMessages({ msgs,get_updates_buf:'next' },'paired','',now,now)
  assert.equal(result.messages.length,2)
  assert.equal(result.messages[0].id,result.messages[1].id)
  assert.equal(result.cursor,'next')
  for (const url of ['http://liteapp.weixin.qq.com/', 'https://liteapp.weixin.qq.com.invalid/',
    'https://untrusted.invalid@liteapp.weixin.qq.com/', 'https://liteapp.weixin.qq.com:81/']) {
    assert.throws(() => wire.qrAddress(url))
    assert.throws(() => wire.uploadAddress({ upload_full_url:url },'file'))
  }
  assert.throws(() => wire.parseResponse(200,'{"errcode":-14}'), /expired/)
  assert.equal(wire.loginFor({ bot_token:'x', ilink_user_id:'y' },login.host).owner,'y')
  assert.ok(wire.qrAddress('https://liteapp.weixin.qq.com/test'))
})

test('固定命令不调用模型，只有明确确认才能导出日期范围或解除配对', async () => {
  let clock = now, up = 100, calls=0
  const reader = {
    classify: async (system, q) => {
      calls++
      return JSON.stringify(q === 'query' ? {action:'ask'} : {action:'export',from:'2026-03-01',to:'2026-03-07'})
    },
    ask:async () => 'response',
    exportDays:async (a,b) => ({ name:a + '/' + b })
  }
  const r = new ClawRequests(reader, () => clock, () => up)
  const ask = (text, time=clock) => r.handle(text,time)
  assert.ok((await ask('幫助')).text.length > 50)
  assert.equal((await ask("Today's memories")).name,'2026-03-31/2026-03-31')
  assert.equal((await ask('昨日记忆')).name,'2026-03-30/2026-03-30')
  assert.equal(calls,0)
  assert.equal((await ask('query')).text,'response')
  assert.equal((await ask('确认')).text,'wx_late')
  assert.match((await ask('archive')).text,/2026-03-01 2026-03-07/)
  clock += 100
  r.delivered()
  assert.equal((await ask('确认',now)).text,'wx_late')
  await ask('archive')
  assert.equal((await ask('確認')).name,'2026-03-01/2026-03-07')
  assert.equal((await ask('confirm')).text,'wx_late')
  await ask('disconnect')
  await ask('取消')
  assert.equal((await ask('确认')).text,'wx_late')
  await ask('解除绑定')
  up += 300000
  assert.equal((await ask('确认')).text,'wx_late')
  await ask('解除绑定')
  assert.equal((await ask('确认')).disconnect,true)
  assert.equal(validWindow('2024-01-01','2024-12-31','2026-03-31'),true)
  assert.equal(validWindow('2024-01-01','2025-01-01','2026-03-31'),false)
  assert.equal(validWindow('2025-02-29','2025-03-01','2026-03-31'),false)
  assert.equal(validWindow('2026-03-31','2026-04-01','2026-03-31'),false)
})

test('微信问答去掉修改工具，模型返回未声明的动作也被拒绝', async () => {
  const { AskTools } = arkts('core/AskTools',['AskTools'])
  assert.deepEqual(JSON.parse(AskTools.readDefinitions()).map(x=>x.function.name),
    ['search_lines','search_events','list_items','get_day','find_things'])
  assert.ok(AskTools.definitions().includes('propose_change'))
  class PromptPack { static fill(v) { return v } template() { return 'prompt' } }
  const { AskEngine } = arkts('core/AskEngine',['AskEngine'],{ AskTools, PromptPack,
    ASK_TOOLS_UNSUPPORTED:'unsupported', hilog:{info(){}}, Digest:{
      chat:async () => ({ provider:'mock',content:'',calls:[{name:'propose_change',arguments:'{}'}] })
    } })
  await assert.rejects(AskEngine.answerTools({}, 'test', undefined, () => {}),/ask_read_only/)
})

test('单日和多日只导出每日整理结果，跳过空日，期间关闭立即终止', async () => {
  let stopped=false
  const entries=[]
  class LinkDocuments {
    constructor(ctx, selection) { assert.ok(!Object.values(selection.requested).some(Boolean)) }
    dailyMemory(day) { return day.endsWith('02') ? '' : day }
  }
  const { MemoryReader } = arkts('core/claw/MemoryReader',['MemoryReader'], {
    ...ui,...rules,...crypto, validWindow, LinkDocuments, coopTick:async()=>{},
    documentZip:async(names,texts) => { entries.push(...names);return new Uint8Array([1]).buffer }
  })
  const r=new MemoryReader({},()=>{if(stopped)throw Error('stop')})
  const one=await r.exportDays('2025-01-01','2025-01-01')
  assert.equal(new TextDecoder().decode(one.body),'2025-01-01')
  assert.equal(one.name,'涛声-2025-01-01.md')
  const multi=await r.exportDays('2025-01-01','2025-01-03')
  assert.equal(multi.name,'涛声-2025-01-01_2025-01-03.zip')
  assert.deepEqual(entries,['涛声-2025-01-01.md','涛声-2025-01-03.md'])
  const task=r.exportDays('2025-01-01','2025-01-03')
  stopped=true
  await assert.rejects(task,/stop/)
})

test('配对凭证只存在本机密钥库，保存失败不丢旧绑定，解绑先清除引用', () => {
  const secrets = new Map()
  let file='', fail=false, seq=0
  class DeviceFiles { read(){return file} write(_,next){ if(fail) throw Error('disk');file=next } }
  const DeviceVault = {
    put(scope,text){const ref='ref-'+ ++seq; secrets.set(ref,text); return ref},
    get(scope,ref){return secrets.get(ref)},
    release(ref){secrets.delete(ref)}
  }
  const { ClawVault,remember }=arkts('core/claw/ClawVault',['ClawVault','remember'],{...wire,DeviceFiles,DeviceVault})
  const v=new ClawVault({}), b=binding()
  v.save(b)
  assert.equal(file,'ref-1')
  assert.equal(remember(b,'1'.repeat(64)),true)
  assert.equal(remember(b,'1'.repeat(64)),false)
  fail=true
  assert.throws(()=>v.save(b))
  assert.equal(secrets.size,1)
  assert.equal(v.read().handled.length,0)
  fail=false
  v.save(b)
  assert.equal(v.read().handled.length,1)
  v.remove()
  assert.equal(new ClawVault({}).bound(),false)
  assert.equal(secrets.size,0)
})

const { remember } = arkts('core/claw/ClawVault',['remember'],wire)
const flush = async() => { await new Promise(resolve => setImmediate(resolve)) }

function harness({pair=false, batches=[], responses=[], failAtSend=false}={}) {
  let up=1000, stopped=false, counter=0, last, canceled=false, reason=''
  const wall=Date.now()
  const timers=new Map(), events=[], sent=[], phases=[]
  const account = { version:0,accepted:true,
    wallet:{ supportId,features:['clawBot'],trial:1,trialExpires:wall+100000 },
    api:{ request:async data=>{
      assert.equal(data.path,'/v1/claw/access')
      events.push('verify')
      return JSON.stringify({account:'one',allowed:true,validForMs:120000,...responses.shift()})
    }}
  }
  const access = arkts('core/claw/ClawAccess',['ClawAccess','eligible','authorized','elapsed'],{
    ...wire,systemDateTime:{getUptime:()=>up,TimeType:{STARTUP:0}}, ServiceFailure:Error
  })
  let bound=!pair
  const vault = { bound:()=>bound, save(b){bound=true; last=structuredClone(b);events.push('save')} }
  let abort
  const client={
    login:async show=>{show('qr');return login},
    async poll(_,cursor,since) {
      events.push('poll')
      const batch=batches.shift()
      if(!batch) return new Promise((resolve,reject)=>{abort=()=>reject(new wire.WeChatFailure('closed'))})
      return { cursor:'c',messages:batch.map(([id,text,dt=0])=>({id:id.repeat(64),text,time:since+dt,context:'ctx'})) }
    },
    async send(_,context,reply,verify) {
      await verify()
      sent.push(reply)
      events.push('send')
      if(failAtSend) throw Error('network')
    },
    cancel() { canceled=true;abort?.() }
  }
  class MemoryReader {
    constructor(ctx,guard){this.guard=guard}
    async classify() { events.push('model');return '{"action":"ask"}' }
    async ask() { this.guard();return 'answer' }
  }
  const {ClawSession}=arkts('core/claw/ClawSession',['ClawSession'],{
    ...ui,...wire,...rules,...access,...language, MemoryReader,ClawRequests,remember,
    pairingCode:()=> '134679',setTimeout(fn,ms){timers.set(++counter,{fn,ms});return counter},clearTimeout(i){timers.delete(i)}
  })
  const b=pair?undefined:binding()
  const session=new ClawSession({},vault,client,account,b,state=>phases.push(state),why=>{
    reason=why;stopped=true;session.close()
  })
  const task=session.run(b)
  return {
    phases, events, sent, task, session, account, timers,
    get reason(){return reason}, get last(){return last}, get canceled(){return canceled},
    get eligible(){return access.eligible(account,wall)},
    async advance(ms) {
      up+=ms
      for(const [i,event] of [...timers]) {
        if(!timers.has(i))continue
        if(event.ms>ms){event.ms-=ms;continue}
        timers.delete(i)
        event.fn()
      }
      await flush()
    }
  }
}

test('扫码后必须回传六位码才能保存；五次错误、超时或换号均不得发送', async () => {
  const h=harness({pair:true,batches:[[['a','134679']]]})
  await flush()
  assert.deepEqual(h.phases.slice(0,4).map(s=>s.phase),['checking','scan','code','online'])
  assert.ok(h.last && h.sent.length===1)
  assert.equal(h.phases.at(-1).code,'')
  assert.equal(h.phases.at(-1).until,1801000)
  await h.advance(1800000)
  await h.task
  assert.equal(h.reason,'window')
  assert.ok(h.canceled)
  const fail=harness({pair:true,batches:[Array.from('abcde',id=>[id,'incorrect'])]})
  await fail.task
  assert.equal(fail.reason,'expired')
  assert.equal(fail.last,undefined)
  assert.equal(fail.sent.length,0)
  const timed=harness({pair:true})
  await flush()
  await timed.advance(300000)
  assert.equal(timed.reason,'timeout_pair')
  const switched=harness({batches:[[['a','question']]],responses:[{},{},{account:'two'}]})
  await switched.task
  assert.equal(switched.reason,'switch')
  assert.equal(switched.sent.length,0)
})

test('去重在查询前完成，同批消息不能确认解绑，关闭前消息不处理，回复才续期', async () => {
  const h=harness({batches:[[['a','old',-1],['b','query'],['b','query']], [['c','disconnect'],['d','confirm']]]})
  await flush()
  assert.equal(h.sent.length,1)
  assert.equal(h.sent[0].text,'answer')
  assert.ok(h.events.indexOf('save') < h.events.indexOf('model'))
  assert.equal(h.last.handled.length,1)
  await h.advance(10000)
  assert.equal(h.sent.at(-1).text,'wx_late')
  assert.equal(h.phases.at(-1).until,1811000)
  assert.equal(h.phases.at(-1).latest,7201000)
  h.session.close()
  await h.task
  assert.equal(h.timers.size,0)
  assert.equal(h.eligible,true)
  h.account.wallet.trial=0
  assert.equal(h.eligible,false)
})

test('授权被撤销即停止。回复送达不明时不自动重复发送或重复提问', async () => {
  const blocked=harness({ responses:[{allowed:false}] })
  await blocked.task
  assert.equal(blocked.reason,'locked')
  assert.ok(!blocked.events.includes('poll'))
  const fail=harness({batches:[[['a','question']],[['a','question']]],failAtSend:true})
  await flush()
  assert.equal(fail.phases.at(-1).phase,'retry')
  await fail.advance(2000)
  assert.equal(fail.sent.length,1)
  assert.equal(fail.events.filter(x=>x==='model').length,1)
  fail.session.close()
  await fail.task
})
