import { common } from '@kit.AbilityKit';
import { AppFlags, Settings } from './Settings';
import { DigestEvent, DigestItem } from './Digest';
import { MemoryStore, StoredItem } from './MemoryStore';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { Stars } from './Stars';
import { StarWatch } from './StarWatch';
import { localSlot } from './WallClock';

export interface ReviewWindow {
  first: string;
  day: string;
  start: number;
  end: number;
  label: string;
}

export function reviewWindow(day: string, time: string = AppFlags.autoDiaryAt): ReviewWindow {
  if (!/^\d{4}-\d\d-\d\d$/.test(day)) throw new Error('review_day');
  const parts = day.split('-');
  const anchor = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]), 12).getTime();
  if (SegmentStore.dayOf(anchor) !== day) throw new Error('review_day');
  const minutes = Settings.clockMin(time);
  if (minutes < 0) throw new Error('review_time');
  const start = localSlot(anchor, minutes, -1);
  const end = localSlot(anchor, minutes);
  const first = SegmentStore.dayOf(start);
  return { first: first, day: day, start: start, end: end, label: `${first} ${time} – ${day} ${time}` };
}

export function inReview(scope: ReviewWindow, at: number): boolean {
  return at > scope.start && at <= scope.end;
}

export interface ReviewSource {
  day: string;
  number: number;
  from: number;
  start?: number;
}

export interface ReviewMaterial {
  sources: ReviewSource[];
  events: DigestEvent[];
  items: DigestItem[];
  follow: string[];
  count: number;
}

interface EventRef {
  at: number;
  include: boolean;
}

/** 事件按开始时刻归属，关联的提取项跟随事件。既支持恢复后的安卓 id，也支持本机原话行号。 */
export function reviewMaterial(ctx: common.Context, scope: ReviewWindow): ReviewMaterial {
  const stars = Stars.load(ctx);
  const result: ReviewMaterial = { sources: [], events: [], items: [], follow: [], count: 0 };
  const source = new Map<number, EventRef>();
  const byRow = new Map<string, EventRef>();
  for (const day of [scope.first, scope.day]) {
    const rows = MemoryStore.transcripts(ctx, day).slice().sort((a: TranscriptRow, b: TranscriptRow) => a.startMs - b.startMs);
    for (const row of rows) {
      const allow = !row.importId && row.playbackDigest !== 1;
      byRow.set(row.id, { at: row.startMs, include: allow });
      if (allow && inReview(scope, row.startMs)) result.count++;
    }
    const events = MemoryStore.loadDay(ctx, day, true).events;
    for (let index = 0; index < events.length; index++) {
      const e = events[index];
      const at = e.startMs || rows[e.from - 1]?.startMs || e.createdAt || 0;
      const show = e.scene !== '媒体' || Stars.has(stars, day, e.from, e.to);
      const entry: EventRef = { at: at, include: show };
      if (e.sourceEventId) source.set(e.sourceEventId, entry);
      if (e.from >= 1 && e.to >= e.from) {
        for (let i = e.from - 1; i < Math.min(rows.length, e.to); i++) {
          const row = rows[i];
          if (row.sourceEventId && e.sourceEventId !== row.sourceEventId) continue;
          if (!row.importId && row.playbackDigest !== 1) byRow.set(row.id, entry);
        }
      }
      if (show && inReview(scope, at)) {
        result.events.push(e);
        result.sources.push({ day: day, number: index + 1, from: e.from, start: e.startMs });
      }
    }
  }
  const state = MemoryStore.loadState(ctx);
  const excluded = new Set<string>(state.hidden.concat(state.ignored));
  const items = MemoryStore.loadItems(ctx, true).filter((item: StoredItem): boolean => {
    if (excluded.has(item.id)) return false;
    const ref = item.sourceEventId ? source.get(item.sourceEventId) : item.rowId ? byRow.get(item.rowId) : undefined;
    if (ref) return ref.include && inReview(scope, ref.at);
    if (item.sourceEventId) return false;
    return inReview(scope, item.createdAt);
  }).sort((a: StoredItem, b: StoredItem) => a.createdAt - b.createdAt);
  for (const it of items) {
    result.items.push({ category: it.category, kind: it.kind, content: it.content, due: it.due, who: it.who });
  }
  for (const alert of StarWatch.due(ctx, Math.min(scope.end, Date.now()), true)) {
    if (alert.pending.length && alert.rec.title.trim()) result.follow.push(alert.rec.title);
    if (result.follow.length >= 10) break;
  }
  return result;
}
