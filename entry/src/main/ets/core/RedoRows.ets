import { AsrRouter } from './AsrRouter';
import { AsrResult, AsrSegment } from './CloudAsr';
import { AudioPrep } from './AudioPrep';
import { TranscriptRow } from './SegmentStore';
import { ShortLines } from './ShortLines';

export interface RedoPart {
  base: string;
  startMs: number;
  rows: TranscriptRow[];
}

function overlapLen(a: number, b: number, c: number, d: number): number {
  return Math.max(0, Math.min(b, d) - Math.max(a, c));
}

function endOf(r: TranscriptRow): number {
  return r.startMs + (r.durMs > 0 ? r.durMs : 1000);
}

export class RedoRows {
  /** 拆句共用一个 wav：`<base>#3` 的 base 是前面那段。 */
  static baseOf(id: string): string {
    const i: number = id.indexOf('#');
    return i > 0 ? id.substring(0, i) : id;
  }

  /** 按录音段（base id）分组：一段 wav 可能被拆成好几行原话。 */
  static partsOf(rows: TranscriptRow[]): RedoPart[] {
    const out: RedoPart[] = [];
    const idx: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < rows.length; i++) {
      const base: string = RedoRows.baseOf(rows[i].id);
      const at: number | undefined = idx.get(base);
      if (at === undefined) {
        idx.set(base, out.length);
        // 多句录音的第一句可能在若干秒后才开始。以文件的起始毫秒为准，避免每重做一次就偏移一次。
        const match = /^\d{4}-\d\d-\d\d_(\d{12,14})_\d+$/.exec(base);
        const anchor: number = match === null ? rows[i].startMs : Number(match[1]);
        out.push({ base: base, startMs: anchor, rows: [rows[i]] });
      } else {
        out[at].rows.push(rows[i]);
        if (rows[i].startMs < out[at].startMs) {
          out[at].startMs = rows[i].startMs;
        }
      }
    }
    return out;
  }

  /**
   * 重新转写一段后生成新的原话行。分句沿用录制链路的规矩：一段一句就用 base id，
   * 多句用 `base#n`。说话人/峰值电平按时间重叠从旧行继承（重转写不该把「谁说的」弄丢）。
   */
  static build(day: string, base: string, partStart: number, oldRows: TranscriptRow[],
    res: AsrResult): TranscriptRow[] {
    const out: TranscriptRow[] = [];
    const n: number = res.segments.length;
    for (let i = 0; i < n; i++) {
      const s: AsrSegment = res.segments[i];
      const raw: string = n === 1 ? res.text : s.text;
      const text: string = raw !== undefined && raw !== null ? `${raw}`.trim() : '';
      if (text === '' || AudioPrep.junkText(text)) {
        continue;
      }
      const startMs: number = n === 1 ? partStart : partStart + Math.round(s.start * 1000);
      const durMs: number = n === 1 ? res.durationMs : Math.round((s.end - s.start) * 1000);
      const endMs: number = startMs + (durMs > 0 ? durMs : 1000);
      if (!Number.isFinite(startMs) || !Number.isFinite(endMs)) {
        throw new Error('redo_invalid_time');
      }
      let speaker: number = s.speaker;
      let spkName: string = '';
      let spkScore: number = 0;
      let spkTag: string = '';
      let spkProfile: string = '';
      let overlap: boolean = false;
      let peakDb: number = 0;
      let best: TranscriptRow | undefined = undefined;
      let bestLen: number = 0;
      for (let k = 0; k < oldRows.length; k++) {
        const len: number = overlapLen(startMs, endMs, oldRows[k].startMs, endOf(oldRows[k]));
        if (len > bestLen) {
          bestLen = len;
          best = oldRows[k];
        }
      }
      if (best !== undefined) {
        speaker = best.speaker;
        spkName = best.spkName;
        spkScore = best.spkScore;
        spkTag = best.spkTag !== undefined ? best.spkTag : '';
        spkProfile = best.spkProfile !== undefined ? best.spkProfile : '';
        overlap = best.overlap === true;
        peakDb = best.peakDb !== undefined ? best.peakDb as number : 0;
      }
      const id: string = n === 1 ? base : `${base}#${out.length + 1}`;
      out.push({
        id: id,
        importId: oldRows[0].importId,
        importKind: oldRows[0].importKind,
        playbackMillis: oldRows[0].playbackMillis,
        cardKind: oldRows[0].cardKind,
        playbackDigest: oldRows[0].playbackDigest,
        sourceStart: oldRows[0].sourceStart,
        sourceEnd: oldRows[0].sourceEnd,
        day: day,
        startMs: startMs,
        durMs: endMs - startMs,
        text: text,
        speaker: speaker,
        spkName: spkName,
        spkScore: spkScore,
        spkTag: spkTag,
        spkProfile: spkProfile,
        spkManual: best?.spkManual,
        spkNotMe: best?.spkNotMe,
        at: Date.now(),
        model: AsrRouter.modelLabel(res),
        segments: JSON.stringify(n === 1 ? res.segments : [s]),
        overlap: overlap,
        peakDb: peakDb,
      });
    }
    // 同一录音有人为身份锁时不跨句自动合并，避免抹掉「不是我」和指定的人名。
    const locked = out.some((row: TranscriptRow): boolean => row.spkManual === true || row.spkNotMe === true);
    return locked ? out : ShortLines.merge(out);
  }

  /** WAV 才是重新识别的最小单位，预估和写回必须使用同一批完整录音。 */
  static expand(all: TranscriptRow[], picked: TranscriptRow[]): TranscriptRow[] {
    const ids = new Set<string>();
    for (const row of picked) {
      ids.add(RedoRows.baseOf(row.id));
    }
    return all.filter((row: TranscriptRow): boolean => ids.has(RedoRows.baseOf(row.id)));
  }

  static replace(all: TranscriptRow[], fresh: TranscriptRow[]): TranscriptRow[] {
    const groups = new Map<string, TranscriptRow[]>();
    for (const part of RedoRows.partsOf(fresh)) {
      groups.set(part.base, part.rows);
    }
    const seen = new Set<string>();
    const out: TranscriptRow[] = [];
    for (const row of all) {
      const base = RedoRows.baseOf(row.id);
      const next = groups.get(base);
      if (next === undefined) {
        out.push(row);
      } else if (!seen.has(base)) {
        seen.add(base);
        for (const line of next) {
          out.push(line);
        }
      }
    }
    if (seen.size !== groups.size) {
      throw new Error('redo_source_changed');
    }
    return out;
  }
}

