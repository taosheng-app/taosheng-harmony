import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { SegmentStore, PendingJob, TranscriptRow } from '../SegmentStore';
import { AtomicFile } from '../AtomicFile';
import { AsrQueue } from '../AsrQueue';
import { clipId, clipPolicy } from './ClipPolicy';

export interface HeldClip {
  id: string;
  day: string;
  start: number;
  duration: number;
  path: string;
}

function validDay(day: string): boolean {
  return /^\d{4}-\d\d-\d\d$/.test(day);
}

function heldOn(ctx: common.Context, day: string): HeldClip[] {
  if (!validDay(day)) return [];
  const dir = ctx.filesDir + '/segments/' + day;
  if (!fileIo.accessSync(dir)) return [];
  const list: HeldClip[] = [];
  for (const name of fileIo.listFileSync(dir)) {
    if (!name.startsWith('hold-')) continue;
    const match = /^hold-[1-9]\d{0,8}-\d\d-\d\d-\d\d-\d{2,3}_(\d{12,15})_(\d+)\.wav$/.exec(name);
    if (!match) continue;
    const path = dir + '/' + name;
    const duration = SegmentStore.readWavDurationMs(path);
    if (duration > 0) list.push({ id: day + '_' + match[1] + '_' + match[2], day: day,
      start: Number(match[1]), duration: duration, path: path });
  }
  return list;
}

export class PlaybackReview {
  static list(ctx: common.Context, day: string): HeldClip[] {
    const clips = heldOn(ctx, day);
    if (!clips.length) return [];
    const jobs = SegmentStore.loadPending(ctx);
    if (!SegmentStore.pendingReadable(ctx)) throw new Error('pending');
    const existing = new Set<string>();
    for (const job of jobs) existing.add(job.id);
    for (const failed of AsrQueue.readFailed(ctx)) existing.add(failed.id);
    for (const row of SegmentStore.loadTranscripts(ctx, day, true)) existing.add(clipId(row));
    return clips.filter((clip: HeldClip): boolean => !existing.has(clip.id))
      .sort((a: HeldClip, b: HeldClip): number => b.start - a.start);
  }

  /** 明确选择后只排本机任务。二次点击、页面过期和篡改路径都不能再入队。 */
  static queue(ctx: common.Context, day: string, id: string, pending: PendingJob[]): boolean {
    if (pending.some((j: PendingJob): boolean => j.id === id)) return false;
    try {
      const clip = PlaybackReview.list(ctx, day).find((c: HeldClip): boolean => c.id === id);
      if (!clip || !clipPolicy(clip.path).skip) return false;
      const current = SegmentStore.loadPending(ctx);
      if (!SegmentStore.pendingReadable(ctx) || current.length !== pending.length ||
        current.some((j: PendingJob): boolean => !pending.some((p: PendingJob): boolean =>
          p.id === j.id && p.path === j.path))) return false;
      const job: PendingJob = { id: clip.id, day: day, source: 'local', startMs: clip.start, path: clip.path,
        attempts: 0, spkName: '', spkScore: 0, overlap: true };
      if (!SegmentStore.savePending(ctx, pending.concat([job]))) return false;
      pending.push(job);
      return true;
    } catch (_) {
      return false;
    }
  }

  /** 仅改这一段的整理决定。重新读取文件，拒绝替换用户后来编辑或删除的句子。 */
  static approve(ctx: common.Context, rows: TranscriptRow[]): boolean {
    if (!rows.length || !validDay(rows[0].day)) return false;
    const day = rows[0].day;
    const key = clipId(rows[0]);
    const expected = new Map<string, string>();
    for (const row of rows) {
      if (row.day !== day || row.playbackDigest !== 1 || clipId(row) !== key) return false;
      expected.set(row.id, row.text);
    }
    const path = ctx.filesDir + '/transcripts/' + day + '.jsonl';
    try {
      const lines = AtomicFile.readText(path).split('\n');
      for (let i = 0; i < lines.length; i++) {
        if (!lines[i].trim()) continue;
        const current = JSON.parse(lines[i]) as TranscriptRow;
        if (clipId(current) !== key) continue;
        if (current.playbackDigest !== 1 || expected.get(current.id) !== current.text) return false;
        expected.delete(current.id);
        current.playbackDigest = 2;
        lines[i] = JSON.stringify(current);
      }
      if (expected.size) return false;
      AtomicFile.writeText(path, lines.join('\n'));
      SegmentStore.dropTranscriptCache(day);
      return true;
    } catch (_) {
      return false;
    }
  }

  /** 无转写的原声也必须进入隐私删除范围。完成补转后交给有原话的删除路径。 */
  static range(ctx: common.Context, from: number, until: number, remove: boolean): HeldClip[] {
    const root = ctx.filesDir + '/segments';
    const hit: HeldClip[] = [];
    if (!fileIo.accessSync(root)) return hit;
    for (const day of fileIo.listFileSync(root)) {
      if (!validDay(day)) continue;
      const d = new Date(day + 'T00:00:00').getTime();
      if (d > until + 86400000 || d + 172800000 < from) continue;
      const clips = heldOn(ctx, day).filter((clip: HeldClip): boolean =>
        clip.start <= until && clip.start + clip.duration > from);
      if (!clips.length) continue;
      const written = new Set<string>();
      for (const row of SegmentStore.loadTranscripts(ctx, day, true)) written.add(clipId(row));
      for (const clip of clips) {
        if (written.has(clip.id)) continue;
        if (remove && fileIo.accessSync(clip.path)) {
          SegmentStore.markPrivacyDeleted(ctx, [clip.id]);
          fileIo.unlinkSync(clip.path);
        }
        hit.push(clip);
      }
    }
    return hit;
  }
}
