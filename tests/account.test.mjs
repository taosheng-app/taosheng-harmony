import { test } from 'node:test'
import { randomBytes } from 'node:crypto'
import assert from 'node:assert/strict'
import { serviceHost, accountHost } from './official_host.mjs'

const disclosure = { revision: 'one', trainingUse: 'unverified', processors: [{ role: 'inference', country: 'CN' }] }
const initial = {
  revision: 7, supportId: 'TS-T123-4567', trialMillicredits: 0, paidMillicredits: 3201,
  processorsRevision: 'one', features: ['miniProgramStore']
}
const catalog = {
  products: [
    { id: 'p1', kind: 'plan', tier: 'e', periods: 1, priceFen: 0 },
    { id: 'p2', kind: 'plan', tier: 'e', periods: 2, priceFen: 0 },
    { id: 'extra', kind: 'pack', priceFen: 0 }
  ],
  payments: ['redeem']
}
function fixture(serve) {
  const host = serviceHost({send: async (req,state) => {
    const res = await serve?.(req,state)
    if (res) return res
    switch (req.path) {
      case '/v1/processors': return { body: disclosure }
      case '/v1/catalog': return { body: catalog }
      case '/v1/challenges': return { body: { challenge: randomBytes(32).toString('base64') } }
      case '/v1/devices/register': return { body: { deviceId: state.device } }
      case '/v1/wallet': return { body: initial }
      default: throw Error('Unexpected ' + req.path)
    }
  }})
  return accountHost(host)
}
async function ready(s) {
  const info = await s.preview()
  await s.agree(info.revision)
  await s.storeView()
}

test('disclosure, explicit registration and revocation are independent of provider choice', async () => {
  let rev = 'one'
  const {account:s,host,fresh} = fixture(req => req.path === '/v1/processors' ?
    {body:{...disclosure,revision:rev}} : undefined)
  await s.preview()
  assert.equal(host.state.registrations,0)
  await assert.rejects(s.agree('unknown'),/CONSENT_REQUIRED/)
  await s.agree('one')
  assert.equal(s.selected('ask'),false)
  s.choose('ask',true)
  assert.equal(fresh().selected('ask'),true)
  rev = 'two'
  await s.preview()
  assert.equal(s.accepted,false)
  assert.throws(()=>s.choose('asr',true),/CONSENT_REQUIRED/)
  s.revoke()
  assert.equal(fresh().selected('ask'),false)
  assert.equal(fresh().wallet.remaining,initial.paidMillicredits)
  assert.equal(host.state.registrations,1)
})

test('store build keeps the account but never falls back to external payment', async () => {
  const {account:s,helpers:h,host} = fixture()
  await ready(s)
  assert.ok(s.store.miniProgram && s.store.redeem)
  assert.equal(s.store.plans.length,1)
  assert.equal(s.store.plans[0].price,'')
  const events = []
  const billing = {
    async offers(ids) { return [{productId: ids[0], price:'local price'}] },
    async purchase(id) { events.push(id); throw Error('cancelled') },
    async reconcile() { events.push('reconcile') }
  }
  const checkout = new h.Checkout(h.Distribution.AppGallery,billing)
  const app = new h.OfficialAccount(host.ctx,checkout)
  const view = await app.storeView()
  assert.equal(view.bind,true)
  assert.equal(view.native,true)
  assert.equal(view.plans.length,1)
  assert.equal(view.plans[0].price,'local price')
  assert.ok(!view.web && !view.miniProgram && !view.redeem)
  await assert.rejects(app.toolbox(true),/FEATURE_DISABLED/)
  await assert.rejects(app.credit('ignored'),/FEATURE_DISABLED/)
  await assert.rejects(app.buyProduct('unknown'),/FEATURE_DISABLED/)
  await assert.rejects(app.buyProduct('p1'),/cancelled/)
  await app.reconcile()
  assert.deepEqual(events,['p1','reconcile'])
  assert.equal(app.wallet.remaining,s.wallet.remaining)
  assert.equal(app.wallet.supportId,s.wallet.supportId)
  assert.equal(host.state.registrations,1)
  assert.ok(host.requests.every(r=>!r.path.match(/bind|store\/code|redeem/)))
  billing.offers = async () => { throw Error('offline') }
  await assert.rejects(app.storeView(),/offline/)
  await assert.rejects(app.buyProduct('p1'),/FEATURE_DISABLED/)
  const unsupported = new h.Checkout(h.Distribution.AppGallery)
  const blank = await unsupported.view(app.wallet,catalog)
  assert.ok(!blank.native && !blank.redeem && !blank.miniProgram && !blank.web)
})

