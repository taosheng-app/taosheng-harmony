/**
 * 重做和撤销的同步提交窗口。不跨 await，不写用户的待办状态文件。
 * 先在沙箱同卷写完全部新文件，再发布清单并依次 rename。删除清单即提交点。
 * 之前中断则下次启动先用旧文件回滚，磁盘写满时也无须再复制一份原话。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';

export interface RedoWrite {
  name: string;
  text?: string; // 不给正文即删除（仅用于撤销后清除快照）
}

interface Swap {
  name: string;
  existed: boolean;
}

interface Plan {
  day: string;
  files: Swap[];
}

interface SnapshotHead {
  day: string;
  at: number;
  version: number;
}

export const REDO_MAX_AGE_MS: number = 86400000;
export const REDO_SNAPSHOT: string = 'redo_snapshot.json';
const MAX_WRITES: number = 5;

function accept(day: string, files: Swap[]): void {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !Array.isArray(files) ||
    files.length === 0 || files.length > MAX_WRITES) {
    throw new Error('redo_invalid_plan');
  }
  const allowed: Set<string> = new Set<string>([
    `transcripts/${day}.jsonl`, `digest/${day}.json`, 'items.json', 'stars.json', REDO_SNAPSHOT
  ]);
  for (const change of files) {
    if (!allowed.delete(change.name) || typeof change.existed !== 'boolean') {
      throw new Error('redo_invalid_path');
    }
  }
}

function remove(path: string): void {
  if (fileIo.accessSync(path)) {
    fileIo.unlinkSync(path);
  }
}

function clean(dir: string): void {
  // 仅清理内部生成的固定槽位。提交点后清理失败，下次启动再清。
  try {
    for (let i: number = 0; i < MAX_WRITES; i++) {
      remove(`${dir}/${i}.old`);
      remove(`${dir}/${i}.new`);
      remove(`${dir}/${i}.new.tmp`);
      remove(`${dir}/${i}.new.bak`);
    }
    remove(`${dir}/plan.json.tmp`);
  } catch (_) {
  }
}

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
    remove(path);
  }

  static recover(ctx: common.Context): void {
    const dir: string = `${ctx.filesDir}/redo-pending`;
    if (!fileIo.accessSync(dir)) {
      return;
    }
    const marker: string = `${dir}/plan.json`;
    if (fileIo.accessSync(marker)) {
      const plan = JSON.parse(AtomicFile.readText(marker)) as Plan;
      accept(plan.day, plan.files);
      for (let i: number = plan.files.length - 1; i >= 0; i--) {
        const swap = plan.files[i];
        const path: string = `${ctx.filesDir}/${swap.name}`;
        const old: string = `${dir}/${i}.old`;
        if (!swap.existed) {
          remove(path);
        } else if (fileIo.accessSync(old)) {
          remove(path);
          fileIo.renameSync(old, path);
        } else if (!fileIo.accessSync(path)) {
          throw new Error('redo_original_missing');
        }
      }
      fileIo.unlinkSync(marker);
    }
    clean(dir);
  }

  static commit(ctx: common.Context, day: string, writes: RedoWrite[]): void {
    const dir: string = `${ctx.filesDir}/redo-pending`;
    const marker: string = `${dir}/plan.json`;
    const plan: Plan = { day: day, files: [] };
    for (const write of writes) {
      plan.files.push({ name: write.name, existed: false });
    }
    accept(day, plan.files);
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
    if (fileIo.accessSync(marker)) {
      throw new Error('redo_recovery_required');
    }
    try {
      for (let i: number = 0; i < writes.length; i++) {
        const write = writes[i];
        const path: string = `${ctx.filesDir}/${write.name}`;
        AtomicFile.recover(path);
        plan.files[i].existed = fileIo.accessSync(path);
        remove(`${dir}/${i}.old`);
        if (write.text !== undefined) {
          AtomicFile.writeText(`${dir}/${i}.new`, write.text);
        } else if (write.name !== REDO_SNAPSHOT) {
          throw new Error('redo_empty_write');
        }
      }
      AtomicFile.writeText(marker, JSON.stringify(plan));
      for (let i: number = 0; i < writes.length; i++) {
        const path: string = `${ctx.filesDir}/${writes[i].name}`;
        if (plan.files[i].existed) {
          fileIo.renameSync(path, `${dir}/${i}.old`);
        }
        if (writes[i].text !== undefined) {
          fileIo.renameSync(`${dir}/${i}.new`, path);
        }
      }
      fileIo.unlinkSync(marker);
    } catch (_) {
      RedoJournal.recover(ctx);
      throw new Error('redo_commit_failed');
    }
    clean(dir);
  }
}
