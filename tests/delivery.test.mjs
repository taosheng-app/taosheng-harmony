import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const options = { title: 'sample', utd: 'general.file', saveName: 'test.wav', mimes: [] }

function fixture(uri, fail = false) {
  const copied = []
  let clipboard = 0
  const { Deliver } = arkts('core/Deliver', ['Deliver'], {
    UiLanguage: { text: key => key }, $r: key => key, hilog: { info() {} },
    fileUri: { getUriFromPath: () => '' },
    picker: { DocumentSaveOptions: class {}, DocumentViewPicker: class { async save() { return uri } } },
    fileIo: { async copyFile(from, to) {
      if (fail) throw Error('save')
      copied.push([from,to])
    }},
    pasteboard: { createData() { clipboard++ } },
  })
  return { deliver: () => Deliver.shareFile({}, 'source', options), copied, clipboard: () => clipboard }
}

test('Canceling a diagnostic or audio export does not copy a file path or mark delivery', async () => {
  const f = fixture([])
  const result = await f.deliver()
  assert.equal(result.opened, false)
  assert.match(result.message, /ab_cancel/)
  assert.equal(f.clipboard(), 0)
  assert.equal(f.copied.length, 0)
})

test('Save fallback waits for copying and handles failure without touching the clipboard', async () => {
  const saved = fixture(['target'])
  assert.equal((await saved.deliver()).opened, true)
  assert.deepEqual(saved.copied, [['source','target']])
  const fail = fixture(['target'], true)
  assert.equal((await fail.deliver()).opened, false)
  assert.equal(fail.clipboard(), 0)
})
