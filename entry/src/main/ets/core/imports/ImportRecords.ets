import { common } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from '../AtomicFile';
import { AudioProtection } from '../AudioProtection';
import { FileUse } from '../FileUse';
import { AsrQueue } from '../AsrQueue';
import { PendingJob, SegmentStore, TranscriptRow } from '../SegmentStore';
import { ImportLibrary } from './ImportLibrary';
import { ImportEntry, IMPORT_KINDS, ownsSegment, validateId } from './ImportRules';

export interface ImportProgress {
  entry: ImportEntry;
  pending: number;
  failed: number;
  done: number;
}

export interface SavedNotes {
  summary: string;
  provider: string;
  fingerprint: string;
  at: number;
}

export function groupId(entry: ImportEntry): string {
  return entry.groupId || entry.id;
}

export function settled(record: ImportProgress): boolean {
  return record.entry.state === 'imported' && record.pending + record.failed === 0;
}

function notesPath(ctx: common.Context, id: string): string {
  validateId(id);
  return `${ctx.filesDir}/import-notes/${id}.json`;
}

function removeNotes(ctx: common.Context, id: string): void {
  const path = notesPath(ctx, id);
  for (const name of [path, path + '.bak', path + '.tmp']) {
    if (fileIo.accessSync(name)) {
      fileIo.unlinkSync(name);
    }
  }
}

export class ImportRecords {
  /** 只统计任务，不为每次刷新逐个打开或探测 WAV。 */
  static progress(ctx: common.Context): ImportProgress[] {
    const all = ImportLibrary.load(ctx);
    if (!all.length) {
      return [];
    }
    const index = new Map<string, ImportProgress>();
    const out: ImportProgress[] = [];
    const pending = new Set<string>();
    const path = `${ctx.filesDir}/asr_pending.json`;
    const raw = AtomicFile.readText(path);
    if (!raw.trim() && (fileIo.accessSync(path) || fileIo.accessSync(path + '.bak'))) {
      throw new Error('import_unreadable');
    }
    const queue = JSON.parse(raw || '[]') as PendingJob[];
    if (!Array.isArray(queue)) {
      throw new Error('import_unreadable');
    }
    for (const entry of all) {
      const item: ImportProgress = { entry: entry, pending: 0, failed: 0, done: 0 };
      out.push(item);
      index.set(entry.id, item);
    }
    for (const job of queue) {
      const item = index.get(job.importId ?? '');
      if (item && !pending.has(job.id)) {
        item.pending++;
        pending.add(job.id);
      }
    }
    for (const job of AsrQueue.readFailed(ctx)) {
      const item = index.get(job.importId ?? '');
      if (item && !pending.has(job.id)) {
        item.failed++;
        pending.add(job.id);
      }
    }
    for (const item of out) {
      item.done = Math.max(0, item.entry.parts - item.pending - item.failed);
    }
    return out.reverse();
  }

  static members(records: ImportProgress[], id: string): ImportProgress[] {
    const target = records.find((r: ImportProgress): boolean => r.entry.id === id);
    if (!target) {
      throw new Error('import_missing');
    }
    const key = groupId(target.entry);
    return records.filter((r: ImportProgress): boolean => groupId(r.entry) === key)
      .sort((a: ImportProgress, b: ImportProgress): number => a.entry.startMs - b.entry.startMs);
  }

