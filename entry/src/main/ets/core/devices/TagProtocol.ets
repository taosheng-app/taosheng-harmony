import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { CardRecording, CardSpan } from './RecorderDriver';
import { little } from './Transport';

export const TAG_NOTICE: string = '12345678-1234-5678-1234-56789abcdef1';
export const TAG_CONTROL: string = '12345678-1234-5678-1234-56789abcdef2';

export interface TagMessage {
  type: string;
  name?: string;
  size?: number;
  crc32?: number;
  start_ts?: number;
  duration_ms?: number;
  part?: number;
  parts?: number;
  spans_parts?: number;
  s?: string;
  status?: string;
  request_id?: string;
  caps?: string[];
  fw_version?: string;
  battery_available?: boolean;
  battery_percent?: number;
  charging?: boolean;
  nonce?: string;
  token?: string;
  confirm_ms?: number;
}

export interface TagData {
  offset: number;
  bytes: Uint8Array;
}

export function tagData(b: Uint8Array): TagData | undefined {
  if (b.length < 5 || b[0] !== 77 || b[1] !== 66 || b[2] !== 70 || b[3] !== 49 || b[4] !== 2) return undefined;
  if (b.length <= 15 || little(b, 13, 2) !== b.length - 15) throw new Error('card_frame');
  return { offset: little(b, 9, 4), bytes: b.slice(15) };
}

export function tagKey(hex: string): Uint8Array {
  if (typeof hex !== 'string' || !/^[a-f0-9]{32}$/i.test(hex)) throw new Error('card_auth');
  const bytes = new Uint8Array(16);
  for (let i = 0; i < bytes.length; i++) bytes[i] = Number.parseInt(hex.slice(2 * i, 2 * i + 2), 16);
  return bytes;
}

export function tagProof(key: string, nonce: string): string {
  const bytes = tagKey(key);
  const secret = cryptoFramework.createSymKeyGenerator('HMAC').convertKeySync({ data: bytes });
  bytes.fill(0);
  try {
    const mac = cryptoFramework.createMac('SHA256');
    mac.initSync(secret);
    mac.updateSync({ data: tagKey(nonce) });
    let text = '';
    for (const v of mac.doFinalSync().data) text += v.toString(16).padStart(2, '0');
    return text;
  } finally { secret.clearMem(); }
}

export function tagTimeline(text: string, duration: number): CardSpan[] {
  const out: CardSpan[] = [];
  let base = -1;
  let stored = 0;
  for (const row of text.split(',')) {
    if (!/^\d{1,12}:\d{1,12}$/.test(row)) return [];
    const fields = row.split(':');
    const start = Number(fields[0]);
    const length = Number(fields[1]);
    if (length === 0) continue;
    if (base < 0) base = start;
    const last = out[out.length - 1];
    const end = last ? last.at + last.duration : 0;
    const at = Math.max(end, start - base);
    if (at + length > 86400000) return [];
    if (last && at === end) last.duration += length;
    else out.push({ at: at, duration: length });
    stored += length;
  }
  return out.length > 1 && stored <= duration + 2000 ? out : [];
}

export class TagOffer {
  private first?: TagMessage;
  private parts: string[] = [];

  read(message: TagMessage, now: number): CardRecording | undefined {
    if (message.type === 'file_start') {
      this.first = undefined;
      const n = message.spans_parts ?? 0;
      if (!Number.isSafeInteger(n) || n < 0 || n > 128 || typeof message.name !== 'string' ||
        !/^[A-Za-z0-9._-]{1,63}$/.test(message.name)) throw new Error('card_file');
      this.first = message;
      this.parts = [];
      for (let i = 0; i < n; i++) this.parts.push('#');
    } else if (message.type === 'file_spans') {
      const i = message.part ?? -1;
      if (!this.first || message.name !== this.first.name || message.parts !== this.parts.length ||
        !Number.isInteger(i) || i < 0 || i >= this.parts.length || typeof message.s !== 'string') return undefined;
      this.parts[i] = message.s;
    } else return undefined;
    const first = this.first;
    if (!first || this.parts.includes('#')) return undefined;
    this.first = undefined;
    const name = first.name ?? '';
    const size = first.size ?? 0;
    const crc = first.crc32 ?? -1;
    if (!Number.isSafeInteger(size) || size <= 0 || size > 0xffffffff || !Number.isSafeInteger(crc) ||
      crc < 0 || crc > 0xffffffff) throw new Error('card_frame');
    const declared = first.duration_ms ?? -1;
    const duration = Number.isSafeInteger(declared) && (declared > 0 || (declared === 0 && size <= 4096)) ?
      declared : Math.floor(size / 3);
    if (duration > 86400000) throw new Error('card_frame');
    const spans = tagTimeline(this.parts.filter((row: string): boolean => !!row).join(','), duration);
    const last = spans[spans.length - 1];
    const length = last ? last.at + last.duration +
      Math.max(0, duration - spans.reduce((n: number, s: CardSpan): number => n + s.duration, 0)) : duration;
    const at = first.start_ts ?? 0;
    const valid = Number.isSafeInteger(at) && at >= 1577836800000 && at < now + 600000;
    return { name: name, format: 'ogg', start: valid ? at : now - length, duration: duration,
      estimated: !valid, spans: spans, durationKnown: declared > 0, size: size, revision: crc.toString(16).padStart(8, '0'), checksum: crc };
  }
}
