import { MarkRec, Marks } from './Marks';
import { TranscriptRow } from './SegmentStore';

function pad(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

/** 先在完整原话中定位，再按原话 ID 过滤。整理窗口始终不参与定位。 */
export class LineMarks {
  readonly byRow: Map<string, MarkRec[]> = new Map();
  readonly byMark: Map<string, TranscriptRow> = new Map();
  readonly dayMarks: MarkRec[] = [];

  constructor(marks: MarkRec[], rows: TranscriptRow[], day: string) {
    const bounds = Marks.dayBounds(day);
    let end = bounds[1];
    for (const r of rows) {
      if (r.day === day) end = Math.max(end, r.startMs + r.durMs + 10001);
    }
    for (const m of marks) {
      if (m.at < bounds[0] || m.at >= end) continue;
      if (m.at < bounds[1]) this.dayMarks.push(m);
      const row = LineMarks.match(m, rows);
      if (!row) continue;
      this.byMark.set(LineMarks.key(m), row);
      const list: MarkRec[] = this.byRow.get(row.id) ?? [];
      list.push(m);
      this.byRow.set(row.id, list);
    }
    this.dayMarks.sort((a: MarkRec, b: MarkRec) => b.at - a.at || b.id - a.id);
    this.byRow.forEach((list: MarkRec[]) => {
      list.sort((a: MarkRec, b: MarkRec) => a.at - b.at || a.id - b.id);
    });
  }

  static key(m: MarkRec): string {
    return String(m.topicId || 0) + ':' + m.id;
  }

  static segment(r: TranscriptRow): string {
    return r.sourceSegment ? String(r.sourceSegment) : r.id.split('#')[0];
  }

  static source(r: TranscriptRow, exact: boolean): string {
    const line = r.sourceSegment && r.id.startsWith('o_') ? r.id.split('_')[1] : r.id;
    return (exact ? 'Line#' : 'Playback#') + LineMarks.segment(r) + (exact ? '#' + line : '');
  }

  private static newer(a: TranscriptRow, b: TranscriptRow): boolean {
    if (a.startMs !== b.startMs) return a.startMs > b.startMs;
    const ai = Number(a.id.replace(/^.*\D/, ''));
    const bi = Number(b.id.replace(/^.*\D/, ''));
    return ai === bi ? a.id > b.id : ai > bi;
  }

  static match(m: MarkRec, rows: TranscriptRow[]): TranscriptRow | undefined {
    const line = m.source.startsWith('Line#');
    const playback = m.source === 'Playback' || m.source.startsWith('Playback#');
    const segment = line || m.source.startsWith('Playback#') ? m.source.split('#')[1] : '';
    let covered: TranscriptRow | undefined;
    let prior: TranscriptRow | undefined;
    let lastEnd = m.at - 10000;
    for (const r of rows) {
      if (r.startMs > m.at || (segment && LineMarks.segment(r) !== segment)) continue;
      if (!line && !playback && r.importId) continue;
      if (line && m.at === r.startMs && m.source === LineMarks.source(r, true)) return r;
      const end = r.startMs + r.durMs;
      if (m.at < end) {
        if (!covered || LineMarks.newer(r, covered)) covered = r;
      } else if (!line && end >= lastEnd && (end > lastEnd || !prior || LineMarks.newer(r, prior))) {
        prior = r;
        lastEnd = end;
      }
    }
    return covered ?? prior;
  }

  static clock(at: number): string {
    const d = new Date(at);
    return pad(d.getHours()) + ':' + pad(d.getMinutes()) + ':' + pad(d.getSeconds());
  }

  static iso(at: number): string {
    const offset = -new Date(at).getTimezoneOffset();
    const abs = Math.abs(offset);
    return Marks.dayOf(at) + 'T' + LineMarks.clock(at) + (offset >= 0 ? '+' : '-') +
      pad(Math.floor(abs / 60)) + ':' + pad(abs % 60);
  }

  /** 人工备注不拼进导出的原话。 */
  static prefix(marks: MarkRec[]): string {
    return marks.map((m: MarkRec) => '📍标记 M' + m.id + ' ' + LineMarks.clock(m.at) + ' · ').join('');
  }

  static suffix(marks: MarkRec[]): string {
    return marks.map((m: MarkRec) => ' · 📍标记 M' + m.id + ' ' + LineMarks.iso(m.at)).join('');
  }
}
