// 与安卓 devices/plugins/sonicloud 共用 CB08、QS668 帧格式；控制、音频、文件、按键四类通知。
import { util } from '@kit.ArkTS';
import { bytesJoin, leBytes, little } from './Transport';

export const SONI_WRITE: string = '0000ae21-0000-1000-8000-00805f9b34fb';
export const SONI_NOTIFY: string = '0000ae22-0000-1000-8000-00805f9b34fb';
export const SONI_BUTTONS: string = '0000ae23-0000-1000-8000-00805f9b34fb';
export const SC_CONTROL: number = 0;
export const SC_AUDIO: number = 1;
export const SC_FILES: number = 2;
export const SC_KEY: number = 3;

export interface SoniFrame {
  seq: number;
  type: number;
  command: number;
  body: Uint8Array;
  gap: boolean;
  discontinuous: boolean;
}

export interface SoniEntry {
  name: string;
  seconds: number;
  size: number;
}

export function scCrc(data: Uint8Array, start: number, end: number): number {
  let crc = 0;
  for (let i = start; i < end; i++) {
    crc ^= data[i] << 8;
    for (let bit = 0; bit < 8; bit++) crc = ((crc << 1) ^ ((crc & 0x8000) ? 0x1021 : 0)) & 65535;
  }
  return crc;
}

export function scFrame(seq: number, type: number, command: number = -1,
  content: Uint8Array = new Uint8Array(0)): Uint8Array {
  const start = command === -1 ? 7 : 8;
  if (content.length > 8190) throw new Error('card_frame');
  const packet = new Uint8Array(start + content.length);
  packet[0] = 0x5a;
  packet[1] = seq & 255;
  packet.set(leBytes(packet.length - 6, 2), 4);
  packet[6] = type;
  if (command !== -1) packet[7] = command;
  packet.set(content, start);
  packet.set(leBytes(scCrc(packet, 4, packet.length), 2), 2);
  return packet;
}

export function scDownload(name: string, offset: number): Uint8Array {
  const bytes = util.TextEncoder.create('utf-8').encodeInto(name);
  if (!name || bytes.length > 180 || /[\\/\x00-\x1f]/.test(name)) throw new Error('card_file');
  const req = new Uint8Array(4 + Math.max(24, bytes.length));
  req.set(leBytes(offset, 4));
  req.set(bytes, 4);
  return req;
}

export function scText(bytes: Uint8Array): string {
  const zero = bytes.indexOf(0);
  const text = util.TextDecoder.create('utf-8').decodeToString(zero < 0 ? bytes : bytes.subarray(0, zero));
  return text.trim().replace(/\.+$/, '').replace(/\.(opus|wav)$/i, '').trim();
}

export function scClock(now: Date): Uint8Array {
  const year = now.getFullYear();
  return new Uint8Array([year & 255, year >> 8, now.getMonth() + 1, now.getDate(),
    now.getHours(), now.getMinutes(), now.getSeconds()]);
}

export function scStart(name: string, now: number): number {
  const digits = name.replace(/\D/g, '');
  if (digits.length < 14) return 0;
  const d = new Date(Number(digits.slice(0, 4)), Number(digits.slice(4, 6)) - 1, Number(digits.slice(6, 8)),
    Number(digits.slice(8, 10)), Number(digits.slice(10, 12)), Number(digits.slice(12, 14)));
  const ms = d.getTime();
  const parts = [d.getFullYear(), d.getMonth() + 1, d.getDate(), d.getHours(), d.getMinutes(), d.getSeconds()];
  if (parts.map((n: number): string => n.toString().padStart(2, '0')).join('') !== digits.slice(0, 14)) return 0;
  return ms >= 1577836800000 && ms < now + 600000 ? ms : 0;
}

export function scEntries(bytes: Uint8Array): SoniEntry[] {
  if (bytes.length < 4) return [];
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
  const count = view.getUint32(0);
  if (count === 0 || count > (bytes.length - 4) / 9) return [];
  const fixed = count * 28 === bytes.length - 4;
  const result: SoniEntry[] = [];
  let at = 4;
  for (let i = 0; i < count && at + 8 < bytes.length; i++) {
    let end = fixed ? at + 28 : bytes.indexOf(46, at + 8);
    if (end < 0) end = bytes.length;
    const name = scText(bytes.subarray(at + 8, end));
    if (name && name.length <= 128 && !/[\\/\x00-\x1f]/.test(name)) {
      result.push({ name: name, seconds: view.getUint32(at), size: view.getUint32(at + 4) });
    }
    at = fixed ? end : end + 1;
  }
  return result;
}

export function scOpusMs(entry: SoniEntry): number {
  const duration = Math.floor(entry.size / 2);
  const listed = entry.seconds * 1000;
  return !listed || (duration >= listed * 0.8 - 5000 && duration <= listed * 1.2 + 5000) ? duration : 0;
}

/** 正在写的文件连试读格式也不允许。状态不明时保留两分钟保护时间，时间未知则等到明确停录。 */
export function scFinished(entries: SoniEntry[], state: string, writing: string, now: number): SoniEntry[] {
  const uncertain = state !== 'stopped' && !entries.some((item: SoniEntry): boolean => item.name === writing);
  return entries.filter((e: SoniEntry): boolean => {
    if (e.size <= 2000 || e.name === writing) return false;
    if (!uncertain) return true;
    const start = scStart(e.name, now);
    return start > 0 && start + Math.max(e.seconds * 1000, scOpusMs(e)) < now - 120000;
  });
}

export class SoniParser {
  private buffer: Uint8Array = new Uint8Array(0);
  private last: number = -1;
  private steady: number = 0;

  private whole(at: number): boolean {
    const bytes = this.buffer;
    if (bytes[at] !== 0x5a || at + 7 > bytes.length) return false;
    const size = little(bytes, at + 4, 2);
    const crc = little(bytes, at + 2, 2);
    return size > 0 && size <= 8192 && at + size + 6 <= bytes.length && !!crc &&
      crc === scCrc(bytes, at + 4, at + 6 + size);
  }

  feed(chunk: Uint8Array): SoniFrame[] {
    this.buffer = bytesJoin(this.buffer, chunk);
    const b = this.buffer;
    const frames: SoniFrame[] = [];
    let at = 0;
    while (at + 6 <= b.length) {
      const size = b[at] === 0x5a ? little(b, at + 4, 2) : 0;
      if (size < 1 || size > 8192) {
        at++;
        continue;
      }
      const end = at + 6 + size;
      if (end > b.length) {
        let next = at + 1;
        while (next + 7 <= b.length && !this.whole(next)) next++;
        if (next + 7 > b.length) break;
        at = next;
        continue;
      }
      const crc = little(b, at + 2, 2);
      // 旧固件的校验位固定为 0，非零值必须通过校验。
      if (crc !== 0 && crc !== scCrc(b, at + 4, end)) {
        at++;
        continue;
      }
      const seq = b[at + 1];
      const jump = this.last >= 0 && seq !== ((this.last + 1) & 255);
      if (size > 1) frames.push({ seq: seq, type: b[at + 6], command: b[at + 7], body: b.slice(at + 8, end),
        gap: jump && this.steady >= 8, discontinuous: jump });
      this.steady = jump ? 0 : this.steady + 1;
      this.last = seq;
      at = end;
    }
    this.buffer = b.slice(at);
    return frames;
  }
}
