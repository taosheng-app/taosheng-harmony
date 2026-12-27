import { fileIo } from '@kit.CoreFileKit';
import { RecordStream } from './RecordStream';
import { Values } from './VolumeSchema';

// Only read fields from the private, immutable staging copy. Never enumerate
// or attach arbitrary files from the live application directory.
export class NativeSnapshot {
  private root: string;

  constructor(root: string) {
    this.root = root;
  }

  private file(rel: string): string {
    if (!rel || rel.startsWith('/') || rel.split('/').some((s: string) => !s || s === '..' || s === '.')) {
      throw new Error('Invalid snapshot path');
    }
    return this.root + '/' + rel;
  }

  exists(rel: string): boolean {
    return fileIo.accessSync(this.file(rel));
  }

  names(dir: string): string[] {
    return this.exists(dir) ? fileIo.listFileSync(this.file(dir)).sort() : [];
  }

  text(rel: string): string {
    const path = this.file(rel);
    return fileIo.statSync(path).size ? fileIo.readTextSync(path) : '';
  }

  json<T>(rel: string): T | undefined {
    if (!this.exists(rel)) return undefined;
    try {
      const value = JSON.parse(this.text(rel)) as T;
      if (value === null || typeof value !== 'object') throw new Error('Invalid record');
      return value;
    } catch (_) {
      throw new Error('Cannot read a file in the native snapshot');
    }
  }

  list<T>(rel: string, key: string = ''): T[] {
    const value = this.json<Values>(rel);
    if (!value) return [];
    const items = Array.isArray(value) ? value : value[key];
    if (!Array.isArray(items)) throw new Error('Cannot read a list in the native snapshot');
    return items as T[];
  }

  async visit<T>(rel: string, accept: (item: T, index: number) => void): Promise<void> {
    await RecordStream.visit<T>(this.file(rel), accept);
  }

  lines<T>(rel: string): T[] {
    const result: T[] = [];
    if (!this.exists(rel) || !fileIo.statSync(this.file(rel)).size) return result;
    const it = fileIo.readLinesSync(this.file(rel));
    while (true) {
      const row = it.next();
      if (row.done) return result;
      if (!row.value.trim()) continue;
      try {
        result.push(JSON.parse(row.value) as T);
      } catch (_) {
        throw new Error('Invalid line in the native snapshot');
      }
    }
  }
}

export function putIf(v: Values, name: string, value: Object | undefined | null): void {
  if (value !== undefined && value !== null && value !== '') v[name] = value;
}

export function dayAt(day: string, hour: number = 12): number {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) throw new Error('Invalid native date');
  const at = new Date(day + 'T' + hour.toString().padStart(2, '0') + ':00:00').getTime();
  if (!Number.isFinite(at)) throw new Error('Invalid native date');
  return at;
}

export function dueMillis(due: string): number {
  const match = /^(\d{4}-\d\d-\d\d)(?:[ T](\d\d):(\d\d))?$/.exec(due.trim());
  if (!match) return 0;
  const at = new Date(match[1] + 'T' + (match[2] ?? '09') + ':' + (match[3] ?? '00') + ':00').getTime();
  return Number.isFinite(at) ? at : 0;
}
