// 在 Node 24+ 运行 ArkTS 的无 UI 逻辑。只替换显式注入的系统边界，不编译 ArkUI DSL。
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'

export function arkts(file, exports, imports = {}) {
  const source = readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8')
    .replace(/^import\s+[^;]+;\s*/gm, '')
    .replace(/^export \{[^}]+\} from [^;]+;\s*/gm, '')
    .replace(/^export /gm, '')
  const script = stripTypeScriptTypes(source)
  return runInNewContext(script + '\n({' + exports.join(',') + '})', imports, { filename: file + '.ets' })
}
