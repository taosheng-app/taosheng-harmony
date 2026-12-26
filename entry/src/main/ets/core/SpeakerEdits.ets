import { TranscriptRow } from './SegmentStore';

interface SpeechSpan {
  start: number;
  end: number;
}

function baseId(id: string): string {
  const at: number = id.indexOf('#');
  return at < 0 ? id : id.substring(0, at);
}

function tag(row: TranscriptRow): string {
  const value: Object | undefined = row.spkTag;
  if (typeof value === 'number' && Number.isFinite(value)) {
    return String(value);
  }
  return typeof value === 'string' ? value.trim() : '';
}

/** 用同一份完整快照计算“几句都改”和实际写入范围。未修改的 JSON 行保留原文及未知字段。 */
export class SpeakerEdits {
  private lines: string[];
  private indices: number[] = [];
  private selected: number = -1;
  private siblings: number = 0;
  readonly target: TranscriptRow;

  constructor(source: string, id: string) {
    if (!id || !baseId(id)) {
      throw new Error('missing_speaker_line');
    }
    this.lines = source.split('\n');
    const hits: number[] = [];
    let target: TranscriptRow | undefined = undefined;
    const key: string = baseId(id);
    for (let i = 0; i < this.lines.length; i++) {
      const line: string = this.lines[i];
      if (!line.trim()) {
        continue;
      }
      const row: TranscriptRow = JSON.parse(line) as TranscriptRow;
      if (!row || typeof row.id !== 'string' || !row.id) {
        throw new Error('invalid_speaker_line');
      }
      if (baseId(row.id) !== key) {
        continue;
      }
      hits.push(i);
      if (row.id === id) {
        if (target) {
          throw new Error('ambiguous_speaker_line');
        }
        target = row;
        this.selected = i;
      }
    }
    if (!target) {
      throw new Error('missing_speaker_line');
    }
    this.target = target;
    this.siblings = hits.length - 1;
    const group: string = tag(target);
    this.indices = hits.filter((i: number) => i === this.selected ||
      (group !== '' && tag(JSON.parse(this.lines[i]) as TranscriptRow) === group));
  }

  count(): number {
    return this.indices.length;
  }

  change(name: string, manual: boolean, notMe: boolean, onlyThis: boolean): string {
    const detach: boolean = onlyThis && this.count() > 1;
    const out = this.lines.slice();
    for (const i of this.indices) {
      if (detach && i !== this.selected) {
        continue;
      }
      const row: TranscriptRow = JSON.parse(this.lines[i]) as TranscriptRow;
      row.spkName = name;
      row.spkManual = manual;
      row.spkNotMe = notMe;
      row.spkScore = 0;
      row.spkProfile = '';
      if (detach) {
        row.spkTag = '';
      }
      out[i] = JSON.stringify(row);
    }
    const result: string = out.join('\n');
    return result.endsWith('\n') ? result : result + '\n';
  }

  /** 只从选中的发言窗口取样。不把过短、丢失边界或混音切片扩大成整段 WAV。 */
  sample(pcm: Float32Array, start: number = -1, end: number = -1): Float32Array {
    if (this.target.overlap === true) {
      return new Float32Array(0);
    }
    if (start === -1 && end === -1) {
      try {
        const windows: SpeechSpan[] = JSON.parse(this.target.segments || '[]') as SpeechSpan[];
        if (!Array.isArray(windows)) {
          return new Float32Array(0);
        }
        if (windows.length === 0 && this.siblings === 0 && this.target.id.indexOf('#') < 0) {
          return pcm.length >= 8000 ? pcm : new Float32Array(0);
        }
        start = windows[0].start;
        end = windows[0].end;
      } catch (e) {
        return new Float32Array(0);
      }
    }
    if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || end <= start) {
      return new Float32Array(0);
    }
    const a: number = Math.round(start * 16000);
    const b: number = Math.min(pcm.length, Math.round(end * 16000));
    return b - a >= 8000 ? pcm.slice(a, b) : new Float32Array(0);
  }
}
