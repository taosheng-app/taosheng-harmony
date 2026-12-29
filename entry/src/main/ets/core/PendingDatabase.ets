import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { relationalStore } from '@kit.ArkData';
import { AtomicFile } from './AtomicFile';
import { PendingJob } from './SegmentStore';

export const JOB_PAGE: number = 128;

/**
 * 只在应用主线程访问。原始 JSON 和导入的原子交接文件在数据库提交后才清除。
 * 提交到清除之间中断时按路径重放。清除失败时禁止继续消费，防止已完成任务复活。
 */
export class PendingDatabase {
  private store?: relationalStore.RdbStore;
  private directory: string = '';

  private open(ctx: common.Context): relationalStore.RdbStore {
    if (this.store !== undefined) {
      if (this.directory !== ctx.filesDir) throw new Error('pending_context_changed');
      return this.store;
    }
    const db = relationalStore.getRdbStoreSync(ctx, {
      name: 'transcription.db', securityLevel: relationalStore.SecurityLevel.S2, allowRebuild: false
    });
    db.executeSync('CREATE TABLE IF NOT EXISTS pending (' +
      'seq INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, job TEXT NOT NULL, started INTEGER NOT NULL,' +
      'origin TEXT NOT NULL, body TEXT NOT NULL)');
    db.executeSync('CREATE INDEX IF NOT EXISTS by_origin ON pending(origin)');
    this.store = db;
    this.directory = ctx.filesDir;
    return db;
  }

  private transaction(db: relationalStore.RdbStore, work: () => void): void {
    db.beginTransaction();
    try {
      work();
      db.commit();
    } catch (e) {
      db.rollBack();
      throw new Error('pending_transaction_failed');
    }
  }

  private insert(db: relationalStore.RdbStore, job: PendingJob): void {
    if (!job || typeof job.path !== 'string' || !job.path || typeof job.id !== 'string' || !job.id ||
      !Number.isSafeInteger(job.startMs)) throw new Error('invalid_pending_job');
    db.executeSync('INSERT INTO pending(path,job,started,origin,body) VALUES (?,?,?,?,?)',
      [job.path, job.id, job.startMs, job.importId ?? '', JSON.stringify(job)]);
  }

  private connect(ctx: common.Context): relationalStore.RdbStore {
    const db = this.open(ctx);
    if (fileIo.accessSync(ctx.filesDir + '/import-pending/plan.json')) throw new Error('import_recovery_needed');
    const path = ctx.filesDir + '/asr_pending.json';
    if (!fileIo.accessSync(path) && !fileIo.accessSync(path + '.bak')) return db;
    const jobs = JSON.parse(AtomicFile.readText(path)) as PendingJob[];
    if (!Array.isArray(jobs) || fileIo.accessSync(path + '.bak')) throw new Error('invalid_pending_file');
    this.transaction(db, () => {
      for (const job of jobs) {
        if (!job || !job.path) throw new Error('invalid_pending_job');
        const existing = db.querySqlSync('SELECT job FROM pending WHERE path=?', [job.path]);
        try {
          if (existing.goToNextRow()) {
            if (existing.getString(0) !== job.id) throw new Error('pending_collision');
            continue;
          }
        } finally {
          existing.close();
        }
        this.insert(db, job);
      }
    });
    fileIo.unlinkSync(path);
    return db;
  }

  prepare(ctx: common.Context): void {
    this.connect(ctx);
  }

  count(ctx: common.Context, origin: string = ''): number {
    const db = this.connect(ctx);
    const rows = origin ? db.querySqlSync('SELECT COUNT(*) FROM pending WHERE origin=?', [origin]) :
      db.querySqlSync('SELECT COUNT(*) FROM pending');
    try {
      if (!rows.goToNextRow()) throw new Error('pending_count_failed');
      return rows.getLong(0);
    } finally {
      rows.close();
    }
  }

  page(ctx: common.Context, offset: number): PendingJob[] {
    const rows = this.connect(ctx).querySqlSync('SELECT body FROM pending ORDER BY seq LIMIT ? OFFSET ?',
      [JOB_PAGE, offset]);
    const result: PendingJob[] = [];
    try {
      while (rows.goToNextRow()) result.push(JSON.parse(rows.getString(0)) as PendingJob);
      if (rows.rowCount !== result.length) throw new Error('pending_partial_page');
    } finally {
      rows.close();
    }
    return result;
  }

  olderThan(ctx: common.Context, until: number): number {
    const rows = this.connect(ctx).querySqlSync('SELECT COUNT(*) FROM pending WHERE started<?', [until]);
    try {
      if (!rows.goToNextRow()) throw new Error('pending_count_failed');
      return rows.getLong(0);
    } finally {
      rows.close();
    }
  }

  starts(ctx: common.Context): number[] {
    const rows = this.connect(ctx).querySqlSync('SELECT started FROM pending ORDER BY seq');
    const result: number[] = [];
    try {
      while (rows.goToNextRow()) result.push(rows.getLong(0));
      if (rows.rowCount !== result.length) throw new Error('pending_partial_times');
    } finally {
      rows.close();
    }
    return result;
  }

  imports(ctx: common.Context): Map<string, string> {
    const rows = this.connect(ctx).querySqlSync("SELECT job, origin FROM pending WHERE origin<>''");
    const result = new Map<string, string>();
    let count = 0;
    try {
      while (rows.goToNextRow()) {
        result.set(rows.getString(0), rows.getString(1));
        count++;
      }
      if (rows.rowCount !== count) throw new Error('pending_partial_imports');
    } finally {
      rows.close();
    }
    return result;
  }

  has(ctx: common.Context, job: PendingJob): boolean {
    const rows = this.connect(ctx).querySqlSync('SELECT job FROM pending WHERE path=? AND job=?', [job.path, job.id]);
    try {
      return rows.goToNextRow();
    } finally {
      rows.close();
    }
  }

  find(ctx: common.Context, job: PendingJob): PendingJob | undefined {
    const rows = this.connect(ctx).querySqlSync('SELECT body FROM pending WHERE path=? AND job=?', [job.path, job.id]);
    try {
      if (rows.goToNextRow()) return JSON.parse(rows.getString(0)) as PendingJob;
      if (rows.rowCount !== 0) throw new Error('pending_lookup_failed');
      return undefined;
    } finally {
      rows.close();
    }
  }

  append(ctx: common.Context, job: PendingJob): void {
    this.insert(this.connect(ctx), job);
  }

  finish(ctx: common.Context, job: PendingJob, remove: boolean): void {
    const db = this.connect(ctx);
    if (remove) db.executeSync('DELETE FROM pending WHERE path=? AND job=?', [job.path, job.id]);
    else db.executeSync('UPDATE pending SET body=? WHERE path=? AND job=?', [JSON.stringify(job), job.path, job.id]);
  }

  /** 只供需要调整全局顺序的手动操作或批量清理使用。 */
  replace(ctx: common.Context, jobs: PendingJob[]): void {
    const db = this.connect(ctx);
    this.transaction(db, () => {
      db.executeSync('DELETE FROM pending');
      for (const job of jobs) this.insert(db, job);
    });
  }
}
