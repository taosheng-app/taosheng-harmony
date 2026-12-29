// 在 Node 24+ 运行 ArkTS 的无 UI 逻辑。只替换显式注入的系统边界，不编译 ArkUI DSL。
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'

export function arkts(file, exports, imports = {}) {
  const raw = readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8')
  if (raw.includes("/SpeakerUpdates'")) {
    imports = { ...arkts('core/SpeakerUpdates', ['skipProfile']), ...imports }
  }
  if (raw.includes("/EventRows'")) {
    imports = { ...arkts('core/EventRows', ['EventRows','eventLines']), ...imports }
  }
  if (raw.includes("/core/WavWindow'")) {
    imports = { ...arkts('core/WavWindow',['WavWindow'],{fileIo:imports.fileIo}), ...imports }
  }
  // Use the real default policy for consumers. A test may supply its own isolated policy.
  if (raw.includes("/modules/Modules'")) {
    imports = { ...arkts('core/modules/Modules', ['Modules', 'Part']), ...imports }
  }
  if (raw.includes("/access/Access'")) {
    imports = { ...arkts('core/access/Access', ['Access', 'Feature'], imports.Modules ? {Modules:imports.Modules} : {}), ...imports }
  }
  const source = raw
    .replace(/^import\s+[^;]+;\s*/gm, '')
    .replace(/^export \{[^}]+\} from [^;]+;\s*/gm, '')
    .replace(/^@Concurrent\s*$/gm, '')
    .replace(/^export /gm, '')
    // Node 26 不再提供 transform，仅支持显式字符串或整数值的枚举。
    .replace(/^enum (\w+) \{([^}]+)\}/gm, (whole, name, body) => {
      if (!/^(?:\s*\w+\s*=\s*(?:'[^']*'|\d+)\s*,?)+\s*$/.test(body)) throw Error('Unsupported enum ' + name)
      return 'const ' + name + ' = {' + body.replace(/(\w+)\s*=/g, '$1:') + '}'
    })
  const script = stripTypeScriptTypes(source)
  return runInNewContext(script + '\n({' + exports.join(',') + '})', imports, { filename: file + '.ets' })
}
