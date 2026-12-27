// 安克 / 飞书录音豆。报文、设备信息和续传边界对齐安卓 D3200 插件（维护者 xhp1211）。
import { bytesJoin, leBytes, little } from './Transport';
import { RecorderStatus, CardRecording } from './RecorderDriver';

export const BEAN_WRITE: string = '00007777-0000-1000-8000-00805f9b34fb';
export const BEAN_NOTIFY: string = '00008888-0000-1000-8000-00805f9b34fb';

export interface BeanFrame {
  command: number;
  ok: boolean;
  body: Uint8Array;
}

export interface BeanPage {
  count: number;
  active: number;
  files: CardRecording[];
}

function sum(bytes: Uint8Array, at: number, end: number): number {
  let total = 0;
  for (let i = at; i < end; i++) total += bytes[i];
  return total & 255;
}

export function beanFrame(command: number, payload: Uint8Array = new Uint8Array(0)): Uint8Array {
  if (![0x0101, 0x2e01, 0x1b0e, 0x1a07, 0x1a0e, 0x1882].includes(command)) throw new Error('card_frame');
  const frame = new Uint8Array(10 + payload.length);
  frame[0] = 8;
  frame[1] = 0xee;
  frame[5] = command >> 8;
  frame[6] = command & 255;
  frame.set(leBytes(frame.length, 2), 7);
  frame.set(payload, 9);
  frame[frame.length - 1] = sum(frame, 0, frame.length - 1);
  return frame;
}

export function beanRequest(file: number, offset: number, live: boolean): Uint8Array {
  const body = new Uint8Array(9);
  body.set(leBytes(offset, 4));
  body.set(leBytes(file, 4), 4);
  body[8] = live ? 1 : 0;
  return body;
}

export class BeanParser {
  private buffer: Uint8Array = new Uint8Array(0);

  feed(chunk: Uint8Array): BeanFrame[] {
    const bytes = bytesJoin(this.buffer, chunk);
    if (bytes.length > 131072) throw new Error('card_overflow');
    const frames: BeanFrame[] = [];
    let at = 0;
    while (at + 9 <= bytes.length) {
      const size = little(bytes, at + 7, 2);
      if (bytes[at] !== 9 || bytes[at + 1] !== 255 || bytes[at + 2] || bytes[at + 3] || size < 10) {
        at++;
        continue;
      }
      const end = at + size;
      if (end > bytes.length) break;
      if (sum(bytes, at, end - 1) !== bytes[end - 1]) {
        at++;
        continue;
      }
      frames.push({ command: bytes[at + 5] * 256 + bytes[at + 6], ok: (bytes[at + 4] & 15) === 1,
        body: bytes.slice(at + 9, end - 1) });
      at = end;
    }
    this.buffer = bytes.slice(at);
    return frames;
  }
}

function ascii(bytes: Uint8Array, start: number, end: number): string {
  let out = '';
  for (let i = start; i < end; i++) {
    const value = bytes[i];
    if (!value) {
      if (bytes.subarray(i, end).some((n: number): boolean => n !== 0)) return '';
      break;
    }
    if (value < 33 || value > 126) return '';
    out += String.fromCharCode(value);
  }
  return out;
}

export function beanPower(raw: number): number {
  return raw < 10 ? (raw + 1) * 10 : raw <= 100 ? raw : -1;
}

export function beanState(raw: number): string {
  if (raw === 0) return 'stopped';
  if (raw === 1) return 'recording';
  if (raw === 2) return 'paused';
  throw new Error('card_frame');
}

export function beanInfo(status: RecorderStatus, b: Uint8Array, expected: string): void {
  if (b.length < 51) throw new Error('card_type');
  const sn = ascii(b, 8, 24);
  const serial = sn.length >= 8 && !/^0+$/.test(sn) ? sn.toLowerCase() : '';
  if ((expected && expected !== serial) || (status.serial && serial !== status.serial)) throw new Error('card_identity');
  status.serial = serial;
  status.version = ascii(b, 3, 8);
  status.percent = beanPower(b[1]);
  status.casePercent = beanPower(b[38]);
  status.charging = b[2] === 1;
  status.total = little(b, 24, 4) * 1024 || -1;
  const free = little(b, 28, 4) * 1024;
  status.free = free <= status.total ? free : -1;
  status.state = beanState(b[50]);
}

export function beanPage(data: Uint8Array, now: number): BeanPage {
  const count = little(data, 0, 2);
  if (count > 10 || data.length !== 10 + count * 12) throw new Error('card_frame');
  const files: CardRecording[] = [];
  const seen = new Set<number>();
  for (let i = 0; i < count; i++) {
    const at = 2 + 12 * i;
    const id = little(data, at, 4);
    if (seen.has(id)) throw new Error('card_frame');
    seen.add(id);
    const duration = little(data, at + 8, 4);
    if (!duration) continue;
    const start = id * 1000;
    if (start < 1577836800000 || start > now + 86400000) throw new Error('card_clock');
    files.push({ name: String(id), start: start, duration: duration, size: Math.floor(duration / 20) * 160,
      format: 'opus160', revision: String(little(data, at + 4, 4)) + '-' + duration, estimated: false });
  }
  return { count: count, files: files, active: little(data, 2 + count * 12, 4) };
}

export function validOpus20(packet: Uint8Array): boolean {
  if (packet.length < 2) return false;
  const cfg = packet[0] >> 3;
  const code = packet[0] & 3;
  const unit = cfg >= 16 ? 120 << (cfg & 3) : cfg >= 12 ? 480 << (cfg & 1) :
    (cfg & 3) === 3 ? 2880 : 480 << (cfg & 3);
  return unit * (code === 0 ? 1 : code === 3 ? packet[1] & 63 : 2) === 960;
}

/** 恢复传输时向前多读取一包。设备可能重发，不允许跳过缺失的序号。 */
export class BeanCursor {
  private next: number;
  private required: number;
  private count: number;
  constructor(saved: number, transportLength: number) {
    if (saved < 0 || saved % 160 || transportLength <= 0 || transportLength % 166 ||
      transportLength === 0xffffffff || saved / 160 > transportLength / 166) throw new Error('card_gap');
    this.count = transportLength / 166;
    this.required = saved / 160;
    this.next = Math.max(0, this.required - 1);
  }

  get complete(): boolean { return this.next === this.count; }
  get size(): number { return this.count * 160; }

  accept(seq: number, pcm: Uint8Array): boolean {
    if (seq < this.next) return false;
    if (seq !== this.next || seq >= this.count) throw new Error('card_gap');
    if (pcm.length !== 160 || !validOpus20(pcm)) throw new Error('card_frame');
    this.next++;
    return seq >= this.required;
  }
}
