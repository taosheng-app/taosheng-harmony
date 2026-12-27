// Used by scripts/test_backup_host.sh with a local Android checkout.
import {test} from 'node:test'
import {execFileSync} from 'node:child_process'
import {createRequire} from 'node:module'
import {crypt,testKeys} from '../link_host.mjs'

const zip=createRequire(import.meta.url)(process.env.TAO_ZIP)
test('Android LinkKeys and the Android receiver read a weekly Harmony pack and its update index',async()=>{
  const fixture='景色 · 音乐会 🌏\n'.repeat(20000)
  const archive=await zip.documentZip(['days/2026-12-16.md','manifest.json','stats.json'],[
    fixture,'{"kind":"digest","v":1}','{"days":[]}'])
  const result=crypt.sealDocument(testKeys,'digest','2026-12-14',new Uint8Array(archive))
  const index=crypt.sealIndex(testKeys,JSON.stringify({v:1,packs:[{id:result.id,bytes:result.bytes.length}]}))
  execFileSync(process.env.JAVA_HOME+'/bin/java',['-cp',process.env.INTEROP_CLASSPATH,'app.resound.link.LinkReaderKt',
    result.id,String(index.length)],{input:Buffer.concat([index,result.bytes]),stdio:['pipe','pipe','inherit']})
})
