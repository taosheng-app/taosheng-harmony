import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';

import { AtomicBatch, REDO_SNAPSHOT } from './AtomicBatch';
export { REDO_SNAPSHOT } from './AtomicBatch';

interface SnapshotHead {
  day: string;
  at: number;
  version: number;
}

export const REDO_MAX_AGE_MS: number = 86400000;
export class RedoJournal {
  /** 彻底删除时，撤销副本不能继续保留已删除的内容。无有效格式的旧快照一并清掉。 */
  static discard(ctx: common.Context, day: string = '', expiredOnly: boolean = false): void {
    const path = `${ctx.filesDir}/${REDO_SNAPSHOT}`;
    AtomicFile.recover(path);
    if (!fileIo.accessSync(path)) {
      return;
    }
    try {
      const meta = JSON.parse(AtomicFile.readText(path)) as SnapshotHead;
      if (meta.version === 2 && Number.isFinite(meta.at) && Date.now() - meta.at <= REDO_MAX_AGE_MS &&
        (expiredOnly || (day !== '' && day !== meta.day))) {
        return;
      }
    } catch (_) {
      // 损坏的快照也不能继续提供撤销。
    }
    fileIo.unlinkSync(path);
  }

  static recover(ctx: common.Context): void {
    AtomicBatch.recover(ctx);
  }
}