/** 旧行对应一段新行号。拆分后事件和星标保留首尾范围，条目链接指向重叠最多的一行。 */
export class RedoPositions {
  private first: number[] = [0];
  private last: number[] = [0];
  private closest: Map<string, string> = new Map<string, string>();
  private replacements: Map<string, string[]> = new Map<string, string[]>();

  constructor(before: TranscriptRow[], after: TranscriptRow[], fresh: TranscriptRow[]) {
    const indices = new Map<string, number[]>();
    const changed = new Set<string>();
    const numbers = new Map<string, number>();
    for (const row of fresh) {
      changed.add(RedoRows.baseOf(row.id));
    }
    for (let i: number = 0; i < after.length; i++) {
      const row = after[i];
      const key = RedoRows.baseOf(row.id);
      if (numbers.has(row.id)) {
        throw new Error('redo_duplicate_id');
      }
      numbers.set(row.id, i + 1);
      const lines: number[] = indices.get(key) ?? [];
      lines.push(i + 1);
      indices.set(key, lines);
    }
    const boundaries = new Map<string, number[]>();
    for (let i: number = 0; i < before.length; i++) {
      const base = RedoRows.baseOf(before[i].id);
      const range: number[] = boundaries.get(base) ?? [i, i];
      range[1] = i;
      boundaries.set(base, range);
    }
    for (let i: number = 0; i < before.length; i++) {
      const old = before[i];
      const base = RedoRows.baseOf(old.id);
      const lines: number[] = indices.get(base) ?? [];
      const range: number[] = boundaries.get(base) ?? [i, i];
      if (!changed.has(base)) {
        const pos: number = numbers.get(old.id) ?? 0;
        this.first.push(pos);
        this.last.push(pos);
        continue;
      }
      if (lines.length === 0) {
        throw new Error('redo_missing_replacement');
      }
      let lo: number = 0;
      let hi: number = 0;
      let best: number = lines[0];
      let score: number = -Infinity;
      for (const line of lines) {
        const next = after[line - 1];
        const overlap: number = Math.min(endOf(old), endOf(next)) - Math.max(old.startMs, next.startMs);
        if (overlap > score) {
          best = line;
          score = overlap;
        }
        if (overlap > 0) {
          if (lo === 0) {
            lo = line;
          }
          hi = line;
        }
      }
      this.first.push(i === range[0] ? lines[0] : (lo || best));
      this.last.push(i === range[1] ? lines[lines.length - 1] : (hi || best));
      this.closest.set(old.id, after[best - 1].id);
      const from = this.first[i + 1];
      const to = this.last[i + 1];
      this.replacements.set(old.id, lines.filter((n: number) => n >= from && n <= to)
        .map((n: number) => after[n - 1].id));
    }
  }

  start(n: number): number {
    return this.first[n] ?? n;
  }

  end(n: number): number {
    return this.last[n] ?? n;
  }

  members(ids: string[]): string[] {
    const next = new Set<string>();
    for (const old of ids) {
      for (const id of this.replacements.get(old) ?? [old]) next.add(id);
    }
    return Array.from(next);
  }

  id(previous: string): string {
    return this.closest.get(previous) ?? previous;
  }
}
