import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { AudioProtection, calendarDay } from './AudioProtection';
import { FileUse } from './FileUse';
import { MemoryStore } from './MemoryStore';
import { Privacy, PrivacyPreview, PrivacyResult } from './Privacy';
import { SegmentStore, TranscriptRow } from './SegmentStore';

export interface RecordReview {
  from: number;
  until: number;
  preview: PrivacyPreview;
  versions: string[];
}

function version(path: string): string {
  AtomicFile.recover(path);
  if (!fileIo.accessSync(path)) {
    if (fileIo.accessSync(path + '.bak')) {
      throw new Error('record_unavailable');
    }
    return path;
  }
  const stat = fileIo.lstatSync(path);
  if (stat.isSymbolicLink() || !stat.isFile()) {
    throw new Error('invalid_record_file');
  }
  return `${path}:${stat.ino}:${stat.mtimeNs ?? stat.mtime}:${stat.size}`;
}

/** 清除记录是单独的不可撤销操作，永远不由清除缓存、录音保留策略或后台调度调用。 */
export class RecordCleanup {
  static review(ctx: common.Context, from: number, until: number): RecordReview {
    if (FileUse.busy() || !Number.isFinite(from) || !Number.isFinite(until) || from <= 0 || until < from) {
      throw new Error('invalid_review');
    }
    const guard = new AudioProtection(ctx, true);
    const versions: string[] = [version(ctx.filesDir + '/stars.json'), version(ctx.filesDir + '/marks.json'),
      version(ctx.filesDir + '/topics.json')];
    const days = MemoryStore.allDays(ctx);
    for (const day of days) {
      if (calendarDay(day) <= 0) {
        throw new Error('invalid_day');
      }
      const rows = SegmentStore.loadTranscripts(ctx, day);
      if (!rows.some((r: TranscriptRow) => Privacy.hit(r, from, until))) {
        continue;
      }
      const transcripts = `${ctx.filesDir}/transcripts/${day}.jsonl`;
      const digest = `${ctx.filesDir}/digest/${day}.json`;
      versions.push(version(transcripts), version(digest));
      if (guard.inUse(day) || !guard.loadDay(ctx, day)) {
        throw new Error('pending_record');
      }
      if (fileIo.accessSync(digest)) {
        const data: Object = JSON.parse(AtomicFile.readText(digest)) as Object;
        if (!data || typeof data !== 'object' || Array.isArray(data)) {
          throw new Error('invalid_digest');
        }
      }
      for (const r of rows) {
        if (Privacy.hit(r, from, until) && guard.reserved(r.id, '')) {
          throw new Error('reserved_record');
        }
      }
    }
    const preview: PrivacyPreview = Privacy.previewRange(ctx, from, until, false);
    return { from: from, until: until, versions: versions, preview: preview };
  }

  static apply(ctx: common.Context, plan: RecordReview): PrivacyResult | undefined {
    const current = RecordCleanup.review(ctx, plan.from, plan.until);
    if (!plan.preview.lines || JSON.stringify(plan) !== JSON.stringify(current)) {
      return undefined;
    }
    return Privacy.deleteRange(ctx, plan.from, plan.until, false);
  }
}
