// Run with scripts/test_backup_host.sh. No model files or personal data.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { createRequire } from 'node:module'
import { execFileSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'

const zip = createRequire(import.meta.url)(process.env.TAO_ZIP)
const work = t => {
  const p = fs.mkdtempSync(path.join(os.tmpdir(), 'volumes-'))
  t.after(() => fs.rmSync(p, { recursive: true, force: true }))
  return p
}
test('file-only ZIP, UTF-8, empty JSONL, stored volumes, incompressible payload', async t => {
  const root = work(t), out = work(t), extracted = work(t)
  const input = {
    'rows.jsonl': Buffer.alloc(0),
    'files/中文.txt': Buffer.from('涛声\n'.repeat(100000)),
    'files/123': randomBytes(65536 * 4),
    'days/resound-day-2026-02-03.zip': randomBytes(16384)
  }
  for (const [name, data] of Object.entries(input)) {
    fs.mkdirSync(path.dirname(path.join(root, name)), { recursive: true })
    fs.writeFileSync(path.join(root, name), data)
  }
  const archive = path.join(out, 'a.zip')
  const total = Object.values(input).reduce((n, data) => data.length + n, 0)
  assert.equal(await zip.writeZip(root, Object.keys(input), archive), fs.statSync(archive).size)
  execFileSync('python3', ['-B', '-c', `import zipfile,sys
with zipfile.ZipFile(sys.argv[1]) as z:
  assert not z.testzip() and all(not f.is_dir() for f in z.infolist())
  assert z.infolist()[-1].compress_type==0
  assert z.read('files/中文.txt').decode()=='涛声\\n'*100000`, archive])
  assert.equal(await zip.readZip(archive, extracted, total), total)
  for (const [name, data] of Object.entries(input)) assert.deepEqual(fs.readFileSync(path.join(extracted, name)), data)
  await assert.rejects(zip.readZip(archive, work(t), total - 1))
  await assert.rejects(zip.readZip(archive, extracted, total))
  await assert.rejects(zip.writeZip(root, Object.keys(input), archive))
})
test('reject traversal, folders, duplicate records, symlinks, CRC errors and truncated archives', async t => {
  const p = work(t)
  execFileSync('python3', ['-B', '-c', String.raw`import sys, zipfile, os, warnings
os.chdir(sys.argv[1]); warnings.filterwarnings('ignore', category=UserWarning)
for i, name in enumerate(('../outside', '/absolute', 'd/../outside', 'd//name', r'..\outside', 'd/', 'dup', 'symlink', 'crc', 'truncated')):
  f = str(i)
  with zipfile.ZipFile(f, 'w') as z:
    k = zipfile.ZipInfo(name)
    if i == 7: k.external_attr = (0o120777 << 16)
    z.writestr(k, b'contents')
    if i == 6: z.writestr(k, b'two')
  if i == 8:
    data=open(f,'rb').read().replace(b'contents',b'changed!')
    open(f,'wb').write(data)
  if i == 9: os.truncate(f, os.path.getsize(f)-1)
`, p])
  for (let i = 0; i < 10; ++i) await assert.rejects(zip.readZip(path.join(p, String(i)), work(t), 2048))
  const root = work(t), extracted = work(t), outside = work(t)
  fs.mkdirSync(path.join(root, 'dir'))
  fs.writeFileSync(path.join(root, 'dir/test'), 'test')
  fs.symlinkSync(outside, path.join(extracted, 'dir'))
  await zip.writeZip(root, ['dir/test'], path.join(p, 'symlink.zip'))
  await assert.rejects(zip.readZip(path.join(p, 'symlink.zip'), extracted, 4096))
  assert.deepEqual(fs.readdirSync(outside), [])
})

test('weekly documents are deterministic in-memory UTF-8 archives and never need a plaintext staging directory',async t=>{
  const names=['days/2026-09-04.md','stats.json','manifest.json']
  const contents=['繁體字 · 日记 🏕️\n'.repeat(8000),'','{"v":1}']
  const first=Buffer.from(await zip.documentZip(names,contents))
  const again=Buffer.from(await zip.documentZip(names,contents))
  assert.deepEqual(first,again)
  assert(first.length<Buffer.byteLength(contents[0]))
  const checks=JSON.parse(execFileSync('python3',['-c',
    'import json,zipfile,io,sys; z=zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()));print(json.dumps({p:z.read(p).decode() for p in z.namelist()}))'],
    {input:first,encoding:'utf8',maxBuffer:2097152}))
  assert.deepEqual(Object.keys(checks),names)
  assert.deepEqual(Object.values(checks),contents)
  for(const name of ['../outside','/secret','x//b','.hidden','x/.hidden','x/../../../a']) {
    await assert.rejects(zip.documentZip([name],['data']))
  }
  await assert.rejects(zip.documentZip(['a','a'],['first','second']))
  assert.throws(()=>zip.documentZip(['a'],[]))
  assert.throws(()=>zip.documentZip(new Array(65).fill('x'),new Array(65).fill('')))
})

test('recording pack streams original WAV files and literal UTF-8 transcripts, without staging copies', async t => {
  const root = work(t), output = path.join(work(t), 'pack.zip')
  const sources = ['segments/day/1.wav', 'sleep/one/clip.wav']
  for (const name of sources) {
    fs.mkdirSync(path.dirname(path.join(root, name)), { recursive: true })
    fs.writeFileSync(path.join(root, name), randomBytes(300000))
  }
  const names = ['2026-10-30/项目周会.wav', '睡眠声音/2026-10-30/鼾声.wav', '2026-10-30/项目周会.txt', '原话.txt']
  const texts = ['说话人1：合成样本\n'.repeat(600), '总表']
  const size = await zip.writeRecordingZip(root, names, [...sources, ...texts], output)
  assert.equal(size, fs.statSync(output).size)
  const read = work(t)
  await zip.readZip(output, read, size)
  for (const [i, src] of sources.entries()) assert.deepEqual(fs.readFileSync(path.join(read, names[i])), fs.readFileSync(path.join(root, src)))
  for (const [i, text] of texts.entries()) assert.equal(fs.readFileSync(path.join(read, names[i + 2]), 'utf8'), text)
  await assert.rejects(zip.writeRecordingZip(root, names, [...sources, ...texts], output))
  assert.equal(fs.statSync(output).size, size)
})

test('recording pack rejects missing audio, collisions, path traversal and cancellation without a partial archive', async t => {
  const root = work(t), output = path.join(work(t), 'pack.zip')
  fs.mkdirSync(path.join(root, 'segments'))
  fs.writeFileSync(path.join(root, 'segments', 'new.wav'), randomBytes(100))
  fs.symlinkSync('new.wav', path.join(root, 'segments', 'alias.wav'))
  for (const [names, src] of [
    [['x.wav'], ['segments/alias.wav']], [['x.wav'], ['segments/missing.wav']],
    [['../x.wav'], ['segments/new.wav']], [['x.wav'], ['segments/../segments/new.wav']],
    [['x.wav'], ['vault/auth.wav']], [['x.wav', 'x.wav'], ['segments/new.wav', 'segments/new.wav']]
  ]) {
    await assert.rejects(zip.writeRecordingZip(root, names, src, output))
    assert.equal(fs.existsSync(output), false)
  }
  fs.writeFileSync(output + '.cancel', '')
  await assert.rejects(zip.writeRecordingZip(root, ['x.wav'], ['segments/new.wav'], output))
  assert.equal(fs.existsSync(output), false)
})

test('recording pack supports ZIP64 central directory when the entry count exceeds 65535', async t => {
  const root = work(t), output = path.join(work(t), 'count.zip')
  const names = Array.from({ length: 65536 }, (_, i) => '2026-10-30/' + i + '.txt')
  await zip.writeRecordingZip(root, names, names.map(() => 'ok'), output)
  execFileSync('python3', ['-c', 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1]); assert len(z.namelist())==65536 and z.read(z.namelist()[-1])==b"ok"', output])
})
