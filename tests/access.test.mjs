import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { Access, AccessPolicy, Feature: F, GrantKind: K } = arkts('core/access/Access',
  ['Access', 'AccessPolicy', 'Feature', 'GrantKind'])
const { Distribution } = arkts('core/modules/StoreBilling', ['Distribution'])
const { UnlockStore } = arkts('core/access/UnlockStore', ['UnlockStore'], { Distribution })
const restricted = () => new AccessPolicy(Object.values(F))
const grant = (kind, features = [], expiresAt = 0) => ({kind, features, expiresAt})
const source = grants => ({ restore: async subject => ({subject, grants}), offline: async subject => ({subject, grants}) })

test('shipping policy is open. Even a fully restricted fixture retains access to data and basic functions', () => {
  for (const f of Object.values(F)) assert.equal(Access.canUse(f), true)
  const policy = restricted()
  for (const f of [F.Record,F.Transcribe,F.Accelerate,F.History,F.Export,F.Restore,F.Backup]) {
    assert.equal(policy.canUse(f), true)
  }
  for (const f of [F.Voiceprint,F.Sleep,F.Environment,F.CustomModel,F.Skills,F.AutoPush,F.Recorder,F.CloudSchedule]) {
    assert.equal(policy.canUse(f), false)
  }
})

test('single unlock, trials, gifts and subscriptions are scoped, expiry is exclusive', async () => {
  const policy = restricted()
  const grants = [grant(K.Single,[F.Voiceprint]), grant(K.Trial,[F.Sleep],1000),
    grant(K.Gift,[F.Environment]), grant(K.Subscription,[F.Skills],1100),
    grant(K.Trial,[F.Recorder]), grant(K.Single,[F.AutoPush,F.CloudSchedule]), grant('unknown',[F.CustomModel])]
  await policy.refresh('a', source(grants))
  grants[0].features[0] = F.AutoPush
  assert.ok(policy.canUse(F.Voiceprint))
  assert.ok(policy.canUse(F.Sleep,999))
  assert.ok(!policy.canUse(F.Sleep,1000))
  assert.ok(policy.canUse(F.Skills,1000))
  assert.ok(!policy.canUse(F.Skills,1100))
  assert.ok(policy.canUse(F.Environment))
  for (const f of [F.AutoPush,F.CloudSchedule,F.Recorder,F.CustomModel]) assert.ok(!policy.canUse(f))
})

test('offline ownership survives network errors but not verified refund or account switch', async () => {
  const policy = restricted()
  const cached = source([grant(K.Lifetime)])
  const failed = {restore: async () => {throw Error('offline')}}
  assert.ok(await policy.refresh('a', cached, true))
  assert.ok(!await policy.refresh('a', failed))
  assert.ok(policy.canUse(F.Skills))
  assert.ok(await policy.refresh('a', source([])))
  assert.ok(!policy.canUse(F.Skills))
  await policy.refresh('a', cached)
  assert.ok(!await policy.refresh('b', failed))
  assert.ok(!policy.canUse(F.Skills))
  assert.ok(!await policy.refresh('b',{restore: () => cached.restore('a')}))
  assert.ok(!policy.canUse(F.Skills))
})

test('late restore cannot reapply old account or stale purchase', async () => {
  const policy = restricted()
  let finish
  const pending = policy.refresh('a', {restore: () => new Promise(resolve => {finish = resolve})})
  await policy.refresh('b',source([]))
  finish({subject:'a', grants:[grant(K.Lifetime)]})
  assert.ok(!await pending)
  assert.ok(!policy.canUse(F.Skills))
})

