import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicBatch } from '../AtomicBatch';
import { AtomicFile } from '../AtomicFile';
import { PendingJob, SegmentStore } from '../SegmentStore';
import { clipTimes, ImportEntry, IMPORT_KINDS, validateId } from './ImportRules';

const INDEX: string = 'import-library.json';

interface ImportIndex {
  version: number;
  records: ImportEntry[];
}

interface MovePlan {
  id: string;
  names: string[];
}

export function inbox(ctx: common.Context, id: string): string {
  validateId(id);
  return `${ctx.filesDir}/import-inbox/${id}`;
}

function remove(path: string): void {
  if (fileIo.accessSync(path)) {
    fileIo.unlinkSync(path);
  }
}

function manifest(dir: string): string {
  return `${dir}/moving.json`;
}

function clearFiles(dir: string, keepInput: boolean): void {
  if (!fileIo.accessSync(dir)) {
    return;
  }
  for (const name of fileIo.listFileSync(dir)) {
    if (/^\d+\.wav$/.test(name) || name === 'cancel' || name === 'moving.json.tmp' ||
      name === 'moving.json.bak' || (!keepInput && name === 'source')) {
      remove(`${dir}/${name}`);
    }
  }
  if (!keepInput && fileIo.listFileSync(dir).length === 0) {
    fileIo.rmdirSync(dir);
  }
}

/** 只撤回尚未入队、由本导入占用的段。文件名和批次均须匹配，不能从清单直接取绝对路径。 */
function rollback(ctx: common.Context, id: string): void {
  const dir = inbox(ctx, id);
  const path = manifest(dir);
  AtomicFile.recover(path);
  if (!fileIo.accessSync(path)) {
    return;
  }
  const plan = JSON.parse(AtomicFile.readText(path)) as MovePlan;
  if (plan.id !== id || !Array.isArray(plan.names)) {
    throw new Error('import_bad_plan');
  }
  for (let i = 0; i < plan.names.length; i++) {
    const name = plan.names[i];
    if (!/^\d{4}-\d\d-\d\d\/\d\d-\d\d-\d\d-\d{3}_\d{1,15}_\d{13,15}\.wav$/.test(name) ||
      !name.endsWith(`_${id}.wav`)) {
      throw new Error('import_bad_path');
    }
    if (!fileIo.accessSync(`${dir}/${i}.wav`)) {
      remove(`${ctx.filesDir}/segments/${name}`);
    }
  }
  remove(path);
}

export class ImportLibrary {
  static load(ctx: common.Context): ImportEntry[] {
    const path = `${ctx.filesDir}/${INDEX}`;
    AtomicFile.recover(path);
    if (!fileIo.accessSync(path)) {
      if (fileIo.accessSync(path + '.bak')) {
        throw new Error('import_unreadable');
      }
      return [];
    }
    return ImportLibrary.parse(AtomicFile.readText(path));
  }

  static parse(raw: string): ImportEntry[] {
    const index = JSON.parse(raw) as ImportIndex;
    if (index.version !== 1 || !Array.isArray(index.records)) {
      throw new Error('import_unreadable');
    }
    const seen = new Set<string>();
    for (const entry of index.records) {
      validateId(entry.id);
      if (entry.groupId) {
        validateId(entry.groupId);
      }
      if (seen.has(entry.id) || !Array.isArray(entry.days) || !/^[0-9a-f]{64}$/i.test(entry.fingerprint) ||
        (entry.androidFingerprint !== undefined && !/^[1-9][0-9]{0,15}:[a-f0-9]{64}$/.test(entry.androidFingerprint)) ||
        !IMPORT_KINDS.includes(entry.kind) || !['review', 'queued', 'imported', 'failed'].includes(entry.state) ||
        entry.days.some((day: string): boolean => !/^\d{4}-\d{2}-\d{2}$/.test(day)) ||
        !Number.isSafeInteger(entry.startMs) || entry.startMs <= 0 || !Number.isSafeInteger(entry.parts) ||
        entry.parts < 0 || !Number.isFinite(entry.durationMs) || entry.durationMs < 0 ||
        typeof entry.title !== 'string' || typeof entry.source !== 'string' || typeof entry.organize !== 'boolean') {
        throw new Error('import_unreadable');
      }
      seen.add(entry.id);
    }
    return index.records;
  }

  static save(ctx: common.Context, records: ImportEntry[]): void {
    const index: ImportIndex = { version: 1, records: records };
    AtomicFile.writeText(`${ctx.filesDir}/${INDEX}`, JSON.stringify(index));
  }

