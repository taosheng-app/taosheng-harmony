import assert from 'node:assert/strict'
import fs from 'node:fs'
import { read, write } from './backup_host.mjs'

export const day = '2026-04-11'
export const time = Date.parse(day + 'T18:10:10+08:00')
export const fileId = String(time + 50)
export const lineId = 'clip_' + fileId
export const secret = '跨端 roundtrip 测试'
export function fixture(h,dir) {
  write(dir,'settings.json',{prefs:{theme:'Dark',pauseMin:12,localLang:'en',asrSource:'local',asrIntervalMin:40,
    playbackMode:'Transcribe',asrWifiOnly:true,asrRealtime:false,autoDigestIntervalMin:40,digestDeepThinking:false,digestFailover:true,
    autoDigestMode:'time',autoDigestTimes:'07:40,21:30',nightNap:true,nightAuto:false,nightFullNight:false,
    nightStartMin:1290,nightSharedRoom:true,nightNapStartMin:730,nightEndMin:500,nightWeeklyReport:false,
    nightCustomWindows:JSON.stringify([{id:'extra',name:'班后',startMinute:600,endMinute:670,enabled:true}]),
    autoPush:true,autoPushAt:'23:08',autoDiaryAt:'21:35',reviewNotify:false,locationOn:true,autoBackupV2:true,backupPassphrase:'private-only'}})
  write(dir,'hotwords.json',{words:['涛声','ArkTS']})
  write(dir,'digest_rules.txt','保留英文缩写')
  write(dir,'env-sound.json',{enabled:true,media:'NoDigest',tags:true,specialSounds:false,enabledAt:time})
  write(dir,'retention.json',{days:21,keepStarred:true})
  write(dir,'mark_settings.json',{beforeMs:85000,afterMs:60000})
  const model={id:'test-model',name:'test',model:'example',enabled:true,apiKey:'synthetic-test-value',
    baseUrl:'https://example.invalid/v1',templateId:'example'}
  write(dir,'providers.json',{primary:model.id,items:[model,{...model,id:'taosheng-official'},
    {...model,id:'foreign',baseUrl:'https://example.invalid/?secret=private-only'}]})
  const unit = n=>Array.from({length:192},(_,i)=>Number(i===n))
  write(dir,'voiceprint/speakers.json',{names:['我','A','B'],vectors:[[unit(1)],[unit(2),unit(3)],[]],
    people:[{id:0,name:'我',createdAt:time},{id:1,name:'A',createdAt:time},{id:2,name:'B',createdAt:time}],
    seconds:[30.25,45.125,0],sources:[['enroll'],['enroll','line'],[]],
    createdAt:[[time],[time+2000,time+3000],[]]})
  write(dir,'local_secrets.json',{key:'private-only'})

  const rows = [
    { id:'line-1', day, startMs:time, durMs:710, text:'Check the prototype.', speaker:0, spkTag:'S0',
      cardKind:'sonicloud', playbackMillis:1200, playbackDigest:2, spkName:'A', spkManual:true, spkScore:0.7, at:time, model:'local', segments:'[]' },
    { id:lineId, importId:fileId, importKind:'meeting', day, startMs:time+1000, durMs:1210, text:'明天核对电池。',
      speaker:1, spkName:'B', spkTag:'S1', spkScore:0, at:time+2220, model:'local', segments:'[]' }
  ]
  const entry = {id:fileId, kind:'meeting', fingerprint:'3'.repeat(64), androidFingerprint:'777:'+'4'.repeat(64),
    startMs:time+1000, durationMs:1210, title:'sample.wav', received:time+35000, days:[day], state:'imported',
    timeOrigin:'manual', parts:1, source:'local', organize:false, folderId:'', error:''}
  write(dir,'transcripts/'+day+'.jsonl', rows.map(r=>JSON.stringify(r)).join('\n')+'\n')
  write(dir,'import-library.json',{version:1,records:[entry]})
  write(dir,'import-notes/'+fileId+'.json',{summary:'检查电池',at:time+51000,provider:'test',
    fingerprint:h.notesFingerprint([entry],[rows[1]])})
  write(dir,'digest/'+day+'.json',{events:[
    {from:1,to:2,topicId:27,scene:'工作',title:'样机测试',summary:'核对电池',people:['A','B'],points:['确认型号'],place:'工厂',
      editedAt:time+80000,origTitle:'样机',origSummary:'确认',origPoints:['问题']}
  ],items:[],doneIds:[]})
  write(dir,'stars.json',[{day,from:1,to:2,title:'样机测试',at:time+16000}])
  const base = {day,category:'待办',kind:'我要做',content:'核对电池',due:'2026-04-12 14:30',who:'我',createdAt:time+4000}
  write(dir,'items.json',[{...base,id:'todo',rowId:lineId},{...base,id:'second',content:'备选',rowId:'line-1'},
    {...base,id:'pending',content:'提议待确认'},{...base,id:'hidden',content:'忽略'}])
  write(dir,'todos_state.json',{done:['todo'],accepted:['todo','second'],strong:['todo'],hidden:['second','hidden'],
    ignored:['hidden'],edited:[],manual:[{...base,id:'manual',content:'手动添加',origin:'typed'}],order:['manual','todo'],
    doneAt:{todo:'2026-04-12'},merged:{todo:{ids:['second'],content:'核对电池',due:base.due,who:'我',at:time+45000}},
    seeded:true,doneHints:{}})
  write(dir,'diary/'+day+'.json',{day,at:time+90000,ok:true,brief:'Review',model:'test',
    sections:[{title:'发生了什么',lines:[{text:'测试',eventId:1}]}]})
  write(dir,'things.json',{things:[{id:'t1',name:'样机',aliases:['设备'],owner:'Mine',createdAt:time,updatedAt:time,deleted:false}],
    records:[{id:'r',thingId:'t1',name:'样机',action:'Placed',owner:'Mine',place:'实验室',who:'A',at:time,sourceLineId:lineId,
      sourceText:'测试',status:'Accepted',origin:'Live',explicit:true,aliases:[],createdAt:time,acceptedAt:time}]})
  write(dir,'marks.json',{list:[{id:6,at:time,beforeMs:120000,afterMs:60000,label:'样机',source:'Recording',createdAt:time}]})
  write(dir,'topics.json',{list:[{id:27,kind:'Meeting',name:'测试',status:'Done',createdAt:time,starred:true,revision:2,
    spans:[{startAt:time,endAt:time+3500}],marks:[{at:time}],summary:'核对电池',
    sections:[{key:'result',label:'结果',kind:'check',text:'',items:['检查'],required:true}]}]})
  write(dir,'ask.json',{convs:[{id:7,title:'测试',updatedAt:time+4000,msgs:[
    {id:1,role:'user',text:'测试？',srcs:[],at:time,streaming:false},
    {id:2,role:'ai',text:'是的',mode:'prefetch',at:time+4000,srcs:[
      {kind:'line',id:lineId,at:time,title:'原文',quote:'核对电池'},{kind:'event',id:day+'#1',at:time,title:'测试',quote:'样机'}]}]}]})
  const fields=[{key:'battery',type:'Paragraph',label:'电池',hint:'',required:true}]
  const skill={id:'my_demo',name:'Demo',origin:'Mine',icon:'star',version:1,enabled:false,summary:'Demo',triggerType:'Daily',
    triggerMinutes:960,weekdays:[2,4],minGapMinutes:60,range:'Day',speakers:'All',includeLines:true,maxCardsPerDay:3,fields,push:false}
  write(dir,'skills/mine/my_demo/skill.json',skill)
  write(dir,'skills/mine/my_demo/prompt.md','Custom test')
  write(dir,'skills/overrides.json',{my_demo:{scheduleMinutes:930,scheduleWeekdays:[1],pushStart:64,pushEnd:702}})
  write(dir,'prompts/digest.md','{{APP_NAME}} {{CALENDAR}} Example')
  write(dir,'skills/cards.json',{cards:[{id:'c1',skillId:'my_demo',skillName:'Demo',icon:'star',at:time,date:day,
    title:'测试卡',summary:'摘要',manual:true,fields,values:{battery:{text:'新版'}},originalValues:{battery:{text:'旧版'}},
    edited:true,evidenceLineIds:[lineId],generatedAt:time}]})
  write(dir,'env_sounds.jsonl',JSON.stringify({segmentId:lineId,day,startAt:time+1000,endAt:time+2210,path:'/not-portable',
    verdict:'Keep',tags:['Music','Keyboard'],sounds:['Rain'],whole:{Music:.909},gaps:{Typing:.7},availableGapSamples:64000,
    usedGapSamples:35000,skipped:false,reason:'',elapsedMs:20})+'\n')
  write(dir,'location/points-'+day+'.json',[{t:time,lat:1.111,lng:1.222,acc:15}])
  write(dir,'location/manual_places.json',[{lat:1.115,lng:1.226,name:'Synthetic',home:false,at:time}])
  write(dir,'location/place_cache.json',[{lat:1.127,lng:1.23,key:'1.127,1.230',name:'Place',address:'',at:time}])
  write(dir,'screen-time/events.jsonl',[{id:11,at:time,type:1,pkg:'app.test',cls:'Main'},
    {id:12,at:time+70000,type:2,pkg:'app.test',cls:'Main'}].map(row=>JSON.stringify(row)).join('\n')+'\n')
  write(dir,'screen-time/apps.jsonl',JSON.stringify({pkg:'app.test',name:'测试',updatedAt:time})+'\n')
  write(dir,'screen-time/gaps.jsonl',JSON.stringify({id:1,source:'screen',code:'disabled',fromAt:time+5000,untilAt:time+6000})+'\n')
  write(dir,'playback/'+day+'.jsonl',[{start:time,end:time+3000,kind:'local'},
    {start:time+3000,end:time+43000,kind:'media',sessionKey:'archive',pkg:'app.test',name:'测试',title:'合成片段',
      subtitle:'节选',lastSeenAt:time+40000}].map(row=>JSON.stringify(row)).join('\n')+'\n')
  const night='20260411-181010'
  write(dir,'sleep/'+night+'/meta.json',{id:night,startMs:time,endMs:time+30000000,state:'done',bytes:0,chunks:[],events:[
    {kind:'snore_break',startMs:time+10000,endMs:time+18000,score:0.6,aboveDb:14},
    {kind:'talk',startMs:time+20000,endMs:time+24000,text:'Hello',mine:true,score:0.8,aboveDb:15,clip:'old.tmp'},
    {kind:'awake',startMs:time+200000,endMs:time+400000,score:0.9,aboveDb:12}],
    dreams:[{id:'dream',at:time+30000000,text:'Synthetic dream'}]})
  write(dir,'unrelated.json',{mustStayLocal:'private'})
  write(dir,'asr_pending.json',[{id:'keep-inbox',pending:true}])
}