test('direct catalog honors web targets, ignores unsupported routes and never opens an arbitrary app', async () => {
  const {helpers:h} = fixture()
  const direct = new h.Checkout()
  const wallet = h.readWallet(JSON.stringify(initial))
  const route = (target,url) => direct.view(wallet,{...catalog,storefront:{purchase:{target,url}}})
  assert.equal((await route('web','https://store.example.invalid/')).web,'https://store.example.invalid/')
  for (const url of ['http://invalid/','data:text/','https://fake@example.net','app://link','https://x\\@y','https://x\n']) {
    assert.equal((await route('web',url)).web,'')
  }
  assert.equal((await route('unknown')).miniProgram,false)
  assert.equal((await direct.view(h.blankWallet(),catalog)).miniProgram,false)
})

test('linking stores only the pending id and expiration, then accepts the other wallet even with lower revision', async () => {
  const bindId = 'x'.repeat(30)
  const image = {mime:'image/jpeg',imageBase64:Buffer.from('ffd8ff0000000000ffd9','hex').toString('base64')}
  let moved = false
  const {account:s,host,fresh} = fixture(req=>{
    if (req.path === '/v1/bind/start') {
      assert.equal(JSON.parse(req.data).intent,'buy')
      return {body:{...image,bindId,checkCode:'0123',expiresAt:Date.now()+60000}}
    }
    if (req.path === '/v1/bind/status') return {body:moved ? {status:'bound',maskedOpenid:'o***a'} : {status:'cancelled'}}
    if (req.path.endsWith('bindId='+bindId)) return {body:{status:moved?'bound':'pending'}}
    if (req.path === '/v1/wallet' && moved) return {body:{...initial,revision:1,supportId:'TS-T123-4568'}}
    if (req.path === '/v1/store/code') return {body:image}
  })
  await ready(s)
  const oldVersion = s.version
  s.choose('digest',true)
  const r = await s.toolbox(true)
  assert.equal(r.check,'0123')
  assert.equal((await s.resumeBinding()).status,'pending')
  const persisted = [...host.records.values()].join('')
  assert.ok(!persisted.includes('checkCode') && !persisted.includes(image.imageBase64))
  const later = fresh()
  assert.equal(later.pending,true)
  moved = true
  assert.equal((await later.resumeBinding()).status,'bound')
  assert.equal(later.wallet.revision,1)
  assert.equal(later.selected('digest'),false)
  assert.equal(later.pending,false)
  later.settle(JSON.stringify({taoecho_credit_charge:{entitlements:{...initial,revision:33}}}),oldVersion)
  assert.equal(later.wallet.revision,1)
  await later.storeView()
  assert.ok((await later.toolbox(true)).store)
  assert.equal(host.requests.filter(r=>r.path==='/v1/bind/start').length,1)
})

test('transferring with an Android file resumes after a lost response, without saving the code as plain text', async () => {
  const entered = 'ABCDE-FGHJK-MNPQR-STVWX'
  const next = 'FGHJKMNPQRSTVWXABCDE'
  let n = 0
  const setup = fixture(req => {
    if (req.path === '/v1/recovery/restore') {
      assert.equal(JSON.parse(req.data).code,entered.replaceAll('-',''))
      if (++n === 1) throw Error('offline')
      return {body:{code:next,wallet:{...initial,hasRecoveryCode:true}}}
    }
  })
  const {account:s,helpers:h,host,fresh} = setup
  await ready(s)
  const text = '涛声恢复码\n' + entered + '\n\n请单独保存。'
  assert.equal(h.groupedCode(h.recoveryCode(text)),entered)
  assert.equal(h.recoveryCode(text+'\n'+next),'')
  await assert.rejects(s.recoveryCode(text))
  const later = fresh()
  assert.equal(later.recovery.canRetry(),true)
  assert.equal((await later.recoveryCode(undefined,true)).code,next)
  assert.equal(later.recovery.canRetry(),false)
  assert.equal(fresh().recovery.view(initial.supportId),next)
  assert.equal(setup.vault.size,1)
  assert.equal(later.recovery.canView('TS-ASDF-ABCD'),false)
  assert.ok([...host.records.values()].every(raw=>!raw.includes(next)&&!raw.includes(entered.replaceAll('-',''))))
})

