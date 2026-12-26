import { readFileSync } from 'node:fs'
import { arkts } from './arkts.mjs'

export function promptHarness() {
  const catalog = arkts('i18n/LocaleCatalog', [
    'matchLanguage', 'BASE_LANGUAGE', 'formatMessage', 'UI_LANGUAGES', 'effectiveLanguage',
    'languagePreference', 'SYSTEM_LANGUAGE'
  ])
  const util = { TextDecoder: { create () {
    const decoder = new TextDecoder()
    return { decodeToString: (bytes) => decoder.decode(bytes) }
  } } }
  const language = arkts('i18n/ContentLanguage', ['PromptPack', 'ContentLanguage'], { ...catalog, util })
  const ctx = { filesDir: '/synthetic', resourceManager: {
    getRawFileContentSync(path) {
      return readFileSync(new URL('../entry/src/main/resources/rawfile/' + path, import.meta.url))
    }
  } }
  const files = new Map()
  const io = {
    hilog: { info () {} },
    fileIo: {
      accessSync: path => files.has(path),
      mkdirSync () {},
      unlinkSync: path => files.delete(path)
    },
    AtomicFile: {
      recover () {},
      readText: path => files.get(path) ?? '',
      writeText: (path, value) => files.set(path, value)
    }
  }
  const prompts = arkts('core/Prompts', ['Prompts', 'promptStamp'], { ...language, ...io })
  return { ...catalog, ...language, ...prompts, ...io, files, ctx }
}
