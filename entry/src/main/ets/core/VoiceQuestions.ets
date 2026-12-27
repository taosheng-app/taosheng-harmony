import { common } from '@kit.AbilityKit';
import { Labels } from './Labels';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { coopTick } from './Coop';

export interface VoiceQuestion {
  day: string;
  id: string;
  path: string;
  text: string;
  start: number;
  duration: number;
}

/** 只核对单人、原声仍在、未经用户确认的句子。一个答案只修改当前这句。 */
export function reviewable(row: TranscriptRow): boolean {
  return !row.spkManual && !row.spkNotMe && !row.overlap && !row.importId && !row.playbackDigest &&
    !row.playbackMillis && !row.splitOf && !row.autoJoin && (!row.spkName || row.spkName === '我') &&
    row.durMs >= 2000 && row.durMs <= 15000 && !!row.text.trim() && /_\d+_\d+$/.test(row.id);
}

export async function voiceQuestions(ctx: common.Context, current: () => boolean): Promise<VoiceQuestion[]> {
  const found: VoiceQuestion[] = [];
  const now = new Date();
  for (let ago = 0; ago < 7 && found.length < 12; ago++) {
    await coopTick();
    if (!current()) return [];
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - ago);
    const day = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    const segments = Labels.segIndex(ctx, day);
    if (!segments.size) continue;
    const rows = SegmentStore.loadTranscripts(ctx, day);
    for (let i = rows.length - 1; i >= 0 && found.length < 12; i--) {
      const row = rows[i];
      if (!reviewable(row)) continue;
      const parts = row.id.split('_');
      const path = segments.get(parts.slice(-2).join('_'));
      if (!path) continue;
      found.push({ day: day, id: row.id, path: path, text: row.text,
        start: row.startMs, duration: row.durMs });
    }
  }
  return found;
}

export function answerVoice(ctx: common.Context, q: VoiceQuestion, me: boolean): boolean {
  const row = SegmentStore.loadTranscripts(ctx, q.day).find((r: TranscriptRow) => r.id === q.id);
  if (!row || !reviewable(row) || row.text !== q.text || row.startMs !== q.start ||
    row.durMs !== q.duration || Labels.segPath(ctx, q.day, q.id) !== q.path) return false;
  if (!me) return Labels.clearIdentity(ctx, q.day, q.id, true, true);
  return Labels.mark(ctx, q.day, q.id, '我', -1, -1, false, true, false).ok;
}
