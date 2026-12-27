import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createHmac,randomBytes,randomUUID } from 'node:crypto'
import { crc32 } from 'node:zlib'
import { device, transport, driver, util, MockLink, sink } from './card_host.mjs'

const platform={
  ...util,generateRandomUUID:randomUUID
}
const cryptoFramework={
  createSymKeyGenerator:()=>({convertKeySync:blob=>({data:blob.data.slice(),clearMem(){this.data.fill(0)}})}),
  createMac:()=>({
    initSync(secret){ this.h=createHmac('sha256',secret.data) },
    updateSync(blob){this.h.update(blob.data)},doFinalSync(){return {data:this.h.digest()}}
  })
}
const tag=device('TagProtocol','TagOffer TAG_CONTROL TAG_NOTICE tagKey tagProof tagData tagTimeline',{...transport,cryptoFramework})
const {TagDriver}=device('TagDriver','TagDriver',{...driver,...transport,...tag,util:platform})

class Band extends MockLink {
  key=randomBytes(16)
  verified=false
  data=Buffer.alloc(10240,37)
  bound=false
  done=0
  id=''
  retries=0
  file='micband.opus'
  say(message){this.handlers.get(tag.TAG_NOTICE)(Buffer.from(JSON.stringify(message)))}
  chunk(offset, end){
    const piece=this.data.slice(offset,end)
    const packet=Buffer.alloc(15+piece.length)
    packet.write('MBF1'); packet[4]=2
    packet.writeUInt32LE(offset,9); packet.writeUInt16LE(piece.length,13)
    piece.copy(packet,15);this.handlers.get(tag.TAG_NOTICE)(packet)
  }
  async write(uuid,data,response) {
    assert.equal(uuid,tag.TAG_CONTROL)
    assert.equal(response,true)
    const text=Buffer.from(data).toString(), msg=JSON.parse(text)
    const id=msg.request_id
    switch(msg.type){
      case 'status_request':
        this.say({type:'device_features',caps:['sync_now','button_pair']})
        this.say({type:'device_status',battery_available:this.verified,battery_percent:53})
        break
      case 'auth_begin':
        this.nonce=randomBytes(16)
        this.say(this.bound?{type:'auth_challenge',nonce:this.nonce.toString('hex')}:{type:'auth_result',status:'open'})
        break
      case 'pair_begin':
        assert.equal(this.bound,false)
        assert.equal(msg.method,'button_confirm')
        this.say({type:'pair_ready',request_id:id})
        this.bound=true
        this.say({type:'pair_result',request_id:id,status:'ok',token:this.key.toString('hex')})
        break
      case 'auth':
        this.verified=createHmac('sha256',this.key).update(this.nonce).digest('hex')===msg.mac
        this.say({type:'auth_result',status:this.verified?'ok':'fail'})
        break
      case 'skip_reset':this.say({type:'skip_result',status:'ok',request_id:id});break
      case 'time_sync':assert.equal(this.verified,true);break
      case 'sync_now':
        assert.equal(this.verified,true)
        assert.equal(msg.batch,true)
        this.id=id
        this.say({type:'sync_now_result',request_id:id,status:'ok'})
        this.say({type:'file_start',name:this.file,crc32:crc32(this.data),size:this.data.length,
          start_ts:1760111100000,duration_ms:8000,spans_parts:2})
        this.say({type:'file_spans',name:this.file,part:1,parts:2,s:'13000:5000'})
        this.say({type:'file_spans',name:this.file,part:0,parts:2,s:'1000:3000'})
        break
      default:
        assert.equal(msg.fileId,this.file)
        if(msg.status==='ready') {
          if(msg.offset===this.data.length) this.say({type:'file_end',name:this.file})
          else this.chunk(msg.offset+12,msg.offset+150)
        }else if(msg.status==='retry'){
          this.retries++
          for(let at=Math.max(0,msg.offset-40);at<this.data.length;at+=220) this.chunk(at,at+220)
        }else if(msg.status==='chunk' && msg.offset===this.data.length) this.say({type:'file_end',name:this.file})
        else if(msg.status==='done'){
          this.done++
          this.say({type:'sync_now_done',request_id:this.id,status:'ok'})
        }
    }
  }
}
function pairing(){
  return {allow:true,token:'',pressed:0,read(){return this.token},save(token){this.token=token},prompt(){this.pressed++}}
}

test('DayoTag 设备按键确认，乱序时间表恢复，断点重取，完整保存后单独确认',async()=>{
  const band=new Band(), vault=pairing()
  const tag=new TagDriver(band,vault)
  await tag.open()
  assert.equal(vault.pressed,1)
  assert.equal(tag.status.percent,53)
  const [file]=await tag.files()
  assert.deepEqual(JSON.parse(JSON.stringify(file.spans)),[{at:0,duration:3000},{at:12000,duration:5000}])
  const out=sink(band.data.slice(0,150))
  Object.defineProperty(out,'checksum',{get:()=>crc32(Buffer.concat(out.data))})
  await tag.pull(file,out)
  assert.equal(band.retries,1)
  assert.deepEqual(Buffer.concat(out.data),band.data)
  assert.equal(band.done,0)
  await tag.accept(file)
  assert.equal(band.done,1)
  assert.equal((await tag.files()).length,0)
  await assert.rejects(tag.accept(file))
  await tag.close()
})

test('DayoTag 校验不符或绑定另一设备时不发送收妥指令',async()=>{
  const band=new Band(), vault=pairing()
  const tag=new TagDriver(band,vault)
  await tag.open()
  const [file]=await tag.files()
  const out=sink()
  out.checksum=file.checksum+1
  await assert.rejects(tag.pull(file,out),/checksum/)
  await assert.rejects(tag.accept(file),/unconfirmed/)
  assert.equal(band.done,0)
  await tag.close()
  const next=new Band()
  next.bound=true
  await assert.rejects(new TagDriver(next,vault).open(),/owner/)
  assert.equal(vault.pressed,1)
  const cold=new Band()
  await assert.rejects(new TagDriver(cold,{...vault,allow:false}).open(),/pair/)
  assert.equal(cold.bound,false)
})
