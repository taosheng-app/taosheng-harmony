import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const policy = arkts('core/update/UpdatePolicy', ['emptyUpdate','storedUpdate','updateDue','updateError','UpdateState'])
const { UpdateState: state, storedUpdate, updateDue } = policy

function adapter() {
  const store = new Map(), ui = new Map()
  const fake = {
    available: true, build: 8, checks: 0, dialogs: 0, result: { updateAvailable: 1 }, dialog: 0,
    failure: undefined,
  }
  const { AppUpdates: api } = arkts('core/update/AppUpdates', ['AppUpdates'], {
    ...policy,
    canIUse: () => fake.available, BuildInfo: { versionCode: () => fake.build },
    preferences: { getPreferencesSync: () => ({
      getSync: (k, fallback) => store.get(k) ?? fallback, putSync: (k, v) => store.set(k, v),
      flush: async () => {}
    }) },
    AppStorage: { setOrCreate: (k,v) => ui.set(k,v) },
    updateManager: {
      UpdateAvailableCode: { LATER_VERSION_EXIST: 1, LATER_VERSION_NOT_EXIST: 0 },
      ShowUpdateResultCode: { SHOW_DIALOG_SUCCESS: 0, SHOW_DIALOG_FAILURE: 1 },
      checkAppUpdate: async () => {
        fake.checks++
        if (fake.failure !== undefined) throw { code: fake.failure }
        return fake.result
      },
      showUpdateDialog: async () => { fake.dialogs++; return fake.dialog }
    },
  })
  return { api, fake, ui }
}

test('AppGallery foreground checks are debounced and bound to installed build, manual wins', async () => {
  const { api, fake, ui } = adapter()
  const tasks = [api.check({}, false), api.check({}, false), api.check({}, true)]
  assert.deepEqual((await Promise.all(tasks)).map(t => t.state), ['available','available','available'])
  assert.equal(fake.checks, 1)
  assert.equal(fake.dialogs, 0)
  assert.equal(ui.get('appUpdateReady'), true)
  await api.check({}, false)
  assert.equal(fake.checks, 1)
  fake.build++
  assert.equal(api.last({}).state, state.Idle)
  fake.result = { updateAvailable: 0 }
  assert.equal((await api.check({}, false)).state, state.Current)
  assert.equal(ui.get('appUpdateReady'), false)
  assert.equal(fake.checks, 2)
  assert.equal(await api.enable({}, false), true)
  fake.build++
  await api.check({}, false)
  assert.equal(fake.checks, 2)
  await api.check({}, true)
  assert.equal(fake.checks, 3)
})

test('Offline, foreground, privacy and service errors never announce an up-to-date build', async () => {
  const { api, fake } = adapter()
  for (const [code, expected] of [[1009400003,'offline'],[1009400004,'foreground'],[1009400005,'consent'],
    [1009400006,'throttled'],[801,'unsupported'],[1009400007,'failure'],[999,'failure']]) {
    fake.failure = code
    assert.equal((await api.check({},true)).state, expected)
  }
  fake.failure = undefined
  fake.result = { updateAvailable: 88 }
  assert.equal((await api.check({}, true)).state, state.Failure)
  fake.available = false
  assert.equal((await api.check({}, true)).state, state.Unsupported)
  assert.equal(await api.show({}), state.Unsupported)
  assert.equal(fake.dialogs, 0)
})

test('Showing the system dialog does not imply installation', async () => {
  const { api, fake } = adapter()
  await api.check({}, true)
  assert.equal(await api.show({}), state.DialogShown)
  assert.equal(api.last({}).state, state.Available)
  fake.dialog = 1
  assert.equal(await api.show({}), state.DialogFailed)
  assert.equal(api.last({}).state, state.Available)
})

test('Clock rollback and corrupt preferences cannot suppress a fresh check', () => {
  const last = { checkedAt: 300, build: 8, state: 'current' }
  for (const raw of ['error','{}','null','{"checkedAt":1,"build":8,"state":"dialogShown"}']) {
    assert.equal(storedUpdate(raw, 8).state, state.Idle)
  }
  assert.equal(updateDue(last, 8, 100), true)
  assert.equal(updateDue(last, 8, 300 + 6*3600000 - 1), false)
  assert.equal(updateDue(last, 8, 300 + 6*3600000), true)
  assert.equal(updateDue({ ...last, state: 'offline' }, 8, 300 + 15*60000), true)
})
