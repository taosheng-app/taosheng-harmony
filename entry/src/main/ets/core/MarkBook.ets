import { common } from '@kit.AbilityKit';
import { Marks, MarkRec } from './Marks';
import { Topic, TopicMark } from './Topic';
import { TranscriptRow, SegmentStore } from './SegmentStore';
import { LineMarks } from './LineMarks';

/** 日常和专题共享视图，分别持久化。专题标记不混入日常整理。 */
export class MarkBook {
  static topicMark(id: number, m: TopicMark): MarkRec {
    return { id: m.id || m.at * 1000, at: m.at, source: 'Topic', createdAt: m.at, topicId: id,
      beforeMs: m.beforeMs || 120000, afterMs: m.afterMs || 60000, label: m.label || '' };
  }

  static record(ctx: common.Context, topicId: number, at: number): MarkRec | undefined {
    if (topicId <= 0) return Marks.add(ctx, at, '', 'Recording');
    const m = Topic.addMark(ctx, topicId, at);
    return m ? MarkBook.topicMark(topicId, m) : undefined;
  }

  static playback(ctx: common.Context, r: TranscriptRow, path: string, position: number): MarkRec | undefined {
    if (!path || SegmentStore.findSegment(ctx, r) !== path || !Number.isFinite(position) || position < 0) return undefined;
    const parts = r.id.split('#')[0].split('_');
    const start = r.sourceStart || Number(parts[parts.length - 2]);
    if (!(start > 0)) return undefined;
    const at = Marks.playbackAt(start, position, SegmentStore.readWavDurationMs(path));
    return Marks.add(ctx, at, '', LineMarks.source(r, false));
  }

  static all(ctx: common.Context, strict: boolean = false): MarkRec[] {
    const marks = Marks.load(ctx, strict);
    const old = marks.filter((m: MarkRec) => m.source === 'Topic');
    for (const t of Topic.load(ctx, strict)) {
      for (const tm of t.marks) {
        const m = MarkBook.topicMark(t.id, tm);
        // 旧版安卓备份曾同时写入两个文件。只显示一次，保留原备注。
        const i = old.findIndex((a: MarkRec) => a.at === m.at);
        if (i >= 0) {
          const paired = old.splice(i, 1)[0];
          m.legacyId = paired.id;
          m.label = paired.label;
          marks.splice(marks.indexOf(paired), 1);
        }
        marks.push(m);
      }
    }
    return marks;
  }

  static index(ctx: common.Context, day: string, rows: TranscriptRow[], strict: boolean = false): LineMarks {
    const marks = MarkBook.all(ctx, strict);
    if (marks.length === 0) return new LineMarks([], [], day);
    const bounds = Marks.dayBounds(day);
    let all = rows;
    if (marks.some((m: MarkRec) => m.at >= bounds[0] && m.at < bounds[0] + 3600000)) {
      all = all.concat(SegmentStore.loadTranscripts(ctx, Marks.dayOf(bounds[0] - 1), strict));
    }
    if (rows.some((r: TranscriptRow) => r.startMs + r.durMs + 10000 >= bounds[1]) &&
      marks.some((m: MarkRec) => m.at >= bounds[1] && m.at < bounds[1] + 3600000)) {
      all = all.concat(SegmentStore.loadTranscripts(ctx, Marks.dayOf(bounds[1]), strict));
    }
    return new LineMarks(marks, all, day);
  }

  static note(ctx: common.Context, m: MarkRec, text: string): boolean {
    if (m.legacyId) return Marks.setLabel(ctx, m.legacyId, text);
    return m.topicId ? Topic.changeMark(ctx, m.topicId, m.at, m.id, text) : Marks.setLabel(ctx, m.id, text);
  }

  /** 先按完整时间线固定归属，避免删掉首日原话后把跨夜的标记重新匹配到另一句。 */
  static forRows(ctx: common.Context, day: string, rows: TranscriptRow[], mask: boolean[]): MarkRec[] {
    const index = MarkBook.index(ctx, day, rows, true);
    const selected: MarkRec[] = [];
    rows.forEach((row: TranscriptRow, i: number) => {
      if (mask[i]) {
        for (const m of index.byRow.get(row.id) ?? []) selected.push(m);
      }
    });
    return selected;
  }

  static forget(ctx: common.Context, from: number, until: number): number {
    let n = 0;
    for (const m of MarkBook.all(ctx)) {
      if (m.at >= from && m.at < until && MarkBook.remove(ctx, m)) n++;
    }
    return n;
  }

  static remove(ctx: common.Context, m: MarkRec): boolean {
    if (!m.topicId) return Marks.remove(ctx, m.id);
    if (m.legacyId && !Marks.remove(ctx, m.legacyId)) return false;
    return Topic.unmark(ctx, m.topicId, m.at, m.id);
  }
}
