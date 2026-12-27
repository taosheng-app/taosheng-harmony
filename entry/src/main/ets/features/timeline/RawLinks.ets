import { DigestEvent } from '../../core/Digest';
import { TranscriptRow } from '../../core/SegmentStore';

/** 还原带来的原事件编号跨日唯一。本地整理使用本日行号，不把外部编号当行号。 */
export interface RawLink {
  day: string;
  event: DigestEvent;
}

export interface RawFooter {
  first?: RawLink;
  waiting: number;
  count: number;
}

export interface SpeechSpan {
  start: number;
  end: number;
  rows: TranscriptRow[];
}

export function eventIndex(events: DigestEvent[], from: number, to: number, origin?: number): number {
  if (origin) return events.findIndex(e => e.sourceEventId === origin);
  const same = events.findIndex(e => e.from === from && e.to === to);
  return same >= 0 ? same : events.findIndex(e => e.from === from);
}

export function eventLines(event: DigestEvent, rows: TranscriptRow[]): TranscriptRow[] {
  if (event.sourceEventId && rows.some(r => r.sourceEventId !== undefined)) {
    return rows.filter(r => r.sourceEventId === event.sourceEventId);
  }
  if (event.from > 0 && event.to >= event.from && event.to <= rows.length) return rows.slice(event.from - 1, event.to);
  return [];
}

export class RawLinks {
  private byRow: Map<string, RawLink> = new Map();
  private pending: Set<string> = new Set();
  private direct: Map<string, Map<number, DigestEvent>> = new Map();

  constructor(day: string, yesterday: string, rows: TranscriptRow[], events: DigestEvent[],
    eligible: TranscriptRow[], read: (day: string) => DigestEvent[]) {
    this.index(day, events);
    for (const item of eligible) {
      if (!item.sourceEventId && !item.digestedAt && !item.importId) this.pending.add(item.id);
    }
    for (const row of rows) {
      const id = row.sourceEventId;
      if (!id) continue;
      let owner = day;
      let event = this.direct.get(day)?.get(id);
      if (!event) {
        owner = row.sourceEventDay || yesterday;
        if (!/^\d{4}-\d{2}-\d{2}$/.test(owner)) continue;
        if (!this.direct.has(owner)) {
          try { this.index(owner, read(owner)); } catch (_) { this.index(owner, []); }
        }
        event = this.direct.get(owner)?.get(id);
      }
      if (event) this.byRow.set(row.id, { day: owner, event: event });
    }
    for (const e of events) {
      for (let n = Math.max(0, e.from - 1); n < Math.min(rows.length, e.to); n++) {
        const row = rows[n];
        if (this.byRow.has(row.id) || (e.sourceEventId && row.sourceEventId !== undefined)) continue;
        if (e.startMs && e.startMs > row.startMs + row.durMs) continue;
        if (e.endMs && e.endMs < row.startMs) continue;
        this.byRow.set(row.id, { day: day, event: e });
      }
    }
  }

  private index(day: string, events: DigestEvent[]): void {
    const map: Map<number, DigestEvent> = new Map();
    for (const e of events) {
      if (e.sourceEventId) map.set(e.sourceEventId, e);
    }
    this.direct.set(day, map);
  }

  footer(rows: TranscriptRow[]): RawFooter {
    const seen: Set<string> = new Set();
    const result: RawFooter = { waiting: 0, count: 0 };
    for (const row of rows) {
      const link = this.byRow.get(row.id);
      if (link) {
        if (!result.first) result.first = link;
        const e = link.event;
        seen.add(e.sourceEventId ? 'source-' + e.sourceEventId : link.day + '-' + e.from + '-' + e.to);
      } else if (row.sourceEventId) seen.add('source-' + row.sourceEventId);
      else if (row.playbackDigest !== 1 && this.pending.has(row.id)) result.waiting++;
    }
    result.count = seen.size;
    return result;
  }
}

/** 一份导入录音一张卡。现场录音即使和导入时间重叠，也只与相邻的现场录音合并。 */
export function speechSpans(rows: TranscriptRow[]): SpeechSpan[] {
  const out: SpeechSpan[] = [];
  const imports: Map<string, SpeechSpan> = new Map();
  let live: SpeechSpan | undefined = undefined;
  const sorted = rows.slice().sort((a: TranscriptRow, b: TranscriptRow): number => a.startMs - b.startMs);
  for (const row of sorted) {
    if (!row.text.trim()) continue;
    const begin = Math.max(0, row.startMs);
    const end = begin + Math.max(0, row.durMs);
    const file = row.importId ?? '';
    let span: SpeechSpan | undefined = file ? imports.get(file) : live;
    const head = span?.rows[0];
    const held = head?.playbackDigest === 1 || row.playbackDigest === 1;
    const split = held && head && (head.playbackDigest !== row.playbackDigest ||
      (head.sourceSegment ?? head.id.split('#')[0]) !== (row.sourceSegment ?? row.id.split('#')[0]));
    if (!span || split || head?.cardKind !== row.cardKind || (!file && (!begin || !span.end || begin - span.end > 300000))) {
      span = { start: begin, end: end, rows: [] };
      if (file) imports.set(file, span);
      else live = span;
      out.push(span);
    }
    span.rows.push(row);
    span.end = Math.max(span.end, end);
  }
  return out;
}

/** 打开抽屉之后列表可能被重排。提交编辑或删除前必须仍然是原来的事件。 */
export function unchangedIndex(events: DigestEvent[], original: DigestEvent): number {
  const idx = eventIndex(events, original.from, original.to, original.sourceEventId);
  const next = events[idx];
  if (!next || next.sourceEventId !== original.sourceEventId || next.from !== original.from || next.to !== original.to ||
    next.title !== original.title || next.summary !== original.summary || next.editedAt !== original.editedAt ||
    next.topicId !== original.topicId || next.startMs !== original.startMs || next.endMs !== original.endMs ||
    JSON.stringify(next.points) !== JSON.stringify(original.points)) return -1;
  return idx;
}
