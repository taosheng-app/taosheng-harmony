import { playbackAction } from './PlaybackRules';
import { PendingJob, TranscriptRow } from '../SegmentStore';

export interface ClipPolicy {
  millis: number;
  digest: number;
  skip: boolean;
}

// WAV 和当时的决定一次改名落盘。保留原有 _时间_序号.wav 后缀，索引、清理和旧录音仍可共用。
export function clipPrefix(mode: string, duration: number, millis: number): string {
  const ms = Math.min(duration, Math.round(millis));
  if (!(ms > 0)) return '';
  const action = playbackAction(mode, duration, ms);
  const type = action.skip ? 'hold' : action.review ? 'text' : action.audible ? 'pass' : 'part';
  return `${type}-${ms}-`;
}

export function clipPolicy(path: string): ClipPolicy {
  const match = /^(hold|text|pass|part)-([1-9]\d{0,8})-/.exec(path.substring(path.lastIndexOf('/') + 1));
  if (!match) return { millis: 0, digest: 0, skip: false };
  const kind = match[1];
  return { millis: Number(match[2]), digest: kind === 'pass' ? 2 : kind === 'part' ? 0 : 1, skip: kind === 'hold' };
}

export function applyPlayback(job: PendingJob, rows: TranscriptRow[], duration: number): void {
  if (job.importId || !rows.length) return;
  const policy = clipPolicy(job.path);
  if (!policy.millis) return;
  for (const row of rows) {
    row.playbackMillis = policy.millis;
    row.playbackDigest = policy.digest;
    row.sourceStart = job.startMs;
    row.sourceEnd = job.startMs + duration;
    if (policy.digest > 0) {
      row.spkName = '外放';
      row.spkTag = '';
      row.spkProfile = '';
      row.spkScore = 0;
      row.overlap = true;
    }
  }
}

export function clipId(row: TranscriptRow): string {
  return row.sourceSegment ? 'source:' + row.sourceSegment : row.id.split('#')[0];
}
