import { DigestEvent } from './Digest';
import { TranscriptRow } from './SegmentStore';

/**
 * 事件成员与起止坐标分开。参考 JollyX 的社区修复 f0ccbf7。
 * 一天只建一次索引。精确成员缺失时不扩大到整段，避免错连已被删除的原话。
 */
export class EventRows {
  private rows: TranscriptRow[];
  private legacyTopic?: (id: number, rows: TranscriptRow[]) => TranscriptRow[];
  private byId: Map<string, TranscriptRow> = new Map();
  private restored: Map<number, TranscriptRow[]> = new Map();

  constructor(rows: TranscriptRow[], legacyTopic?: (id: number, rows: TranscriptRow[]) => TranscriptRow[]) {
    this.legacyTopic = legacyTopic;
    this.rows = rows;
    for (const row of rows) {
      this.byId.set(row.id, row);
      if (!row.sourceEventId) continue;
      const group = this.restored.get(row.sourceEventId) ?? [];
      group.push(row);
      this.restored.set(row.sourceEventId, group);
    }
  }

  lines(event: DigestEvent): TranscriptRow[] {
    if (event.sourceEventId) return this.restored.get(event.sourceEventId) ?? [];
    if (event.rowIds !== undefined) {
      const selected: TranscriptRow[] = [];
      if (Array.isArray(event.rowIds)) {
        for (const id of event.rowIds) {
          const row = this.byId.get(id);
          if (row) selected.push(row);
        }
      }
      return selected;
    }
    const range = event.from > 0 && event.to >= event.from && event.to <= this.rows.length ?
      this.rows.slice(event.from - 1, event.to) : [];
    return event.topicId && this.legacyTopic ? this.legacyTopic(event.topicId, range) : range;
  }

  /** 自动整理只覆盖已说完的部分。跨越本次边界的旧事件等下轮整体替换。 */
  deferred(previous: DigestEvent[], ready: string[]): DigestEvent[] {
    const covered = new Set<string>(ready);
    const keep: DigestEvent[] = [];
    for (const event of previous) {
      if (event.topicId) continue;
      const members = this.lines(event);
      const included = members.filter((row: TranscriptRow) => covered.has(row.id)).length;
      if (!included) keep.push(event);
      else if (included < members.length) throw new Error('部分原话尚未就绪，已保留原整理');
    }
    return keep;
  }

  ids(events: DigestEvent[]): Set<string> {
    const ids = new Set<string>();
    for (const event of events) {
      for (const row of this.lines(event)) ids.add(row.id);
    }
    return ids;
  }
}

export function eventLines(event: DigestEvent, rows: TranscriptRow[]): TranscriptRow[] {
  return new EventRows(rows).lines(event);
}
