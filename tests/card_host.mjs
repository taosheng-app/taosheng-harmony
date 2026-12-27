import { arkts } from './arkts.mjs'

export const util = {
  TextEncoder: { create:()=>({encodeInto:s=>new TextEncoder().encode(s)}) },
  TextDecoder: { create:()=>({decodeToString:b=>new TextDecoder().decode(b)}) }
}
const timers = {setTimeout,clearTimeout,util}
export const device = (name, types, imports = {}) => arkts('core/devices/' + name, types.split(' '), { ...timers, ...imports })
export const discovery = device('Discovery','BEAN SONI TAG BEAN_SERVICE SONI_SERVICE TAG_SERVICE Discovery recognize RouteLookup sameRecorder')
export const transport = device('Transport','Mailbox bounded bytesJoin little leBytes')
export const driver = device('RecorderDriver','blankStatus')
export const sc = device('SoniProtocol','SONI_WRITE SONI_BUTTONS SONI_NOTIFY SC_FILES SC_AUDIO SC_CONTROL SC_KEY SoniParser scFrame scClock scStart scText scDownload scFinished scOpusMs scEntries scCrc',transport)
export const { SoniDriver } = device('SoniDriver','SoniDriver',{...transport,...sc,...driver})
export const sink = (initial = Buffer.alloc(0))=>({
  offset:initial.length,cancelled:false,data:[initial],
  write(b){this.offset+=b.length;this.data.push(Buffer.from(b))}
})
export class MockLink {
  handlers=new Map()
  limit=512
  connected=true
  closeHandlers=[]
  onClose(fn){this.closeHandlers.push(fn)}
  async notify(id,fn){this.handlers.set(id,fn)}
  close(){this.connected=false;this.closeHandlers.splice(0).forEach(fn=>fn())}
}
export class SoniLink extends MockLink {
  seq=0
  state=2
  name='note20260110-132435'
  recording=''
  acks=[]
  commands=[]
  offsets=[]
  gap=true
  format='opus'
  file=Buffer.from(Array.from({length:8000},(_,i)=>i*11%251))
  constructor(format='opus'){
    super()
    this.format=format
    if(this.format==='wav') {
      this.file.write('RIFF',0)
      this.file.writeUInt32LE(this.file.length-8,4)
      this.file.write('WAVE',8)
    }
  }
  say(t,c,bytes=[],channel=sc.SONI_NOTIFY) {
    const msg=sc.scFrame(this.seq++,t,c,new Uint8Array(bytes))
    const fn=this.handlers.get(channel)
    fn(msg.subarray(0,5))
    fn(msg.subarray(5))
  }
  async write(uuid,bytes,response){
    if(bytes.length===7){this.acks.push(bytes[1]);return}
    if(uuid!==sc.SONI_WRITE||response) throw Error('write format')
    const key=bytes[6]+'/'+bytes[7]
    this.commands.push(key)
    switch(key){
      case '0/3': this.say(0,4,[82],sc.SONI_BUTTONS);break
      case '0/10': this.say(0,11,Buffer.from('1.0'));break
      case '0/1': this.say(0,2,[0,1,0,0,0,2,0,0]);break
      case '3/19': this.say(3,20,[this.state]);break
      case '3/23': this.say(3,24,Buffer.from(this.recording));break
      case '2/0': {
        const body=Buffer.alloc(32)
        body.writeUInt32BE(1,0);body.writeUInt32BE(4,4);body.writeUInt32BE(this.file.length,8)
        body.write(this.name,12)
        this.say(2,1,body);this.say(2,18);break
      }
      case '2/7': this.say(2,5,[2]);break
      case '2/2': {
        const name = Buffer.from(bytes.subarray(12)).toString().replace(/\0+$/,'')
        const start = transport.little(bytes,8,4)
        this.offsets.push(start)
        this.say(2,3)
        if(!name.endsWith('.'+this.format)) {this.say(2,5,[1]);break}
        for(let at=start;at<this.file.length;at+=400){
          if(this.gap && this.offsets.length===2 && at===4800) {this.seq++;continue}
          this.say(2,4,this.file.subarray(at,at+400))
        }
        this.say(2,5,[0])
        break
      }
      default: if(key!=='0/0') throw Error('unexpected: '+key)
    }
  }
}