export function verifyCollections(dir,row,includeProvider=false,encrypted=includeProvider) {
  const regular=fs.readFileSync(dir+'/transcripts/'+day+'.jsonl','utf8').trim().split('\n').map(s=>JSON.parse(s))
    .find(r=>r.startMs===time)
  assert.equal(regular.cardKind,'sonicloud')
  assert.equal(row.cardKind,undefined)
  assert.equal(fs.existsSync(dir+'/voiceprint/speakers.json'),encrypted)
  if(encrypted) {
    const speakers=read(dir,'voiceprint/speakers.json')
    const a=speakers.names.indexOf('A')
    assert.ok(a>=0 && speakers.names.includes('B') && speakers.names.includes('我'))
    assert.equal(speakers.vectors[a][1][3],1)
    assert.equal(speakers.seconds[a],45.125)
    assert.deepEqual(speakers.sources[a],['enroll','line'])
    assert.equal(speakers.createdAt[a][1],time+3000)
  }

  const prefs=read(dir,'settings.json').prefs
  assert.equal(prefs.theme,'Dark')
  assert.equal(prefs.autoDigestTimes,'07:40,21:30')
  assert.equal(prefs.autoDiaryAt,'21:35')
  assert.equal(prefs.reviewNotify,false)
  assert.equal(prefs.autoPushAt,undefined)
  assert.equal(prefs.localLang,'en')
  assert.equal(prefs.playbackMode,'Transcribe')
  assert.equal(prefs.digestDeepThinking,false)
  assert.equal(prefs.nightNapStartMin,730)
  assert.equal(prefs.nightSharedRoom,true)
  assert.equal(prefs.nightWeeklyReport,false)
  assert.equal(JSON.parse(prefs.nightCustomWindows)[0].name,'班后')
  for(const key of ['autoPush','locationOn','autoBackupV2','autoDigestTimer','backupPassphrase']) {
    assert.equal(prefs[key],undefined)
  }
  assert.equal(read(dir,'mark_settings.json').beforeMs,85000)
  assert.equal(read(dir,'retention.json').days,21)
  assert.equal(read(dir,'env-sound.json').media,'NoDigest')
  assert.deepEqual(read(dir,'hotwords.json').words,['涛声','ArkTS'])
  assert.equal(fs.readFileSync(dir+'/digest_rules.txt','utf8'),'保留英文缩写')
  assert.equal(fs.existsSync(dir+'/local_secrets.json'),false)
  assert.equal(fs.existsSync(dir+'/providers.json'),includeProvider)
  if(includeProvider) {
    const p=read(dir,'providers.json')
    assert.equal(p.primary,'test-model')
    assert.equal(p.items.length,1)
    assert.equal(p.items[0].apiKey,'synthetic-test-value')
  }

  assert.equal(read(dir,'things.json').records[0].sourceLineId,row.id)
  assert.equal(read(dir,'marks.json').list[0].label,'样机')
  const topic=read(dir,'topics.json').list[0]
  assert.equal(topic.name,'测试')
  assert.equal(topic.marks[0].at,time)
  assert.equal(topic.spans[0].endAt,time+3500)
  assert.equal(topic.sections[0].kind,'check')
  assert.equal(topic.sections[0].items[0],'检查')
  assert.equal(read(dir,'digest/'+day+'.json').events[0].topicId,topic.id)
  const msg=read(dir,'ask.json').convs[0].msgs[1]
  assert.equal(msg.role,'ai')
  assert.equal(msg.mode,'prefetch')
  assert.deepEqual(msg.srcs.map(r=>r.id),[row.id,day+'#1'])
  const env=JSON.parse(fs.readFileSync(dir+'/env_sounds.jsonl','utf8'))
  assert.equal(env.segmentId,row.id)
  assert.deepEqual(env.tags,['Music','Keyboard'])
  assert.deepEqual(env.gaps,{Typing:.7})
  assert.equal(env.path,'')
  assert.equal(read(dir,'location/manual_places.json')[0].name,'Synthetic')
  assert.equal(read(dir,'location/place_cache.json')[0].key,'1.127,1.230')
  assert.equal(read(dir,'location/points-'+day+'.json')[0].lat,1.111)
  const spans=fs.readFileSync(dir+'/playback/'+day+'.jsonl','utf8').trim().split('\n').map(row=>JSON.parse(row))
  assert.equal(spans[0].kind,'local')
  assert.deepEqual(spans[1],{start:time+3000,end:time+43000,kind:'media',sessionKey:'archive',pkg:'app.test',
    name:'测试',title:'合成片段',subtitle:'节选',lastSeenAt:time+40000})
  const saved=fs.readFileSync(dir+'/screen-time/events/'+day+'.jsonl','utf8').trim().split('\n')
  assert.equal(saved.length,2)
  assert.equal(JSON.parse(saved[1]).at,time+70000)
  assert.equal(read(dir,'screen-time/bounds.json').last,time+70000)
  const night=read(dir,'sleep/20260411-181010/meta.json')
  assert.equal(night.dreams[0].text,'Synthetic dream')
  assert.deepEqual(night.events.map(e=>e.kind),['snore_break','talk','awake'])
  assert.equal(night.events[1].text,'Hello')
  assert.equal(night.events[1].clip,'')
  assert.equal(night.summary.snoreMs,0)
  const [card]=read(dir,'skills/cards.json').cards
  assert.equal(card.values.battery.text,'新版')
  assert.equal(card.originalValues.battery.text,'旧版')
  assert.deepEqual(card.evidenceLineIds,[row.id])
  const skill=read(dir,'skills/mine/my_demo/skill.json')
  assert.equal(skill.triggerMinutes,960)
  assert.deepEqual(skill.weekdays,[2,4])
  assert.equal(skill.origin,'Mine')
  assert.equal(fs.readFileSync(dir+'/skills/mine/my_demo/prompt.md','utf8'),'Custom test')
  assert.equal(fs.readFileSync(dir+'/prompts/digest.md','utf8'),'{{APP_NAME}} {{CALENDAR}} Example')
  assert.deepEqual(read(dir,'skills/overrides.json').my_demo,{scheduleMinutes:930,scheduleWeekdays:[1],pushStart:64,pushEnd:702})
}
