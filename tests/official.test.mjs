import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes, createHash, verify } from 'node:crypto'
import { serviceHost, wire } from './official_host.mjs'
import { arkts } from './arkts.mjs'
import { readFileSync } from 'node:fs'

const poll = { path: '/v1/feedback?since=0' }
const initial = { ...poll, allowRegistration: true }

function respond(request, state) {
  const { path, headers, method, data } = request
  if (path === '/v1/challenges') return { body: { challenge: randomBytes(32).toString('base64') } }
  if (path === '/v1/devices/register') {
    const req = JSON.parse(data)
    assert.equal(req.platform, 'harmonyos')
    assert.equal(req.bundleName, 'app.resound.hmos')
    assert.equal(req.androidIdHash, undefined)
    assert.equal(req.attestationChain, undefined)
    state.pending = req.challenge
    return { status: 201, body: { deviceId: state.device } }
  }
  if (path === '/v1/devices/resume') {
    const req = JSON.parse(data)
    const body = ['app.resound:official:resume:v1',req.challenge,state.pending].join('\n')
    assert.ok(verify('sha256',Buffer.from(body),state.key.publicKey,Buffer.from(req.signature,'base64')))
    return { body: { status: 'found', deviceId: state.device } }
  }
  assert.equal(headers['X-TS-Device'], state.device)
  assert.match(headers['X-TS-Nonce'], /^[A-Za-z0-9_-]{22}$/)
  const digest = createHash('sha256').update(data ?? '').digest('hex')
  const bytes = [method, path, headers['X-TS-Time'], headers['X-TS-Nonce'], digest].join('\n')
  assert.ok(verify('sha256',Buffer.from(bytes),state.key.publicKey,Buffer.from(headers['X-TS-Signature'],'base64')))
  return { body: { ok: true } }
}

test('No first-use requests without a user action, concurrent requests share one device', async () => {
  const host = serviceHost({ send: respond })
  await assert.rejects(host.api.request(poll), /REGISTRATION_REQUIRED/)
  assert.equal(host.requests.length, 0)
  await Promise.all([host.api.request(initial), host.api.request(initial), host.api.request(initial)])
  assert.equal(host.state.registrations, 1)
  assert.equal(host.state.generators, 1)
  assert.equal(host.state.signed, 3)
  assert.equal(JSON.parse(await host.fresh().request({ path: '/v1/feedback', body: '{"text":"模拟🙂"}' })).ok, true)
  assert.equal(host.state.registrations, 1)
  assert.ok(!Array.from(host.records.values()).some(s => s.includes('PRIVATE KEY')))
})

test('Interrupted registration resumes with the same key and pending challenge', async () => {
  const host = serviceHost({ send(r,state) {
    const result = respond(r,state)
    if (r.path === '/v1/devices/register') throw Error('response dropped')
    return result
  }})
  await assert.rejects(host.api.request(initial), /response dropped/)
  assert.equal(host.api.registered(), false)
  await host.fresh().request(initial)
  assert.equal(host.state.registrations, 1)
  assert.equal(host.requests.filter(r => r.path === '/v1/devices/resume').length, 1)
  assert.equal(host.api.registered(), true)
})

test('A lost key, invalid on-disk record or config cannot create a replacement identity', async () => {
  const host = serviceHost({ send: respond })
  await host.api.request(initial)
  host.state.key = null
  await assert.rejects(host.fresh().request(initial), /KEY_UNAVAILABLE/)
  const name = '/private/device-private/identity.json'
  host.records.set(name,'{')
  await assert.rejects(host.fresh().request(initial), /IDENTITY_INVALID/)
  assert.equal(host.records.get(name), '{')
  assert.equal(host.state.generators, 1)
  const altered = serviceHost({ send: respond })
  altered.state.config = Buffer.from('{"api":"https://other.example.invalid"}')
  await assert.rejects(altered.api.request(initial), /SERVICE_UNAVAILABLE/)
  assert.equal(altered.requests.length, 0)
  for (const api of ['http://example.invalid','https://host/../a','https://user@host','https://host?a','https://host/#a']) {
    assert.throws(() => wire.parseEndpoint(JSON.stringify({ api })))
  }
  for (const path of ['https://other/v1/a','/v1/../x','/v1/x\r\nheader','/v1//x']) {
    assert.throws(() => wire.servicePath(path))
  }
})

test('A clock adjustment can retry a signed call once with a fresh nonce', async () => {
  const h = serviceHost({ send(req, state) {
    const normal = respond(req, state)
    if (req.path !== poll.path) return normal
    return { status: 401, body: { error: { code: 'CLOCK_SKEW', serverTime: Date.now() + 999999 } } }
  }})
  await assert.rejects(h.api.request(initial), /CLOCK_SKEW/)
  const calls = h.requests.filter(r => r.path === poll.path)
  assert.equal(calls.length, 2)
  assert.notEqual(calls[0].headers['X-TS-Nonce'],calls[1].headers['X-TS-Nonce'])
  assert.ok(Number(calls[1].headers['X-TS-Time']) > Number(calls[0].headers['X-TS-Time']) + 990000)
})

test('Manual, automated and OS backups exclude identity, unsent feedback and pairing records', () => {
  const { BackupScope } = arkts('core/BackupScope', ['BackupScope'])
  for (const name of ['device-private/feedback.json','device-private/identity.json.bak','device-private/link.json',
    'device-private/review-schedule.json', 'device-private/diary-sync.json', 'device-private/review-since.json',
    'device-private/delivery-schedule.json', 'sched.json']) {
    assert.ok(BackupScope.deviceQueue(name))
    assert.equal(BackupScope.shouldCollect(name, true), false)
    assert.equal(BackupScope.shouldCollect(name, false), false)
  }
  const os = JSON.parse(readFileSync(new URL('../entry/src/main/resources/base/profile/backup_config.json', import.meta.url)))
  assert.ok(os.excludes.includes('/data/storage/el2/base/files/device-private/'))
  assert.ok(os.excludes.includes('/data/storage/el2/base/files/sched.json'))
})
