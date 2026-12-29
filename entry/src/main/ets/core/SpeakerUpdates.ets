import { common } from '@kit.AbilityKit';
import { AtomicFile } from './AtomicFile';
import { SegmentStore, TranscriptRow } from './SegmentStore';

/** Worker 只返回判人结果，不能把运行前的转写快照覆盖到仍在录音的日期。 */
export interface SpeakerUpdate {
  id: string;
  at: number;
  startMs: number;
  durMs: number;
  spkTag?: string;
  spkName: string;
  spkProfile?: string;
  spkScore: number;
}

export interface SpeakerBatch {
  msgType: string;
  day: string;
  updates: SpeakerUpdate[];
}

export interface AppliedSpeakers {
  rows: number;
  named: number;
}

export function skipProfile(r: TranscriptRow): boolean {
  return r.spkManual === true || r.spkNotMe === true || r.spkName === '外放' || !!r.playbackDigest;
}

export function speakerBatch(day: string, rows: TranscriptRow[]): SpeakerBatch {
  const updates: SpeakerUpdate[] = [];
  for (const r of rows) {
    if (skipProfile(r)) {
      continue;
    }
    updates.push({
      id: r.id, at: r.at, startMs: r.startMs, durMs: r.durMs, spkTag: r.spkTag,
      spkName: r.spkName, spkProfile: r.spkProfile, spkScore: r.spkScore,
    });
  }
  return { msgType: 'speakerBatch', day: day, updates: updates };
}

/** 在主线程与追加转写、手动修改共用一个写入顺序。先完整校验，再备份并原子替换。 */
export function applySpeakers(ctx: common.Context, batch: SpeakerBatch): AppliedSpeakers {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(batch.day)) {
    throw new Error('invalid_day');
  }
  const path: string = `${ctx.filesDir}/transcripts/${batch.day}.jsonl`;
  const source = AtomicFile.readText(path);
  const lines = source.split('\n');
  const changes: Map<string, SpeakerUpdate> = new Map();
  for (const item of batch.updates) {
    if (!item.id || changes.has(item.id) || typeof item.spkName !== 'string' || !Number.isFinite(item.spkScore)) {
      throw new Error('invalid_speaker_update');
    }
    changes.set(item.id, item);
  }
  const seen: Set<string> = new Set();
  let dirty: boolean = false;
  const result: AppliedSpeakers = { rows: 0, named: 0 };
  for (let i = 0; i < lines.length; i++) {
    if (!lines[i].trim()) {
      continue;
    }
    const row: TranscriptRow = JSON.parse(lines[i]) as TranscriptRow;
    if (!row || typeof row.id !== 'string' || !row.id || seen.has(row.id)) {
      throw new Error('invalid_transcript');
    }
    seen.add(row.id);
    const item: SpeakerUpdate | undefined = changes.get(row.id);
    if (!item || skipProfile(row) || row.at !== item.at || row.startMs !== item.startMs ||
      row.durMs !== item.durMs || row.spkTag !== item.spkTag) {
      continue;
    }
    result.rows++;
    if (item.spkName !== '') {
      result.named++;
    }
    if (row.spkScore === item.spkScore && row.spkName === item.spkName && row.spkProfile === item.spkProfile) {
      continue;
    }
    row.spkName = item.spkName;
    row.spkScore = item.spkScore;
    row.spkProfile = item.spkProfile;
    lines[i] = JSON.stringify(row);
    dirty = true;
  }
  if (dirty) {
    AtomicFile.writeText(path + '.rejudge.bak', source);
    AtomicFile.writeText(path, lines.join('\n'));
    SegmentStore.dropTranscriptCache(batch.day);
  }
  return result;
}
