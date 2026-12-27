import assert from 'node:assert/strict'
import { test } from 'node:test'
import { createCipheriv, createDecipheriv, createECDH, hkdfSync, randomBytes } from 'node:crypto'
import { device, transport, driver, MockLink, sink } from './card_host.mjs'

// 设备端和鸿蒙平台接口各用临时密钥。仅检查自有会话的互通性。
const cf={
  CryptoMode:{DECRYPT_MODE:1},
  createAsyKeyGenerator:()=>({
    generateKeyPairSync(){
      const e=createECDH('prime256v1'), point=e.generateKeys()
      return {pubKey:{getEncoded:()=>({data:new Uint8Array(point)})},priKey:{e,clearMem(){}}}
    },
    convertKeySync:publicKey=>({pubKey:publicKey})
  }),
  createKeyAgreement:()=>({generateSecretSync:(priv,pub)=>({data:new Uint8Array(priv.e.computeSecret(pub.data))})}),
  createKdf:()=>({generateSecretSync:p=>({data:new Uint8Array(hkdfSync('sha256',p.key,p.salt,p.info,p.keySize))})}),
  createSymKeyGenerator:()=>({convertKeySync:blob=>({data:Buffer.from(blob.data),clearMem(){this.data.fill(0)}})}),
  createCipher:()=>({
    initSync(mode,key,params){this.ctr=createDecipheriv('aes-256-ctr',key.data,params.iv.data)},
    doFinalSync(blob){return {data:new Uint8Array(Buffer.concat([this.ctr.update(blob.data),this.ctr.final()]))}}
  })
}
const protocol=device('BeanProtocol','BEAN_WRITE BEAN_NOTIFY beanFrame beanRequest beanInfo beanState beanPower beanPage BeanParser BeanCursor validOpus20',transport)
const {BeanSession}=device('BeanSession','BeanSession',{...transport,cryptoFramework:cf})
const {BeanDriver}=device('BeanDriver','BeanDriver',{...protocol,...driver,...transport,BeanSession})

class Bean extends MockLink {
  serial='testdevice'
  file=1760111100
  count=4
  requests=[]
  recording=false
  async write(uuid,bytes,response){
    assert.equal(uuid,protocol.BEAN_WRITE)
    assert.equal(response,true)
    assert.equal(bytes[0],8)
    const cmd=bytes[5]*256+bytes[6]
    this.requests.push(cmd)
    const request=Buffer.from(bytes.subarray(9,-1))
    if(cmd===0x101){
      const p=Buffer.alloc(51)
      p[1]=5; p[38]=60; p[50]=this.recording?1:0
      p.write('04.92',3)
      p.write(this.serial,8)
      this.reply(cmd,p)
    }else if(cmd===0x2e01){
      const self=createECDH('prime256v1')
      const pub=self.generateKeys()
      const secret=self.computeSecret(request)
      this.key=Buffer.from(hkdfSync('sha256',secret,Buffer.from([1,2,3]),Buffer.from([1,2,3]),32))
      this.reply(cmd,Buffer.concat([pub,secret]))
    }else if(cmd===0x1b0e){
      const p=Buffer.alloc(22)
      p.writeUInt16LE(1,0);p.writeUInt32LE(this.file,2);p.writeUInt32LE(this.count*20,10)
      this.reply(cmd,p)
    }else if(cmd===0x1a07){
      assert.equal(request.readUInt32LE(4),this.file)
      assert.equal(request[8],0)
      const pos=request.readUInt32LE(0)/166
      this.first=pos
      const header=Buffer.alloc(87)
      header.writeUInt32LE(this.file,0);header.writeUInt32LE(this.count*166,4)
      const content=randomBytes(32),iv=randomBytes(16),nonce=randomBytes(12)
      nonce.copy(header,8);iv.copy(header,70)
      const protect=createCipheriv('aes-256-ctr',this.key,iv)
      protect.update(Buffer.concat([Buffer.from('soundcored3200'),content])).copy(header,24)
      this.reply(cmd,header)
      for(let i=pos;i<this.count;i++){
        const counter=Buffer.alloc(16)
        nonce.copy(counter)
        counter.writeUInt32BE(i*10,12)
        const audio=Buffer.alloc(160,i)
        audio[0]=0xf8
        const frame=Buffer.alloc(166)
        frame.writeUInt32LE(i,0)
        createCipheriv('aes-256-ctr',content,counter).update(audio).copy(frame,5)
        this.reply(0x1a08,frame)
        if(i===pos) this.reply(0x1a08,frame)
      }
    }else assert.fail('not a read request')
  }
  reply(command,payload){
    const out=Buffer.alloc(10+payload.length)
    out[0]=9;out[1]=255;out[4]=1;out.writeUInt16BE(command,5)
    out.writeUInt16LE(out.length,7);payload.copy(out,9)
    out[out.length-1]=out.reduce((s,b)=>s+b,0)&255
    const fn=this.handlers.get(protocol.BEAN_NOTIFY)
    fn(new Uint8Array(out.subarray(0,8)))
    fn(new Uint8Array(out.subarray(8)))
  }
}

test('D3200 按序列号确认已配对的设备，断点前一包和重发包均不重复落盘',async()=>{
  const link=new Bean()
  const device=new BeanDriver(link,link.serial)
  await device.open()
  assert.equal(device.status.percent,60)
  const [file]=await device.files()
  const initial=Buffer.alloc(320,7)
  const resume=sink(initial)
  await device.pull(file,resume)
  assert.equal(link.first,1)
  assert.equal(resume.offset,640)
  const result=Buffer.concat(resume.data)
  assert.deepEqual(result.subarray(0,320),initial)
  assert.equal(result[320],0xf8)
  assert.equal(result[321],2)
  assert.equal(result[481],3)
  assert.ok(!link.requests.includes(0x1882))
  link.recording=true
  await assert.rejects(device.pull(file,sink()),/writing/)
  link.serial='otherunit'
  await assert.rejects(device.refresh(),/identity/)
  await device.close()
})

test('录音豆拒绝错误包长、跳号和异常目录，未核对身份不发会话命令',async()=>{
  assert.throws(()=>new protocol.BeanCursor(157,166),/gap/)
  const c=new protocol.BeanCursor(0,332)
  assert.throws(()=>c.accept(1,Buffer.alloc(160)),/gap/)
  assert.throws(()=>c.accept(0,Buffer.alloc(160)),/frame/)
  assert.throws(()=>protocol.beanPage(new Uint8Array([11,0]),Date.now()),/frame/)
  const link=new Bean()
  await assert.rejects(new BeanDriver(link,'different').open(),/identity/)
  assert.deepEqual(link.requests,[0x101])
})