  /** 只按来源归属，不能用起止时间猜。相同时刻可能还有现场录音、别的文件。 */
  static rows(ctx: common.Context, records: ImportProgress[]): TranscriptRow[] {
    const ids = new Set<string>();
    const days = new Set<string>();
    for (const item of records) {
      ids.add(item.entry.id);
      for (const day of item.entry.days) {
        if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) {
          throw new Error('import_unreadable');
        }
        days.add(day);
      }
    }
    const rows: TranscriptRow[] = [];
    days.forEach((day: string): void => {
      for (const row of SegmentStore.loadTranscripts(ctx, day)) {
        if (row.text && row.importId && ids.has(row.importId) && ownsSegment(row.id, row.importId)) {
          rows.push(row);
        }
      }
    });
    return rows.sort((a: TranscriptRow, b: TranscriptRow): number => a.startMs - b.startMs);
  }

  static fingerprint(records: ImportProgress[], rows: TranscriptRow[]): string {
    const md = cryptoFramework.createMd('SHA256');
    const data: string[] = records.map((r: ImportProgress): string => r.entry.id + ':' + r.entry.kind);
    for (const row of rows) {
      data.push(JSON.stringify([row.id, row.startMs, row.durMs, row.text, row.spkName, row.speaker, row.spkTag]));
    }
    md.updateSync({ data: new Uint8Array(AtomicFile.encodeUtf8(JSON.stringify(data))) });
    return Array.from(md.digestSync().data).join('.');
  }

  static load(ctx: common.Context, records: ImportProgress[], rows: TranscriptRow[]): SavedNotes | undefined {
    if (!records.length || !rows.length) {
      return undefined;
    }
    const text = AtomicFile.readText(notesPath(ctx, groupId(records[0].entry)));
    if (!text) {
      return undefined;
    }
    const notes = JSON.parse(text) as SavedNotes;
    return notes.fingerprint === ImportRecords.fingerprint(records, rows) ? notes : undefined;
  }

  static save(ctx: common.Context, id: string, notes: SavedNotes): void {
    const dir = `${ctx.filesDir}/import-notes`;
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
    AtomicFile.writeText(notesPath(ctx, id), JSON.stringify(notes));
  }

  static request(ctx: common.Context, id: string, kind: string): void {
    if (!IMPORT_KINDS.includes(kind)) {
      throw new Error('import_invalid_choice');
    }
    const group = ImportRecords.members(ImportRecords.progress(ctx), id);
    if (!group.every(settled)) {
      throw new Error('import_in_use');
    }
    const all = ImportLibrary.load(ctx);
    const key = groupId(group[0].entry);
    for (const entry of all) {
      if (groupId(entry) === key) {
        entry.organize = true;
        entry.kind = kind;
        entry.notesError = '';
      }
    }
    ImportLibrary.save(ctx, all);
  }

  /** 仅移除确认的单个文件的分段副本。重查进行中的任务、星标和分段来源。 */
  static deleteAudio(ctx: common.Context, id: string): number {
    validateId(id);
    const record = ImportRecords.progress(ctx).find((r: ImportProgress): boolean => r.entry.id === id);
    if (!record || !settled(record) || FileUse.busy()) {
      throw new Error('import_in_use');
    }
    const guard = new AudioProtection(ctx, true);
    const paths: string[] = [];
    for (const day of record.entry.days) {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) {
        throw new Error('import_unreadable');
      }
      const dir = `${ctx.filesDir}/segments/${day}`;
      if (!fileIo.accessSync(dir)) {
        continue;
      }
      const info = guard.loadDay(ctx, day);
      if (!info) {
        throw new Error('import_in_use');
      }
      for (const name of fileIo.listFileSync(dir)) {
        if (!/^\d\d-\d\d-\d\d-\d{2,3}_\d+_\d{13,15}\.wav$/.test(name) || !name.endsWith('_' + id + '.wav')) {
          continue;
        }
        const path = dir + '/' + name;
        const stat = fileIo.statSync(path);
        if (stat.isFile() && guard.eligible(info, path, day, name, stat.size) === 1) {
          paths.push(path);
        }
      }
    }
    for (const path of paths) {
      fileIo.unlinkSync(path);
    }
    return paths.length;
  }

  /** 删除原话后清理相关衍生内容，并取消旧的自动整理意图。 */
  static forget(ctx: common.Context, rows: TranscriptRow[], deleted: boolean[]): void {
    const ids = new Set<string>();
    for (let i = 0; i < rows.length; i++) {
      const id = rows[i].importId;
      if (id && deleted[i]) {
        ids.add(id);
      }
    }
    if (!ids.size) {
      return;
    }
    const entries = ImportLibrary.load(ctx);
    const groups = new Set<string>();
    for (const entry of entries) {
      if (ids.has(entry.id)) {
        groups.add(groupId(entry));
      }
    }
    groups.forEach((key: string): void => { removeNotes(ctx, key); });
    for (const entry of entries) {
      if (groups.has(groupId(entry))) {
        entry.organize = false;
        entry.summarizedAt = 0;
        entry.notesError = '';
      }
    }
    ImportLibrary.save(ctx, entries);
  }
}
