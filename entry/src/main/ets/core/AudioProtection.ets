import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { Stars, StarRec, StarSpan } from './Stars';

interface FailedJob {
  id: string;
  day?: string;
  path?: string;
}

export interface ProtectedDay {
  ids: Set<string>;
  stars: StarSpan[];
}

export function calendarDay(day: string): number {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) {
    return -1;
  }
  const parts = day.split('-');
  const start = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2])).getTime();
  return start > 0 && SegmentStore.dayOf(start) === day ? start : -1;
}

export function beforeCutoff(day: string, days: number, now: number): boolean {
  const start: number = calendarDay(day);
  const end = new Date(start);
  end.setDate(end.getDate() + 1);
  return start > 0 && Number.isInteger(days) && days >= 0 && now - end.getTime() >= days * 86400000;
}

function readOptional(path: string): string {
  const text: string = AtomicFile.readText(path);
  if (!text.trim() && (fileIo.accessSync(path) || fileIo.accessSync(path + '.bak'))) {
    throw new Error('invalid_cleanup_index');
  }
  return text;
}

/** 所有录音清理入口使用同一种保护规则。读取保护信息失败时停止，不能按空队列处理。 */
export class AudioProtection {
  private pending: Set<string> = new Set();
  private failed: Set<string> = new Set();
  private paths: Set<string> = new Set();
  private stars: StarRec[] = [];

  constructor(ctx: common.Context, keepStarred: boolean) {
    const jobs = SegmentStore.loadPending(ctx);
    if (!SegmentStore.pendingReadable(ctx)) {
      throw new Error('pending_unreadable');
    }
    for (const job of jobs) {
      if (calendarDay(job.day) < 0 || !job.path) {
        throw new Error('pending_missing_day');
      }
      this.pending.add(job.day);
      this.paths.add(job.path);
    }
    const text: string = readOptional(`${ctx.filesDir}/asr_failed.jsonl`);
    for (const line of text.split('\n')) {
      if (line.trim()) {
        const job: FailedJob = JSON.parse(line) as FailedJob;
        if (!job || typeof job.id !== 'string' || !job.id) {
          throw new Error('invalid_failed_job');
        }
        this.failed.add(job.id.split('#')[0]);
        if (job.path) {
          this.paths.add(job.path);
        }
      }
    }
    if (keepStarred) {
      const raw: string = readOptional(`${ctx.filesDir}/stars.json`);
      if (raw) {
        this.stars = JSON.parse(raw) as StarRec[];
        if (!Array.isArray(this.stars) || !this.stars.every((r: StarRec) =>
          !!r && calendarDay(r.day) > 0 && Number.isInteger(r.from) && Number.isInteger(r.to) &&
          r.from >= 1 && r.to >= r.from)) {
          throw new Error('invalid_stars');
        }
      }
    }
  }

  inUse(day: string): boolean {
    return this.pending.has(day);
  }

  reserved(id: string, path: string): boolean {
    return this.failed.has(id.split('#')[0]) || this.paths.has(path);
  }

  sessionProtected(day: string, path: string): boolean {
    return this.inUse(day) || this.paths.has(path) || Stars.listOf(this.stars, day).length > 0;
  }

  /** 验证原文按行存在。一次读取不完整时不给出任何可删除的段。 */
  loadDay(ctx: common.Context, day: string): ProtectedDay | undefined {
    if (this.pending.has(day) || calendarDay(day) < 0) {
      return undefined;
    }
    const text = AtomicFile.readText(`${ctx.filesDir}/transcripts/${day}.jsonl`);
    const ids: Set<string> = new Set();
    const rows: TranscriptRow[] = [];
    for (const line of text.split('\n')) {
      if (!line.trim()) {
        continue;
      }
      const row: TranscriptRow = JSON.parse(line) as TranscriptRow;
      if (!row || !row.id || typeof row.id !== 'string' || row.day !== day ||
        !Number.isFinite(row.startMs) || !Number.isFinite(row.durMs) || typeof row.text !== 'string') {
        throw new Error('invalid_transcript_for_cleanup');
      }
      if (row.text.trim()) {
        ids.add(row.id.split('#')[0]);
      }
      rows.push(row);
    }
    if (ids.size === 0 || Stars.listOf(this.stars, day).some((s: StarRec) => s.to > rows.length)) {
      return undefined;
    }
    rows.sort((a: TranscriptRow, b: TranscriptRow): number => a.startMs - b.startMs);
    return { ids: ids, stars: Stars.spansOf(day, this.stars, rows) };
  }

  /** 0 表示保留，1 表示可清理，2 表示命中重点。 */
  eligible(info: ProtectedDay, path: string, day: string, name: string, size: number): number {
    const m = /^\d{2}-\d{2}-\d{2}-\d{2,3}_(\d+)_(\d+)\.wav$/.exec(name);
    if (!m || size <= 44 || this.paths.has(path)) {
      return 0;
    }
    const id: string = day + '_' + m[1] + '_' + m[2];
    const start: number = Number(m[1]);
    if (!Number.isSafeInteger(start) || start <= 0 || !info.ids.has(id) || this.failed.has(id)) {
      return 0;
    }
    const end: number = start + Math.max(1, Math.ceil((size - 44) / 32));
    return Stars.covers(info.stars, start, end) ? 2 : 1;
  }
}
