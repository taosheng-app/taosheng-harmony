/**
 * 启动阶段没有业务写入者。先把文件变更清单写进原子日志，
 * 再把旧文件逐个 rename 到同一沙箱中的事务目录。回滚不依赖快照是否含凭据。
 * 提交点只有 journal.json 的 committed，界面提示或清理动作失败均不可反向提交。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { AtomicFile } from './AtomicFile';
import { BackupScope } from './BackupScope';

export interface JournalData {
  id: string;
  at: number;
  phase: string;
  snapshotZip: string;
  encrypted: boolean;
  replaced: string[];
  deleted: string[];
  created: string[];
  originals?: boolean;
  settings?: boolean;
}

export class RestoreJournal {
  readonly dir: string;
  readonly data: JournalData;

  private constructor(ctx: common.Context, data: JournalData) {
    if (!/^[0-9]+-[a-z0-9]+$/.test(data.id)) {
      throw new Error('restore_invalid_id');
    }
    this.dir = `${ctx.filesDir}/before-restore/tx-${data.id}`;
    this.data = data;
  }

  static begin(ctx: common.Context, data: JournalData): RestoreJournal {
    const journal = new RestoreJournal(ctx, data);
    if (fileIo.accessSync(journal.dir)) {
      const previous = RestoreJournal.read(journal.dir);
      if (!previous || previous.phase !== 'rolledback') {
        throw new Error('restore_unfinished');
      }
      journal.discardOriginals();
    } else {
      fileIo.mkdirSync(journal.dir, true);
    }
    journal.flush('applying');
    return journal;
  }

  static reattach(ctx: common.Context, data: JournalData): RestoreJournal {
    return new RestoreJournal(ctx, data);
  }

  private static read(dir: string): JournalData | undefined {
    const text = AtomicFile.readText(dir + '/journal.json');
    if (!text.length) return undefined;
    const data: JournalData = JSON.parse(text) as JournalData;
    if (dir.endsWith('/tx-' + data.id) && /^(applying|committed|rolledback)$/.test(data.phase)) {
      return data;
    }
    throw new Error('restore_invalid_journal');
  }

  static committed(ctx: common.Context, id: string): JournalData | undefined {
    if (!/^[0-9]+-[a-z0-9]+$/.test(id)) throw new Error('restore_invalid_id');
    const data = RestoreJournal.read(`${ctx.filesDir}/before-restore/tx-${id}`);
    return data?.phase === 'committed' ? data : undefined;
  }

  // 有旧文件才搬运。日志已落盘，原件不存在表示尚未搬运，或已被回滚到原处。
  saveOriginal(filesDir: string, rel: string): void {
    const target = `${this.dir}/original/files/${rel}`;
    const parent = target.substring(0, target.lastIndexOf('/'));
    if (!fileIo.accessSync(parent)) fileIo.mkdirSync(parent, true);
    fileIo.renameSync(`${filesDir}/${rel}`, target);
  }

  restoreOriginals(filesDir: string): void {
    for (const rel of this.data.replaced.concat(this.data.deleted)) {
      if (!BackupScope.isSafeRelPath(rel)) throw new Error('restore_invalid_path');
      const old = `${this.dir}/original/files/${rel}`;
      const dst = `${filesDir}/${rel}`;
      if (fileIo.accessSync(old)) {
        if (fileIo.accessSync(dst)) fileIo.unlinkSync(dst);
        fileIo.renameSync(old, dst);
      } else if (!fileIo.accessSync(dst)) {
        throw new Error('restore_missing_original');
      }
    }
    for (const rel of this.data.created) {
      if (!BackupScope.isSafeRelPath(rel)) throw new Error('restore_invalid_path');
      const dst = `${filesDir}/${rel}`;
      if (fileIo.accessSync(dst)) fileIo.unlinkSync(dst);
    }
  }

  commit(): void {
    this.flush('committed');
    this.discardOriginals();
  }

  markRolledBack(): void {
    this.flush('rolledback');
    this.discardOriginals();
  }

  private discardOriginals(): void {
    try {
      const path = this.dir + '/original';
      if (fileIo.accessSync(path)) fileIo.rmdirSync(path);
    } catch (e) {
      // 下次冷启动重试。原件始终在备份排除目录内。
    }
  }

  private flush(phase: string): void {
    const old = this.data.phase;
    this.data.phase = phase;
    try {
      AtomicFile.writeText(this.dir + '/journal.json', JSON.stringify(this.data));
    } catch (e) {
      this.data.phase = old;
      throw new Error('restore_journal_write');
    }
  }

  static loadLatestApplying(ctx: common.Context): JournalData | undefined {
    const root = ctx.filesDir + '/before-restore';
    if (!fileIo.accessSync(root)) return undefined;
    let latest: JournalData | undefined = undefined;
    for (const name of fileIo.listFileSync(root)) {
      if (!name.startsWith('tx-')) continue;
      const dir = root + '/' + name;
      const data = RestoreJournal.read(dir);
      if (!data) {
        // 只有第一份计划尚未写完时可以安全跳过空目录。
        if (fileIo.accessSync(dir + '/original')) throw new Error('restore_missing_journal');
        continue;
      }
      if (data.phase === 'applying') {
        if (!latest || data.at > latest.at) latest = data;
      } else {
        RestoreJournal.reattach(ctx, data).discardOriginals();
      }
    }
    return latest;
  }

  static prune(ctx: common.Context, keep: number = 3): void {
    const root = ctx.filesDir + '/before-restore';
    const tx = fileIo.listFileSync(root).filter((n: string) => n.startsWith('tx-')).sort().reverse();
    for (let i = keep; i < tx.length; i++) {
      try {
        const dir = root + '/' + tx[i];
        const data = RestoreJournal.read(dir);
        if (data && data.phase !== 'applying') fileIo.rmdirSync(dir);
      } catch (e) {
        // 只清理能确认终态的事务。
      }
    }
  }
}