  static update(ctx: common.Context, id: string, change: (entry: ImportEntry) => void): void {
    const all = ImportLibrary.load(ctx);
    const entry = all.find((r: ImportEntry): boolean => r.id === id);
    if (!entry) {
      throw new Error('import_missing');
    }
    change(entry);
    ImportLibrary.save(ctx, all);
  }

  static discard(ctx: common.Context, id: string): void {
    const all = ImportLibrary.load(ctx);
    if (all.some((r: ImportEntry): boolean => r.id === id && r.state === 'imported')) {
      throw new Error('import_in_use');
    }
    rollback(ctx, id);
    clearFiles(inbox(ctx, id), false);
    ImportLibrary.save(ctx, all.filter((r: ImportEntry): boolean => r.id !== id));
  }

  static resetWork(ctx: common.Context, id: string): void {
    rollback(ctx, id);
    clearFiles(inbox(ctx, id), true);
  }

  /** 冷启动先回滚队列与索引，再决定 WAV 属于已提交录音还是待清理的中间文件。 */
  static recover(ctx: common.Context): void {
    AtomicBatch.recover(ctx, true);
    const root = `${ctx.filesDir}/import-inbox`;
    if (!fileIo.accessSync(root)) {
      return;
    }
    const all = ImportLibrary.load(ctx);
    for (const id of fileIo.listFileSync(root)) {
      if (!/^\d{13,15}$/.test(id)) {
        continue;
      }
      const record = all.find((r: ImportEntry): boolean => r.id === id);
      const dir = inbox(ctx, id);
      if (record?.state === 'imported') {
        remove(manifest(dir));
      } else {
        rollback(ctx, id);
      }
      clearFiles(dir, record !== undefined && record.state !== 'imported');
    }
  }

  /** 解码过程中录音队列还会变，最后的同步窗口才读当前队列。 */
  static publish(ctx: common.Context, id: string, sizes: number[]): void {
    const all = ImportLibrary.load(ctx);
    const entry = all.find((r: ImportEntry): boolean => r.id === id);
    if (!entry || entry.state !== 'queued' || sizes.length === 0) {
      throw new Error('import_missing');
    }
    const dir = inbox(ctx, id);
    const starts = clipTimes(entry.startMs, sizes);
    const jobs: PendingJob[] = [];
    const plan: MovePlan = { id: id, names: [] };
    const days: string[] = [];
    let samples: number = 0;
    for (let i = 0; i < starts.length; i++) {
      const start = starts[i];
      const day = SegmentStore.dayOf(start);
      const name = `${day}/${SegmentStore.fileClock(start)}_${start}_${id}.wav`;
      const dest = `${ctx.filesDir}/segments/${name}`;
      if (!days.includes(day)) {
        days.push(day);
        const folder = `${ctx.filesDir}/segments/${day}`;
        if (!fileIo.accessSync(folder)) {
          fileIo.mkdirSync(folder, true);
        }
      }
      if (fileIo.accessSync(dest)) {
        throw new Error('import_collision');
      }
      plan.names.push(name);
      samples += (sizes[i] - 44) / 2;
      jobs.push({
        id: `${day}_${start}_${id}`, path: dest, day: day, startMs: start, attempts: 0,
        spkName: '', spkScore: 0, writing: false, importId: id, source: entry.source, importKind: entry.kind
      });
    }
    // 先清空上轮交接。新索引和新增任务仍由同一个文件事务发布。
    SegmentStore.database?.prepare(ctx);
    const pending: PendingJob[] = SegmentStore.database ? [] : SegmentStore.loadPending(ctx);
    if (!SegmentStore.pendingReadable(ctx)) {
      throw new Error('import_queue');
    }
    AtomicFile.writeText(manifest(dir), JSON.stringify(plan));
    try {
      for (let i = 0; i < jobs.length; i++) {
        fileIo.renameSync(`${dir}/${i}.wav`, jobs[i].path);
      }
      entry.days = days;
      entry.durationMs = Math.round(samples / 16);
      entry.parts = jobs.length;
      entry.state = 'imported';
      const index: ImportIndex = { version: 1, records: all };
      // 不抢占已经排队的转写，多个文件按确认顺序加入。
      AtomicBatch.commit(ctx, 'imports', [
        { name: 'asr_pending.json', text: JSON.stringify(pending.concat(jobs)) },
        { name: INDEX, text: JSON.stringify(index) }
      ]);
      SegmentStore.revision++;
    } catch (_) {
      if (!fileIo.accessSync(`${ctx.filesDir}/import-pending/plan.json`)) {
        rollback(ctx, id);
      }
      throw new Error('import_queue');
    }
    // 只剩缓存清理，即使此时被杀也不能回滚已入库的音频。
    try {
      remove(manifest(dir));
      clearFiles(dir, false);
    } catch (_) {
      // 下次冷启动清理。
    }
  }
}
