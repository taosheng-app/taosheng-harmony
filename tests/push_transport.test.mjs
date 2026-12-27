import { test } from 'node:test'
import assert from 'node:assert/strict'
import * as crypto from 'node:crypto'
import { messageHost } from './push_host.mjs'

const msg={type:'test',date:'2026-03-01',title:'合成 样本 + 🙂',markdown:'**测试** & <a>',path:'',at:1772323200456}
const {runtime:r}=messageHost(crypto)
const call=(kind,values,format='Markdown',message=msg)=>r.messageRequest({channel:{kind,format},values},message,msg.at)
const json=req=>JSON.parse(req.body)
const hook='https://example.invalid/send'
const signature=(key,msg,format='base64')=>crypto.createHmac('sha256',key).update(msg).digest(format)
const signSecret='local fixture'
const stamp=Math.floor(msg.at/1000)

test('Webhook preserves the exact bytes, header names and Android form title encoding',()=>{
  for(const format of ['Markdown','Json','Text']){
    const req=call('Webhook',{url:hook,headers:'X-Test: ok',signSecret},format)
    assert.equal(req.headers['X-Test'],'ok')
    assert.equal(req.headers['X-Resound-Type'],'test')
    assert.equal(req.headers['X-Resound-Title'],new URLSearchParams({x:msg.title}).toString().slice(2))
    assert.equal(req.headers['X-Resound-Signature'],'sha256='+signature(signSecret,stamp+'.'+req.body,'hex'))
    if(format==='Json') assert.equal(json(req).app,'resound')
    if(format==='Text') assert.ok(!String(req.body).includes('**'))
  }
})

test('Signed Feishu and DingTalk requests use each provider’s timestamp unit and byte order',()=>{
  const v={webhook:hook+'?access_token=fixture',signSecret}
  const feishu=json(call('Feishu',v))
  assert.equal(feishu.timestamp,String(stamp))
  assert.equal(feishu.sign,signature(stamp+'\n'+signSecret,''))
  assert.equal(feishu.card.elements[0].content,msg.markdown)
  const ding=call('DingTalk',v)
  const url=new URL(ding.url)
  assert.equal(url.searchParams.get('sign'),signature(signSecret,msg.at+'\n'+signSecret))
  assert.equal(url.searchParams.get('timestamp'),String(msg.at))
  assert.equal(json(ding).markdown.title,msg.title)
})

test('WeCom, ServerChan, PushPlus and Telegram use separate wire models',()=>{
  assert.equal(json(call('WeCom',{webhook:hook})).msgtype,'markdown')
  assert.throws(()=>call('WeCom',{webhook:hook},'Text',{...msg,markdown:'字'.repeat(1024)}),/size/)
  assert.equal(new URLSearchParams(String(call('ServerChan',{sendKey:'sample'}).body)).get('desp'),msg.markdown)
  assert.equal(json(call('PushPlus',{token:'sample',topic:'group'})).topic,'group')
  const tg={token:'fixture',chatId:'1'}
  assert.ok(json(call('Telegram',tg)).text.includes('&amp; &lt;a&gt;'))
  const doc=call('Telegram',tg,'Markdown',{...msg,type:'daily_memory',path:'test/file.md'})
  assert.match(doc.url,/sendDocument$/)
  assert.ok(String(doc.body).includes('filename="file.md"'))
  assert.ok(String(doc.body).includes(msg.markdown))
})

test('Application failures and missing codes cannot turn HTTP 200 into a delivery receipt',()=>{
  const results = {Feishu:{code:0},DingTalk:{errcode:0},WeCom:{errcode:0},ServerChan:{code:0},
    Telegram:{ok:true},PushPlus:{code:200}}
  for(const [kind,ok] of Object.entries(results)){
    assert.equal(r.accepted(kind,JSON.stringify(ok)),true)
    for(const failure of ['{}','null','invalid','{"code":400,"errcode":7,"ok":false}']) {
      assert.equal(r.accepted(kind,failure),false,kind)
    }
  }
  assert.equal(r.accepted('Webhook',''),true)
})
