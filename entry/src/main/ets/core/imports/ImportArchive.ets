import { common } from '@kit.AbilityKit';
import { ImportLibrary } from './ImportLibrary';
import { ImportEntry } from './ImportRules';
import { ImportRecords, groupId, settled } from './ImportRecords';

export const IMPORT_INDEX: string = 'import-library.json';

interface History {
  version: number;
  records: ImportEntry[];
}

function archived(entry: ImportEntry): ImportEntry {
  if (entry.state !== 'imported' || (!entry.parts && !entry.fromAndroid) || !entry.days.length || !Number.isSafeInteger(entry.received) ||
    entry.received <= 0 || entry.days.some((day: string): boolean => !/^\d{4}-\d\d-\d\d$/.test(day))) {
    throw new Error('import_unreadable');
  }
  // 逐项复制，避免以后新增的本机字段被整对象带上云端或带回执行队列。
  return {
    id: entry.id, groupId: groupId(entry), title: entry.title, fingerprint: entry.fingerprint,
    androidFingerprint: entry.androidFingerprint, fromAndroid: entry.fromAndroid === true,
    sourceFailed: entry.sourceFailed === true, sourceByChannel: entry.sourceByChannel === true,
    sourceRevision: Number.isSafeInteger(entry.sourceRevision) ? entry.sourceRevision : 0,
    kind: entry.kind, source: ['local', 'custom', 'doubao', 'official'].includes(entry.source) ? entry.source : '',
    state: 'imported', received: entry.received, startMs: entry.startMs, durationMs: entry.durationMs,
    timeOrigin: ['filename', 'metadata', 'modified', 'manual'].includes(entry.timeOrigin) ? entry.timeOrigin : 'received',
    error: '', folderId: '', parts: entry.parts, days: entry.days, organize: false,
    summarizedAt: typeof entry.summarizedAt === 'number' ? entry.summarizedAt : 0
  };
}

function history(records: ImportEntry[]): string {
  const document: History = { version: 1, records: records };
  return JSON.stringify(document);
}

export class ImportArchive {
  static exportHistory(ctx: common.Context): string {
    const out: ImportEntry[] = [];
    for (const record of ImportRecords.progress(ctx).reverse()) {
      if (settled(record)) {
        out.push(archived(record.entry));
      }
    }
    return history(out);
  }

  private static protectedGroups(ctx: common.Context): Set<string> {
    const groups = new Set<string>();
    for (const record of ImportRecords.progress(ctx)) {
      if (!settled(record) || record.entry.organize) groups.add(groupId(record.entry));
    }
    return groups;
  }

  static protectedFiles(ctx: common.Context): Set<string> {
    const files = new Set<string>();
    const groups = ImportArchive.protectedGroups(ctx);
    for (const record of ImportRecords.progress(ctx)) {
      if (groups.has(groupId(record.entry))) files.add('import-notes/' + record.entry.id + '.json');
    }
    return files;
  }

  static mergeHistory(ctx: common.Context, incoming: string): string {
    const keep: ImportEntry[] = [];
    const protectedIds = new Set<string>();
    const fingerprints = new Set<string>();
    const live = ImportRecords.progress(ctx);
    const groups = ImportArchive.protectedGroups(ctx);
    for (const record of live.reverse()) {
      if (groups.has(groupId(record.entry))) {
        keep.push(record.entry);
        protectedIds.add(record.entry.id);
        fingerprints.add(record.entry.fingerprint);
      }
    }
    for (const entry of ImportLibrary.parse(incoming)) {
      const clean = archived(entry);
      if (protectedIds.has(clean.id) || groups.has(groupId(clean)) || fingerprints.has(clean.fingerprint)) {
        continue;
      }
      keep.push(clean);
      fingerprints.add(clean.fingerprint);
    }
    return history(keep);
  }
}
