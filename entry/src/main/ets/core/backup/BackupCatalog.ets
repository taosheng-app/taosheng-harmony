import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';

/** resound-full-2026-12-13-1544-09911-uuid8.zip → 时间戳（yyyy-MM-dd-HHmm-SSmmm）。
 *  增量包 resound-inc- 同格式，时间戳规则一致，否则历史列表里增量包会排到最后。 */
export function nameStamp(name: string): number {
  const m: RegExpMatchArray | null =
    name.match(/resound-(?:full|inc)-(\d{4})-(\d{2})-(\d{2})-(\d{2})(\d{2})-(\d{2})(\d{3})/);
  if (m === null) {
    return 0;
  }
  const d: Date = new Date(parseInt(m[1], 10), parseInt(m[2], 10) - 1, parseInt(m[3], 10),
    parseInt(m[4], 10), parseInt(m[5], 10), parseInt(m[6], 10), parseInt(m[7], 10));
  return d.getTime();
}

export function backupName(name: string): boolean {
  return typeof name === 'string' && name.length <= 200 &&
    /^[a-zA-Z0-9][a-zA-Z0-9_.-]*\.zip(?:\.enc)?$/.test(name);
}


export class BackupCatalog {
  // New passwords or storage accounts require a new full backup. Preserve old
  // archives, including the complete versions used by earlier incrementals.
  static invalidate(ctx: common.Context, accountChanged: boolean): void {
    const path = ctx.filesDir + '/backups/base.json';
    if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
    const index = ctx.filesDir + '/backups/index.jsonl';
    if (accountChanged && fileIo.accessSync(index)) fileIo.unlinkSync(index);
  }

  static remember(dir: string, name: string, base: string): void {
    if (!backupName(name) || !backupName(base)) return;
    const file = fileIo.openSync(dir + '/' + name + '.base',
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, base);
    } finally {
      fileIo.closeSync(file);
    }
  }

  static prune(dir: string, keep: number, current: string): number {
    const names = fileIo.listFileSync(dir).filter((name: string) => backupName(name) && nameStamp(name) > 0)
      .sort((a: string, b: string) => nameStamp(b) - nameStamp(a));
    const protectedNames = new Set<string>(names.slice(0, Math.max(1, keep)));
    protectedNames.add(current);
    let oldDelta = 0;
    for (const name of names) {
      if (!protectedNames.has(name) || !name.startsWith('resound-inc-')) continue;
      const path = dir + '/' + name + '.base';
      const ref = fileIo.accessSync(path) ? fileIo.readTextSync(path) : '';
      if (backupName(ref) && names.includes(ref)) protectedNames.add(ref);
      else oldDelta = Math.max(oldDelta, nameStamp(name));
    }
    let removed = 0;
    for (const name of names) {
      if (protectedNames.has(name)) continue;
      // Pre-catalog incrementals can be encrypted. Keep their possible bases
      // until those incrementals themselves leave the retention window.
      if (name.startsWith('resound-full-') && nameStamp(name) <= oldDelta) continue;
      fileIo.unlinkSync(dir + '/' + name);
      const path = dir + '/' + name + '.base';
      if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
      removed++;
    }
    return removed;
  }
}
