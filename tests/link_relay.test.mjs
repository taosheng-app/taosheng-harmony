import assert from 'node:assert/strict'
import {test} from 'node:test'
import {crypt,wire,ticket,relayHost,utf8,hexDigest} from './link_host.mjs'

test('connect metadata rejects insecure URLs and unsafe paths',()=>{
  const accepted=ticket()
  assert.equal(accepted.access,'member')
  const inactive=ticket({access:'expired',ticket:null,expiresAt:0})
  assert.equal(inactive.ticket,'')
  for (const relay of ['http://t.invalid/relay','https://t.invalid/x?query=1','https://x@t.invalid/',
    'https://t.invalid/a/../z','https://t.invalid/#fragment','https://t.invalid/\n']) {
    assert.throws(()=>ticket({relay}),/link_invalid/)
  }
  assert.throws(()=>ticket({ticket:'bad\r\n'}),/link_invalid/)
  assert.throws(()=>wire.linkList('{"links":[{"id":"../"}]}'),/link_invalid/)
})

test('SSE events split inside UTF-8, CRLF, comments and cancellation',()=>{
  const events=[],id=crypt.linkId(), data={link:id,name:'顾问🌊'}
  const sse=new wire.LinkEvents((type,data)=>events.push([type,data]))
  const input=': connected\r\n\r\nevent: paired\r\ndata: '+JSON.stringify(data)+'\r\n\r\n:\n\n'+
    'event: job\ndata: '+JSON.stringify({job:'j',link:id,kind:'updates',pack:null,offset:0})+'\n\n'+
    'event: cancel\ndata: {"job":"j"}\n\n'
  for(const byte of utf8(input))sse.push(Uint8Array.of(byte))
  assert.equal(events[0][1].name,data.name)
  assert.deepEqual(events.map(e=>e[0]),['paired','job','cancel'])
  assert.equal(events[1][1].pack,'')
  assert.throws(()=>sse.push(utf8('event: job\ndata: {"job":"../"}\n\n')),/link_invalid/)
  assert.throws(()=>sse.push(utf8('x'.repeat(16385))),/link_invalid/)
})

function fixture(handler) {
  const calls=[]
  const {LinkRelay,LinkTransfer}=relayHost(()=>({
    destroy(){},
    async request(url,options){
      assert.equal(options.maxRedirects,0)
      assert.equal(options.usingCache,false)
      assert.equal(options.header.Authorization,'Bearer mock')
      calls.push({url,options})
      const data=await handler(url,options)
      return {responseCode:data?.status??200,result:JSON.stringify(data??{})}
    }
  }),{setTimeout:(fn)=>setTimeout(fn,0)})
  return {calls,relay:new LinkRelay(),transfer:new LinkTransfer()}
}

test('a lost registration response is reconciled before trying to register again',async()=>{
  const id=crypt.linkId(),code=crypt.makeCode()
  const {calls,relay}=fixture((url,opts)=>{
    if(opts.method==='POST') {
      assert.equal(JSON.parse(opts.extraData).pairHash,hexDigest(utf8(code)))
      assert(!opts.extraData.includes(code))
      throw Error('lost')
    }
    return { links: [{id,pairedAt:null}] }
  })
  await relay.register(ticket(),id,code)
  assert.deepEqual(calls.map(c=>c.options.method),['POST','GET'])
})

test('lost response, smaller retry and busy response preserve exactly one copy of each byte',async()=>{
  const bytes=Buffer.alloc(180000,71)
  let cursor=123, round=0
  const {relay,transfer}=fixture((_url,opts)=>{
    const at=Number(opts.header['X-Link-Offset'])
    assert.equal(opts.header['X-Link-Total'],String(bytes.length))
    round++
    if(round===2)return {status:429}
    if(at<cursor)return {received:cursor}
    assert.equal(at,cursor)
    cursor+=opts.extraData.byteLength
    if(round===1)throw Error('lost')
    return {received:cursor}
  })
  await relay.upload(ticket(),'job',{size:bytes.length,read:(a,n)=>Uint8Array.from(bytes.subarray(a,a+n)).buffer},
    cursor,transfer,()=>{})
  assert.equal(cursor,bytes.length)
  assert(round>=4)
})

test('failed final acknowledgment, cancellation and impossible receipt cannot mark a transfer done',async()=>{
  for(const variant of ['denied','cancel','skip']){
    const source={size:200000,read:(_a,n)=>new ArrayBuffer(n)}
    let step=0
    const {relay,transfer}=fixture((_url,options)=>{
      step++
      if(variant==='skip')return {received:source.size}
      if(variant==='denied'){
        if(step===1)throw Error('lost')
        return {status:401}
      }
      transfer.cancel()
      return {received:options.extraData.byteLength}
    })
    let done=false
    await assert.rejects(relay.upload(ticket(),'job',source,variant==='denied'?199999:0,transfer,
      (n,size)=>{done=n===size}),/link_(changed|http|invalid)/)
    assert.equal(done,false)
  }
})
