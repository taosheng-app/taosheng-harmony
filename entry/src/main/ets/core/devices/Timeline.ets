import { CardSpan } from './RecorderDriver';

export interface ConfirmedRange {
  from: number;
  to: number;
}

export interface ClipSlice {
  sample: number;
  count: number;
  time: number;
}

export function mergeCoverage(spans: ConfirmedRange[]): ConfirmedRange[] {
  const ordered = spans.slice().sort((a: ConfirmedRange, b: ConfirmedRange): number => a.from - b.from);
  const result: ConfirmedRange[] = [];
  for (const span of ordered) {
    if (!Number.isSafeInteger(span.from) || !Number.isSafeInteger(span.to) ||
      span.from < 0 || span.to <= span.from) throw new Error('card_store');
    const prior = result[result.length - 1];
    if (prior && prior.to >= span.from) prior.to = Math.max(prior.to, span.to);
    else result.push({ from: span.from, to: span.to });
  }
  return result;
}

/** 均按同一设备同一文件的采样位置计算。手机与录音卡在同一时段的声音互不覆盖。 */
export function missingSamples(start: number, count: number, confirmed: ConfirmedRange[]): ClipSlice[] {
  const result: ClipSlice[] = [];
  let cursor = start;
  const limit = start + count;
  for (const span of confirmed) {
    if (span.to <= cursor) continue;
    if (span.from >= limit) break;
    if (span.from > cursor) result.push({ sample: cursor - start, count: span.from - cursor, time: cursor });
    cursor = Math.max(cursor, span.to);
  }
  if (cursor < limit) result.push({ sample: cursor - start, count: limit - cursor, time: cursor });
  return result;
}

/** DayoTag 的原声可能去掉了中途的静音。遇到间隙必须切开当前 WAV 并恢复各自的时间。 */
export function placeSamples(start: number, count: number, timeline: CardSpan[]): ClipSlice[] {
  if (!timeline.length) return missingSamples(start, count, []);
  const slices: ClipSlice[] = [];
  const end = start + count;
  let pos = 0;
  let delta = 0;
  for (const part of timeline) {
    const until = pos + part.duration * 16;
    const from = Math.max(pos, start);
    const to = Math.min(end, until);
    delta = part.at * 16 - pos;
    if (from < to) slices.push({ sample: from - start, count: to - from, time: from + delta });
    pos = until;
    if (pos >= end) break;
  }
  if (pos < end) {
    const from = Math.max(pos, start);
    slices.push({ sample: from - start, count: end - from, time: from + delta });
  }
  return slices;
}

export function wavSlice(original: Uint8Array, slice: ClipSlice): Uint8Array {
  const header = new DataView(original.buffer, original.byteOffset, original.length);
  if (original.length < 46 || header.getUint32(0) !== 0x52494646 || header.getUint32(8) !== 0x57415645 ||
    header.getUint16(20, true) !== 1 || header.getUint16(22, true) !== 1 || header.getUint32(24, true) !== 16000 ||
    header.getUint16(34, true) !== 16 || header.getUint32(36) !== 0x64617461 ||
    header.getUint32(40, true) !== original.length - 44 || slice.count < 1 || slice.sample < 0 ||
    44 + (slice.sample + slice.count) * 2 > original.length) throw new Error('card_frame');
  const out = new Uint8Array(44 + slice.count * 2);
  out.set(original.subarray(0, 44));
  out.set(original.subarray(44 + slice.sample * 2, 44 + (slice.sample + slice.count) * 2), 44);
  const view = new DataView(out.buffer);
  view.setUint32(4, out.length - 8, true);
  view.setUint32(40, out.length - 44, true);
  return out;
}
