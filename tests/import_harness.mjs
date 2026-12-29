import { arkts } from './arkts.mjs'
export const rules = arkts('core/imports/ImportRules', [
  'validateId', 'clipTimes', 'importTime', 'displayName', 'audioName', 'fileStart', 'suggestKind',
  'ownsSegment', 'nearbyGroups', 'historyAccepts', 'IMPORT_KINDS', 'IMPORT_EXTENSIONS', 'HISTORY_MODES', 'STABLE_FOR_MS',
  'SCAN_INTERVAL_MS'
])

export const context = { filesDir: '/synthetic' }
export const root = context.filesDir
export function harness() {
  const files = new Map(), dirs = new Set([root])
  const states = new Map()
  const hooks = []
  const write = (path, text) => files.set(path, text)
  const io = {
    accessSync: path => files.has(path) || dirs.has(path),
    mkdirSync: path => {
      let dir = ''
      for (const part of path.split('/').filter(Boolean)) dirs.add(dir += '/' + part)
    },
    rmdirSync: path => dirs.delete(path),
    listFileSync(path) {
      return [...files.keys(), ...dirs].filter(p => p.startsWith(path + '/') &&
        !p.slice(path.length + 1).includes('/')).map(p => p.slice(path.length + 1))
    },
    unlinkSync(path) {
      if (!files.delete(path)) throw Error('missing ' + path)
    },
    renameSync(from, to) {
      if (!files.has(from)) throw Error('missing ' + from)
      files.set(to, files.get(from))
      files.delete(from)
    },
    statSync(path) {
      if (!files.has(path)) throw Error('missing ' + path)
      return { size: files.get(path).length, mtime: 1756100000, isFile: () => true }
    },
    stat: async path => io.statSync(path),
    OpenMode: { READ_ONLY: 1 },
    async open(path, flags) {
      if (flags !== 1 || !files.has(path)) throw Error('not readable')
      return { fd: path }
    },
    closeSync() {},
    copyFile: async (fd, dest) => write(dest, files.get(fd)),
  }
  const AtomicFile = {
    readText: p => files.get(p) || '', writeText: write, recover() {},
    appendLine: (p, line) => write(p, (files.get(p) || '') + line + '\n')
  }
  const env = {
    ...rules, JOB_PAGE:128, fileIo: io, AtomicFile, hilog: { info() {} }, files, hooks, write, dirs,
    AppFlags: { asrSource: 'local', asrWifiOnly: true, asrRealtime: true },
    Runtime: { asrHook: action => { hooks.push(action); return true } },
    AppStorage: { setOrCreate: (key, v) => states.set(key, v), get: key => states.get(key) },
    audioFingerprint: p => files.get(p).length + ':' + files.get(p)[0].repeat(64),
    hash: { hash: async filename => files.get(filename).slice(0, 1).repeat(64) },
    statfs: { getFreeSize: async () => 1e9 },
    AsrRouter: {
      current: () => 'local', resolve: src => ['custom','doubao','local'].includes(src) ? src : '',
      ready: () => true,
    },
    async readRecording(fd, dir) {
      if (!files.get(fd)) throw Error('no source')
      if (dir) {
        write(dir + '/0.wav', 'a'.repeat(32000 + 44))
        write(dir + '/1.wav', 'b'.repeat(64000 + 44))
      }
      return { code: 0, count: dir ? 2 : 0, durationMs: 3000, created: '' }
    }
  }
  for (const [module, names] of Object.entries({
    AtomicBatch: ['AtomicBatch'], FileUse: ['FileUse'], SegmentStore: ['SegmentStore'],
    AsrQueue: ['AsrQueue'], AsrSchedule: ['AsrSchedule'], 'imports/ImportLibrary': ['ImportLibrary', 'inbox'],
    'imports/ImportManager': ['ImportManager', 'failureCode']
  })) Object.assign(env, arkts('core/' + module, names, env))
  return env
}

export async function idle(manager) {
  for (let i = 0; i < 60 && manager.busy(); i++) await new Promise(resolve => setImmediate(resolve))
  if (manager.busy()) throw Error('still busy')
}
