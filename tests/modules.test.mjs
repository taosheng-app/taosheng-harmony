import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'
import { accountHost, serviceHost } from './official_host.mjs'

const { ModuleSet, Modules, Part: P } = arkts('core/modules/Modules', ['ModuleSet', 'Modules', 'Part'])
const disabled = e => e.code === 'FEATURE_DISABLED'
const wallet = { features: ['miniProgramStore'] }
const catalog = { products: [{id:'sample'}], payments:['redeem'] }

test('默认构建保留所有模块，关闭账号服务不影响独立反馈或本机功能', () => {
  for (const part of Object.values(P)) assert.ok(Modules.has(part))
  const off = new ModuleSet([P.Official])
  for (const part of [P.Speech,P.Digest,P.Ask,P.Purchases,P.MiniPurchase,P.WeChat,P.Agent]) {
    assert.equal(off.has(part), false)
  }
  assert.ok(off.request('/v1/feedback/messages'))
  assert.ok(off.has(P.Npu))
  assert.equal(off.route('pages/AgentLinkPage'), false)
  assert.equal(new ModuleSet([P.Feedback]).request('/v1/feedback'), false)
})

test('停用后不发起服务发现、账号请求或前台同步', async () => {
  const host = serviceHost({modules:new ModuleSet([P.Official])})
  await accountHost(host).account.foreground()
  await assert.rejects(host.api.readPublic('/v1/catalog'), disabled)
  await assert.rejects(host.api.request({path:'/v1/wallet',allowRegistration:true}), disabled)
  assert.equal(host.requests.length, 0)
})

test('关闭购买仍可绑定，过期入口和补单都不能触发支付', async () => {
  const modules = new ModuleSet([P.Purchases])
  const {helpers:h} = accountHost(serviceHost({modules}))
  const direct = new h.Checkout()
  const view = await direct.view(wallet,catalog)
  assert.ok(view.bind)
  assert.ok(!view.redeem && !view.miniProgram && !view.web && !view.native)
  assert.throws(() => direct.external({miniProgram:true},'miniProgram'), disabled)
  const native = new h.Checkout(h.Distribution.AppGallery, {
    offers:assert.fail, purchase:assert.fail, reconcile:assert.fail
  })
  await native.view(wallet,catalog)
  await native.reconcile()
  await assert.rejects(native.purchase('sample'),disabled)
  assert.ok(modules.request('/v1/wallet'))
  assert.equal(modules.request('/v1/redeem'),false)
})

test('独立下架小程序购买，保留绑定和兑换', async () => {
  const modules = new ModuleSet([P.MiniPurchase])
  const {helpers:h} = accountHost(serviceHost({modules}))
  const view = await new h.Checkout().view(wallet,catalog)
  assert.ok(view.bind && view.redeem && !view.miniProgram)
  assert.equal(modules.request('/v1/store/code?test'),false)
})

test('已选整理暂停，转写跟随默认回本机，显式选择不可用来源失败', () => {
  const modules = new ModuleSet([P.Digest,P.Speech])
  const {account} = accountHost(serviceHost({modules}))
  account.state.purposes = ['digest']
  assert.equal(account.selected('digest'),false)
  assert.ok(account.paused('digest'))
  assert.throws(() => account.choose('digest',true),disabled)
  const {AsrRouter} = arkts('core/AsrRouter',['AsrRouter'],{Modules:modules,AppFlags:{asrSource:'official'}})
  assert.equal(AsrRouter.resolve(),'local')
  assert.equal(AsrRouter.resolve('official'),'')
})

test('共享页面按子项过滤，功能授权不能重新打开版本已移除的能力', () => {
  const deps = {Modules:new ModuleSet([P.Official,P.Models,P.BackupCloud,P.Push])}
  const {searchSettings} = arkts('core/SettingsSearch',['searchSettings'],deps)
  for (const q of ['官方服务','WebDAV','云端转写密钥']) assert.equal(searchSettings(q).length,0)
  assert.ok(searchSettings('备份恢复').length)
  const {Access,Feature} = arkts('core/access/Access',['Access','Feature'],deps)
  for (const key of [Feature.AutoPush,Feature.CloudSchedule,Feature.CustomModel]) assert.equal(Access.canUse(key),false)
  assert.ok(Access.canUse(Feature.Backup))
})
