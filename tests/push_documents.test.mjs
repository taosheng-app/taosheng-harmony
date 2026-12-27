import { test } from 'node:test'
import assert from 'node:assert/strict'
import * as crypto from 'node:crypto'
import { documentHost } from './push_host.mjs'

const now=1788818012000
const daily=(content='Sample one')=>({title:'Sample',date:'2026-09-08',type:'daily_memory',
  markdown:'# Sample\n\n'+content,at:now,path:'days/2026-09-08.md'})

function mock(kind,values){
  const h=documentHost(crypto)
  const r=h.runtime
  const channel=r.newChannel(kind,'Test')
  const journal=new r.DocumentJournal(h.ctx,{channel,values})
  return {r,channel,journal,h}
}

test('Notion picks a unique data source and only edits the same page when the remote body still matches',async()=>{
  const values={token:'sample',databaseId:crypto.randomUUID()}
  const {r,journal}=mock('Notion',values)
  const id=crypto.randomUUID(), source=crypto.randomUUID(), alt=crypto.randomUUID()
  const db={data_sources:[{id:source},{id:alt}]}
  assert.throws(()=>r.selectDataSource(db,''),/source/)
  assert.equal(r.selectDataSource(db,alt),alt.replaceAll('-',''))
  let body='', writes=0, creates=0
  r.PushHttp.send=async req=>{
    const payload=req.body ? JSON.parse(req.body):null
    assert.equal(req.headers['Notion-Version'],'2026-12-01')
    if(req.url.includes('/databases/'))return {text:JSON.stringify({data_sources:[{id:source}]})}
    if(req.method==='POST'){
      creates++
      body=payload.markdown
      return {text:JSON.stringify({id})}
    }
    if(req.method==='PATCH'){
      const update=payload.update_content.content_updates[0]
      assert.equal(update.old_str,body)
      writes++
      body=update.new_str
      return {text:'{}'}
    }
    return {text:JSON.stringify({markdown:body,truncated:false,unknown_block_ids:[]})}
  }
  const notion=new r.NotionChannel(values,journal)
  await notion.send(daily())
  await notion.send(daily())
  await notion.send(daily('new content'))
  assert.equal(creates,1)
  assert.equal(writes,1)
  body='manual edits'
  await assert.rejects(notion.send(daily('another')),/conflict/)
  assert.equal(writes,1)
})

test('ima appends repeated items once and checks for a lost acknowledgment before retrying',async()=>{
  const values={folder:'sample',clientId:'sample',apiKey:'sample'}
  const {r,journal}=mock('Ima',values)
  let text='', sends=0, imports=0
  r.PushHttp.send=async req=>{
    const body=JSON.parse(req.body)
    const method=req.url.split('/').pop()
    const answer=data=>({text:JSON.stringify({code:0,data})})
    if(method==='list_notebook')return answer({is_end:true,note_folder_infos:[{folder:{basic_info:{folder_id:'one',name:'sample'}}}]})
    if(method==='import_doc'){
      assert.equal(body.folder_id,'one')
      imports++
      text=body.content
      return answer({note_id:'sample-doc'})
    }
    if(method==='get_doc_content')return answer({content:text})
    assert.equal(method,'append_doc')
    text+=body.content
    sends++
    throw Error('network')
  }
  const ima=new r.ImaChannel(values,journal)
  await ima.send(daily())
  const next=daily('Sample one\nSample one\nNew item')
  await assert.rejects(ima.send(next),/network/)
  await ima.send(next)
  await ima.send(next)
  assert.equal(imports,1)
  assert.equal(sends,1)
  assert.equal(text.match(/Sample one/g).length,2)
  assert.equal(text.match(/New item/g).length,1)
})

test('WebDAV and S3 use a shared conditional upload path, recover a dropped response and reject remote edits',async()=>{
  for(const backend of ['webdav','s3']){
    const values={backend,folder:'TaoSheng',url:'https://dav.example.invalid/root',endpoint:'https://s3.example.invalid',
      bucket:'test-bucket',account:'test',password:'test',region:'test-zone',accessId:'sample',secret:'test'}
    const {r,journal}=mock('MarkdownFolder',values)
    const doc=new r.ObjectStorage(values,journal)
    const calls=[]
    let remote,etag=''
    r.PushHttp.send=async req=>{
      calls.push(req)
      if(req.method==='MKCOL')return {status:201}
      if(backend==='s3'){
        assert.match(req.headers.Authorization,/^AWS4-HMAC-SHA256 /)
        assert.equal(req.headers['x-amz-content-sha256'],r.hexDigest(req.body??Buffer.from('')))
      }
      if(req.method==='GET')return {status:200,bytes:remote,etag}
      if(req.method==='HEAD')return {status:remote?200:404,etag}
      assert.equal(req.method,'PUT')
      if(remote) assert.equal(req.headers['If-Match'],etag)
      else assert.equal(req.headers['If-None-Match'],'*')
      remote=req.body
      etag='"'+r.hexDigest(remote)+'"'
      if(calls.filter(c=>c.method==='PUT').length===1)throw Error('network')
      return {status:200,etag}
    }
    const save=text=>doc.write('folder/测试.md',Buffer.from(text),'text/markdown')
    await assert.rejects(save('a'),/network/)
    await save('a')
    await save('b')
    remote=Buffer.from('user change')
    etag='"different"'
    await assert.rejects(save('c'),/conflict/)
    assert.equal(calls.filter(c=>c.method==='PUT').length,2)
    assert.equal(String(remote),'user change')
    assert.ok(calls.some(c=>c.url.endsWith('/%E6%B5%8B%E8%AF%95.md')))
  }
})
