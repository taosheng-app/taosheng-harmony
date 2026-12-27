import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import { harness, work, read, lines } from '../backup_host.mjs'
import { verifyCollections, fixture, day, fileId, secret } from '../backup_fixture.mjs'

for (const pass of ['',secret]) test('Harmony → Kotlin/SQLite → Harmony ('+(pass?'GCM':'plain')+')',async t=>{
  const h=harness(),root=work(t),src=work(t),out=work(t),outer=work(t)
  fixture(h,src)
  const next = '2026-04-12'
  const doc = read(src,'diary/'+day+'.json')
  const line = doc.sections[0].lines[0]
  line.eventDay=day
  doc.day=next
  doc.at+=86400000
  fs.writeFileSync(src+'/diary/'+next+'.json',JSON.stringify(doc))
  fs.writeFileSync(root+'/synthetic-password',pass,{mode:0o600})
  await h.PortableBackup.write(src,root+'/work',root+'/harmony.zip',pass)
  execFileSync('python3',['-B','tests/backup_android/prepare.py',process.env.ANDROID_SOURCE, root,'db'])
  execFileSync(process.env.JAVA_HOME+'/bin/java', ['-cp',process.env.INTEROP_CLASSPATH,'app.resound.backup.BridgeKt',root],
    {stdio:['ignore','pipe','inherit']})
  execFileSync('python3',['-B','-c',`import sqlite3,sys
db=sqlite3.connect(sys.argv[1])
def one(sql): return db.execute(sql).fetchone()[0]
assert one('pragma integrity_check')=='ok' and not list(db.execute('pragma foreign_key_check'))
assert one('select count(*) from transcript_lines l join voiceprint_people p on p.id=l.speakerPersonId where l.speakerName=p.name')==2
assert one('select count(*) from voiceprint_samples where length(vector)=768')==int(sys.argv[2])
assert one('select count(*) from segments where localAudio=0 and status="Done"')==2
assert one('select count(*) from transcript_lines t join segments s on s.id=t.segmentId join import_records r on r.id=s.importRecordId join skill_cards c on c.id=r.cardId where c.summary="检查电池" and r.status="Done" and r.importedAt>0')==1
assert one('select count(*) from memory_items i join transcript_lines l on l.id=i.lineId join memory_events e on e.id=i.eventId where e.starred=1 and i.status="Done" and i.strongReminder=1 and l.text="明天核对电池。"')==1
assert one('select count(*) from lines_fts where lines_fts match "prototype"')==1
assert one('select count(*) from items_fts where items_fts match "电池"')>=1
assert one('select count(*) from events_fts')>=1
`, root+'/capture.db',pass?'3':'0'])
  await h.readZip(root+'/android.zip',outer,h.MAX_UNPACKED)
  const converted=await h.OrigRestore.convert({},outer,pass,work(t),out,Boolean(pass))
  assert.equal(converted.ok,true,converted.err)
  assert.equal(converted.events,1)
  const linked = read(out,'diary/'+next+'.json').sections[0].lines[0]
  assert.equal(linked.eventId,1)
  assert.equal(linked.eventDay,day)
  assert.equal(converted.items,5)
  assert.equal(read(out,'diary/'+day+'.json').sections[0].lines[0].eventId,1)
  const row=lines(out,'transcripts/'+day+'.jsonl')[1]
  assert.equal(row.importId,fileId)
  verifyCollections(out,row,Boolean(pass))
  assert.equal(read(out,'import-notes/'+fileId+'.json').summary,'检查电池')
  const item=read(out,'items.json').find(i=>i.content==='核对电池')
  assert.equal(item.rowId,row.id)
  assert.ok(read(out,'todos_state.json').done.includes(item.id))
})