test('new receipts survive stale wallet responses, consent changes, and daily activity aggregation', () => {
  const {helpers:h} = fixture()
  const w = h.readWallet(JSON.stringify(initial))
  const later = h.settledWallet('data: '+JSON.stringify({taoecho_credit_charge:{entitlements:{
    revision:8, trialTokensRemaining:0, paidTokensRemaining:2900, allowanceUnit:'millicredit'
  }}}), w)
  assert.equal(later.remaining,2900)
  assert.equal(h.readWallet(JSON.stringify(initial),later),later)
  assert.equal(h.amount(later.remaining),'2.9')
  assert.ok(later.features.includes('miniProgramStore'))
  const usage=h.parseUsage(JSON.stringify({days:[{date:'2026-01-05',byFeature:{review:1,asr:3,ask:2,todo:4}}]}))[0]
  assert.equal(usage.total,10)
  assert.equal(usage.digest,5)
  assert.throws(()=>h.parseLedger('{"next":"2026-01-02","days":[]}'),/INVALID_REPLY/)
})

test('foreground is opt-in, reads the shared balance once, and treats a higher revision alone as no new points', async () => {
  let server = { ...initial }
  const {account,host,fresh} = fixture(req => req.path === '/v1/wallet' ? { body: server } : undefined)
  await account.foreground()
  assert.equal(host.requests.length,0)
  await ready(account)
  const next = fresh()
  const before = host.requests.length
  server = { ...initial, revision: 8 }
  await Promise.all([next.foreground(),next.foreground(),next.foreground()])
  assert.equal(host.requests.length,before+1)
  assert.equal(host.requests.at(-1).path,'/v1/wallet')
  assert.equal(next.wallet.remaining,initial.paidMillicredits)
  server = { ...initial, revision: 9, paidMillicredits: 4100 }
  await next.foreground()
  assert.equal(next.wallet.paid,4100)
  server = { ...initial, revision: 8 }
  await next.foreground()
  assert.equal(next.wallet.paid,4100)
  next.revoke()
  const count = host.requests.length
  await next.foreground()
  assert.equal(host.requests.length,count)
  assert.equal(host.state.registrations,1)
})

test('a pending first link survives process death and keeps choices for the same wallet only', async () => {
  const bindId = 'y'.repeat(30)
  let removed = false
  const { account, fresh, host } = fixture(req => {
    if (req.path === '/v1/bind/status') return {body:{status:'cancelled'}}
    if (req.path === '/v1/bind/start') return {body:{
      mime:'image/png', imageBase64:Buffer.from('89504e470d0a1a0a','hex').toString('base64'),
      checkCode:'0145', bindId, expiresAt:Date.now()+60000
    }}
    if (req.path.endsWith('bindId='+bindId)) return {body:{status:'bound',deviceCount:2}}
    if (req.path === '/v1/wallet' && removed) return {status:403, body:{error:{code:'DEVICE_REMOVED'}}}
  })
  await ready(account)
  account.choose('ask',true)
  await account.toolbox(true)
  const next=fresh()
  const before=host.requests.length
  await next.foreground()
  assert.deepEqual(host.requests.slice(before).map(r=>r.path),['/v1/bind/status?bindId='+bindId,'/v1/wallet'])
  assert.ok(!next.pending && next.selected('ask') && !next.needsReview)
  removed=true
  await assert.rejects(next.foreground(),/DEVICE_REMOVED/)
  assert.ok(next.removed && !next.selected('ask') && next.paused('ask'))
  assert.equal(next.wallet.revision,-1)
  const count=host.requests.length
  await next.foreground()
  assert.equal(count,host.requests.length)
})

test('revoking consent mid-refresh discards the reply and never restarts the old identity', async () => {
  const started=Promise.withResolvers()
  const resume=Promise.withResolvers()
  let block=false
  const {account:s,host}=fixture(async req=>{
    if (block && req.path==='/v1/wallet') {
      started.resolve()
      await resume.promise
      return {body:{...initial,revision:9,paidMillicredits:6000}}
    }
  })
  await ready(s)
  block=true
  const refreshing=s.foreground()
  await started.promise
  s.revoke()
  resume.resolve()
  await refreshing
  assert.equal(s.wallet.revision,initial.revision)
  assert.equal(s.accepted,false)
  assert.equal(host.state.registrations,1)
})
