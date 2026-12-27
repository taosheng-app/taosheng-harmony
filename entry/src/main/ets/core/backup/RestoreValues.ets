// Adapted from JollyX’s Android restore converter (community-initial).
import { fileIo } from '@kit.CoreFileKit';
import { BackupScope } from '../BackupScope';
import { writeVolumeText } from './VolumeFiles';

export function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export function dayKey(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

export function epochDayToDay(epochDays: number): string {
  const t: number = Date.UTC(1970, 0, 1) + Math.floor(epochDays) * 86400000;
  const d: Date = new Date(t);
  return `${d.getUTCFullYear()}-${pad2(d.getUTCMonth() + 1)}-${pad2(d.getUTCDate())}`;
}

/** 原版 date 有时是 epochDays（INTEGER），有时已经是 yyyy-MM-dd（TEXT）。 */
export function normalDay(v: Object | undefined | null): string {
  if (v === undefined || v === null) {
    return '';
  }
  if (typeof v === 'number') {
    return epochDayToDay(v as number);
  }
  const s: string = `${v}`.trim();
  if (/^\d{4}-\d\d-\d\d$/.test(s)) {
    return s;
  }
  const n: number = Number(s);
  if (Number.isFinite(n)) {
    return epochDayToDay(n);
  }
  throw new Error('Invalid backup date');
}

export function rec(v: Object | undefined | null): Record<string, Object> {
  if (v === undefined || v === null) {
    const empty: Record<string, Object> = {};
    return empty;
  }
  return v as Record<string, Object>;
}

export function txt(v: Object | undefined | null, d: string = ''): string {
  if (v === undefined || v === null) {
    return d;
  }
  return `${v}`;
}

export function boolOf(v: Object | undefined | null): boolean {
  if (v === undefined || v === null) {
    return false;
  }
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  const s: string = `${v}`;
  return s === 'true' || s === '1';
}

export function intOf(v: Object | undefined | null, d: number = 0): number {
  if (v === undefined || v === null) {
    return d;
  }
  if (typeof v === 'number') {
    return v as number;
  }
  const n: number = Number(`${v}`);
  return Number.isFinite(n) ? n : d;
}

export function strArr(v: Object | undefined | null): string[] {
  const out: string[] = [];
  if (v === undefined || v === null) {
    return out;
  }
  if (Array.isArray(v)) {
    const a: Object[] = v as Object[];
    for (let i = 0; i < a.length; i++) {
      const s: string = txt(a[i]).trim();
      if (s !== '') {
        out.push(s);
      }
    }
    return out;
  }
  const s: string = `${v}`.trim();
  if (s.startsWith('[')) {
    try {
      const a: Object[] = JSON.parse(s) as Object[];
      if (Array.isArray(a)) {
        for (let i = 0; i < a.length; i++) {
          const w: string = txt(a[i]).trim();
          if (w !== '') {
            out.push(w);
          }
        }
      }
    } catch (e) {
      // 非法 JSON 忽略
    }
  }
  return out;
}

export function writeNative(out: string, name: string, body: string): void {
  if (!BackupScope.isSafeRelPath(name)) throw new Error('Invalid native backup path');
  const file = out + '/' + name;
  const dir = file.substring(0, file.lastIndexOf('/'));
  if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
  writeVolumeText(file, body);
}