test('store admits only offered products, no rights from payment alone, restore and sign-out', async () => {
  const policy = restricted()
  const calls = [], grants = []
  const billing = {
    offers: async () => [{productId:'lifetime',price:'1'}, {productId:'credits',price:'2'}],
    purchase: async id => calls.push(id), reconcile: async () => calls.push('sync')
  }
  const store = new UnlockStore(policy,'a',source(grants),Distribution.AppGallery,['lifetime'],billing)
  assert.ok(!await store.purchase('lifetime'))
  assert.equal((await store.offers()).length,1)
  assert.ok(!await store.purchase('credits'))
  const first = store.purchase('lifetime')
  assert.ok(!await store.purchase('lifetime'))
  await first
  assert.ok(!policy.canUse(F.Recorder))
  grants.push(grant(K.Lifetime))
  assert.ok(await store.restore())
  assert.ok(policy.canUse(F.Recorder))
  store.close()
  assert.ok(!policy.canUse(F.Recorder))
  assert.ok(!await store.restore())
  const direct = new UnlockStore(policy,'a',source(grants),Distribution.Direct,['lifetime'],billing)
  assert.equal((await direct.offers()).length,0)
  assert.equal(await direct.purchase('lifetime'),false)
  assert.deepEqual(calls,['lifetime','sync'])
})

test('scheduled push and cloud backup are skipped without suppressing local backup or review', async () => {
  const calls = []
  const { Sched } = arkts('core/Sched',['Sched'],{
    Access:restricted(), ...arkts('core/WallClock',['futureTime','localSlot']), AppFlags:{autoBackup:true,cloudBackup:true,autoPush:true,autoBackupAt:1,lastBackupAt:0},
    Settings:{clockMin:()=>1,saveLastBackupAt(){}}, Backup:{run:async (_,cloud)=>{calls.push(cloud);return {ok:true}}},
    DayDiary:{syncCloud:async()=>calls.push('cloud')}, ReviewDelivery:{run:async()=>{calls.push('review')}},
    SkillEngine:{runDue:async()=>{}}, hilog:{info(){},warn(){},error(){}}
  })
  Sched.pushDue = async () => calls.push('push')
  await Sched.daily({},Date.now(),true)
  assert.deepEqual(calls,[false,'review'])
})

test('no request or sample processing when restricted', async () => {
  const policy = restricted()
  for (const name of ['CloudAsr','DoubaoAsr']) {
    const engine = arkts('core/'+name,[name],{Access:policy,AppFlags:{}})[name]
    const result = await engine.transcribe('test','test')
    assert.equal(result.unsent,true)
  }
  const { Voiceprint } = arkts('core/Voiceprint',['Voiceprint'],{Access:policy})
  Voiceprint.ready = true
  assert.equal(Voiceprint.embed(new Float32Array(64)).length,0)
})

test('lockout stops new background work before driver or model initialization', async () => {
  const Access = restricted()
  const { EnvSound } = arkts('core/EnvSound',['EnvSound'],{Access,EnvSoundRules:{defaultSettings:()=>({})}})
  assert.equal(await EnvSound.ensureModel({}),false)
  const { SkillEngine } = arkts('core/SkillEngine',['SkillEngine'],{Access})
  assert.equal(await SkillEngine.runDue({}),0)
  assert.equal(await SkillEngine.runAfterDigest({}),0)
  const { RecorderHub } = arkts('core/devices/RecorderHub',['RecorderHub'],{Access})
  const hub = Object.create(RecorderHub.prototype)
  let calls = 0
  await hub.perform('auto', async () => {calls++})
  assert.equal(calls,0)
  const { SleepTracker } = arkts('core/SleepTracker',['SleepTracker'],{Access})
  assert.equal(await SleepTracker.prototype.start({},()=>{}),false)
})

test('closing a store session during purchase cannot populate the next account', async () => {
  const policy = restricted()
  let finish
  const billing = {
    offers: async () => [{productId:'pro',price:'1'}],
    purchase: () => new Promise(resolve=>{finish = resolve})
  }
  const store = new UnlockStore(policy,'a',source([grant(K.Lifetime)]),Distribution.AppGallery,['pro'],billing)
  await store.offers()
  const pending = store.purchase('pro')
  store.close()
  await policy.refresh('b',source([grant(K.Single,[F.Recorder])]))
  finish()
  assert.ok(!await pending)
  assert.ok(policy.canUse(F.Recorder))
  assert.ok(!policy.canUse(F.Sleep))
})
