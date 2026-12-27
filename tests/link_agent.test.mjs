import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setImmediate as turn } from 'node:timers/promises'
import { agentHost, relayHost, ticket, rules } from './link_host.mjs'

function setup(t, options={}) {
  const dir=mkdtempSync(join(tmpdir(),'tao-link-'))
  const ctx={filesDir:dir,cacheDir:dir,getApplicationContext:()=>ctx}
  const remote=new Map(), announcements=[]
  let receive,connected,permit='member',issues=0,online=true
  class LinkRelay {
    async register(_t,id,code) {
      assert.ok(code)
      remote.set(id,{id,createdAt:Date.now(),name:'',lastReadAt:0,wantAt:0,pairedAt:0})
    }
    async links(){return [...remote.values()]}
    async remove(_t,id){if(!online)throw Error('link_network');remote.delete(id)}
    async announce(_t,gate){announcements.push(gate?.link??null)}
    listen(_t,stream,ready,event) {
      receive=event
      connected=stream
      ready()
      return new Promise(resolve=>{stream.abort=resolve})
    }
  }
  const { LinkTransfer } = relayHost(()=>{throw Error('unexpected network')})
  const host=agentHost(ctx,{LinkRelay,LinkTransfer},options)
  host.account.api.request=async ({path})=>{
    assert.equal(path,'/v1/link/ticket')
    issues++
    return JSON.stringify(ticket({access:permit,ticket:'test'+issues}))
  }
  const {agent}=host
  const prepare=async ()=>{
    await agent.prepare(agent.review())
    await turn()
    assert.ok(agent.state().online)
    const pending=agent.state().pending
    assert.ok(pending?.id)
    return pending.id
  }
  const finish=async (id,name='Robot')=>{
    Object.assign(remote.get(id),{pairedAt:Date.now(),name})
    receive('paired',{link:id,name})
    await turn()
    assert.equal(agent.state().pending,undefined)
    assert.ok(agent.state().agents.some(row=>row.id===id))
  }
  const pair=async name=>{const id=await prepare();await finish(id,name);return id}
  t.after(()=>{
    agent.close()
    host.deps.AgentLink.shutdown()
    rmSync(dir,{recursive:true,force:true})
  })
  return {...host,ctx,prepare,finish,pair,remote,announcements,
    online:value=>online=value, access:value=>permit=value,
    stream:()=>connected,issues:()=>issues}
}

test('配对口令和密钥不写普通文件，重新启动保留配对，不自动开放',async t=>{
  const h=setup(t)
  const id=await h.prepare()
  const offer=h.agent.pairing()
  const persisted=JSON.stringify([...h.files])
  for (const value of [offer.code, offer.keys.encryption, offer.keys.authentication]) assert.ok(!persisted.includes(value))
  assert.equal(h.secrets.size,1)
  await h.finish(id,'First')
  assert.throws(()=>h.agent.pairing(),/link_changed/)
  h.agent.close()
  assert.equal(h.stream().cancelled,true)
  await turn()
  const after=h.create()
  await after.refresh()
  assert.equal(after.state().opening,undefined)
  assert.equal(after.state().agents[0].name,'First')
  assert.equal(h.announcements.at(-1),null)
})

test('改范围立即关闭且不接受旧确认，换账户不沿用原话授权和配对',async t=>{
  const h=setup(t)
  const id=await h.pair()
  const before=h.agent.review(id)
  const input={...rules.defaultShares(),transcript:true}
  h.agent.select(input,{span:'month',since:''})
  input.transcript=false
  assert.equal(h.agent.state().opening,undefined)
  assert.equal(h.agent.selection().requested.transcript,true)
  await assert.rejects(h.agent.open(id,before),/link_review/)
  await h.agent.open(id,h.agent.review(id))
  await turn()
  const stream=h.stream()
  assert.equal(h.announcements.at(-1),id)
  const prior=h.account.wallet.supportId
  h.account.version++
  h.account.wallet.supportId='TS-ACCT-BBBB'
  const newState=h.agent.state()
  assert.equal(stream.cancelled,true)
  assert.equal(newState.opening,undefined)
  assert.equal(newState.agents.length,0)
  assert.equal(newState.selection.requested.transcript,false)
  await assert.rejects(h.agent.open(id),/link_gone/)
  h.account.version++
  h.account.wallet.supportId=prior
  assert.equal(h.agent.state().selection.requested.transcript,true)
  assert.equal(h.agent.state().opening,undefined)
})

test('多个智能体只接受指定对象，过期、未来和已忽略的请求不提示',async t=>{
  const h=setup(t)
  const first=await h.pair('A')
  const second=await h.pair('B')
  h.agent.close()
  await turn()
  const active=h.create()
  h.remote.get(first).wantAt=Date.now()-11*60000
  h.remote.get(second).wantAt=Date.now()+3*60000
  await active.refresh()
  assert.equal(active.state().request,undefined)
  h.remote.get(first).wantAt=Date.now()-80
  h.remote.get(second).wantAt=Date.now()-41
  await active.refresh()
  assert.equal(active.state().request.id,first)
  active.dismiss(first)
  assert.equal(active.state().request,undefined)
  const old=active.review(second)
  h.remote.get(second).name='C'
  await assert.rejects(active.open(second,old),/link_review/)
  await active.open(second,active.review(second))
  try {
    assert.equal(active.state().opening.link,second)
    assert.equal(h.announcements.at(-1),second)
  } finally {active.close()}
})

test('每次新建或重新开放都复核授权，权限失效停止旧通道',async t=>{
  const h=setup(t)
  await h.agent.refresh()
  const issued=h.issues()
  const id=await h.pair()
  assert.ok(h.issues()>issued)
  h.access('expired')
  await h.agent.refresh()
  assert.equal(h.agent.state().access,'expired')
  assert.equal(h.agent.state().opening,undefined)
  assert.equal(h.stream().cancelled,true)
  await assert.rejects(h.agent.open(id),/link_membership/)
  await assert.rejects(h.agent.prepare(),/link_membership/)
  h.account.wallet.features=[]
  assert.equal(h.agent.state().active,false)
})

test('撤销先删除本机密钥，离线时保留删除任务，上线后补办',async t=>{
  const h=setup(t)
  const id=await h.pair()
  h.online(false)
  await h.agent.disconnect(id)
  assert.equal(h.agent.state().problem,'link_removal')
  assert.equal(h.agent.state().agents.length,0)
  assert.equal(h.secrets.size,0)
  assert.ok(h.remote.has(id))
  h.online(true)
  const after=h.create()
  await after.refresh()
  assert.equal(h.remote.size,0)
  assert.equal(after.state().agents.length,0)
})

test('重启清除没有成功配对的记录，普通页面回前台不创建新授权',async t=>{
  const h=setup(t)
  await h.deps.AgentLink.foreground(h.ctx)
  assert.equal(h.issues(),0)
  await h.prepare()
  const after=h.create()
  await after.refresh()
  assert.equal(h.remote.size,0)
  assert.equal(h.secrets.size,0)
  assert.equal(after.state().opening,undefined)
})
