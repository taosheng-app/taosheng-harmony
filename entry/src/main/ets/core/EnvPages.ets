import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { EnvRow } from './EnvSound';

// 偏移以原 JSONL 的 UTF-8 字节为单位。只缓存区间和段号，不复制原话、模型分数或音频。
interface Page {
  offset: number;
  end: number;
  from: number;
  until: number;
  ids: string[];
}

interface Snapshot {
  stamp: string;
  pages: Page[];
}

const PAGE_ROWS = 128;
const PAGE_BYTES = 256 * 1024;

function stamp(st: fileIo.Stat): string {
  return `${st.ino}:${st.mtimeNs ?? st.mtime}:${st.size}`;
}

function parseRows(bytes: ArrayBuffer): EnvRow[] {
  const rows: EnvRow[] = [];
  const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes));
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    const row = JSON.parse(line) as EnvRow;
    if (!row.segmentId || !Number.isFinite(row.startAt) || !Number.isFinite(row.endAt)) {
      throw new Error('env_invalid_row');
    }
    rows.push(row);
  }
  return rows;
}

function pageOf(offset: number, end: number, rows: EnvRow[]): Page {
  const page: Page = { offset: offset, end: end, from: Number.MAX_VALUE, until: -Number.MAX_VALUE, ids: [] };
  for (const row of rows) {
    page.from = Math.min(page.from, row.startAt);
    page.until = Math.max(page.until, row.startAt + 1, row.endAt);
    page.ids.push(row.segmentId);
  }
  return page;
}

/** 大文件按时间或段号读页。只要缓存失效、文件被替换或读取不完整，调用方就退回原文件。 */
export class EnvPages {
  private path: string;
  private cache: string;
  private pages: Page[] = [];
  private lookup: Map<string, number> = new Map<string, number>();
  private loaded: Set<number> = new Set<number>();
  private size: number = 0;
  private version: string = '';
  private rangeStart: number = 0;
  private rangeEnd: number = 0;

  constructor(path: string, cacheDir: string) {
    this.path = path;
    this.cache = cacheDir + '/env-pages-v1.jsonl';
    const st = fileIo.statSync(path);
    this.version = stamp(st);
    try {
      const lines = fileIo.readTextSync(this.cache).trim().split('\n');
      let last = '';
      for (const line of lines) {
        const snapshot = JSON.parse(line) as Snapshot;
        last = snapshot.stamp;
        for (const page of snapshot.pages) this.add(page, true);
      }
      if (last !== this.version || this.size !== st.size) throw new Error('env_index_stale');
      if (lines.length > PAGE_ROWS) this.save();
    } catch (_) {
      this.pages = [];
      this.lookup.clear();
      this.size = 0;
      this.scan(st.size);
      this.save();
    }
  }

  private add(page: Page, merge: boolean): void {
    if (page.offset !== this.size || !Number.isSafeInteger(page.end) || page.end <= page.offset || !Array.isArray(page.ids) ||
      !Number.isFinite(page.from) || !Number.isFinite(page.until)) throw new Error('env_index_invalid');
    const prev = this.pages[this.pages.length - 1];
    if (merge && prev && prev.ids.length + page.ids.length <= PAGE_ROWS && page.end - prev.offset <= PAGE_BYTES) {
      prev.end = page.end;
      prev.from = Math.min(prev.from, page.from);
      prev.until = Math.max(prev.until, page.until);
      for (const id of page.ids) prev.ids.push(id);
    } else {
      this.pages.push(page);
    }
    for (const id of page.ids) {
      // 老文件同一段有多行时走原来的完整索引，保留纠错和任一行拦截的语义。
      if (this.lookup.has(id)) throw new Error('env_duplicate_id');
      this.lookup.set(id, this.pages.length - 1);
    }
    this.size = page.end;
  }

  private save(): void {
    const snapshot: Snapshot = { stamp: this.version, pages: this.pages };
    try {
      AtomicFile.writeText(this.cache, JSON.stringify(snapshot) + '\n');
    } catch (_) {} // 缓存空间不足不影响原文件。
  }

  private scan(size: number): void {
    const fp = fileIo.openSync(this.path, fileIo.OpenMode.READ_ONLY);
    try {
      while (this.size < size) {
        const offset = this.size;
        const bytes = this.read(fp, offset, Math.min(size - offset, PAGE_BYTES));
        const u8 = new Uint8Array(bytes);
        let start = 0;
        let count = 0;
        let boundary = 0;
        for (let i = u8.indexOf(10); i !== -1; i = u8.indexOf(10, i + 1)) {
          boundary = i + 1;
          if (++count < PAGE_ROWS) continue;
          this.add(pageOf(offset + start, offset + boundary, parseRows(bytes.slice(start, boundary))), false);
          start = boundary;
          count = 0;
        }
        if (offset + u8.length === size) boundary = u8.length;
        if (boundary > start) {
          this.add(pageOf(offset + start, offset + boundary, parseRows(bytes.slice(start, boundary))), true);
        }
        if (this.size === offset) throw new Error('env_oversized_line');
      }
      if (stamp(fileIo.statSync(fp.fd)) !== this.version) throw new Error('env_rows_changed');
    } finally {
      fileIo.closeSync(fp);
    }
  }

  private read(fp: fileIo.File, offset: number, count: number): ArrayBuffer {
    const buf = new ArrayBuffer(count);
    if (fileIo.lseek(fp.fd, offset, fileIo.WhenceType.SEEK_SET) !== offset ||
      fileIo.readSync(fp.fd, buf) !== count) throw new Error('env_short_read');
    return buf;
  }

  /** 只追加缓存增量。中断时文件签名或末行不匹配，下次自动重建。 */
  appended(row: EnvRow): void {
    const st = fileIo.statSync(this.path);
    const page = pageOf(this.size, st.size, [row]);
    this.add(page, false);
    this.loaded.add(this.pages.length - 1);
    this.version = stamp(st);
    const delta: Snapshot = { stamp: this.version, pages: [page] };
    try {
      const fp = fileIo.openSync(this.cache, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.APPEND);
      try {
        fileIo.writeSync(fp.fd, JSON.stringify(delta) + '\n');
      } finally {
        fileIo.closeSync(fp);
      }
    } catch (_) {}
  }

  reset(): void {
    this.loaded.clear();
    this.rangeStart = 0;
    this.rangeEnd = 0;
  }

  missing(from: number, to: number, ids?: string[]): number[] {
    const want = new Set<number>();
    if (ids) {
      for (const id of ids) {
        const i = this.lookup.get(id);
        if (i !== undefined && !this.loaded.has(i)) want.add(i);
      }
    } else if (from < this.rangeStart || to > this.rangeEnd) {
      for (let i = 0; i < this.pages.length; i++) {
        const p = this.pages[i];
        if (p.from < to && p.until > from && !this.loaded.has(i)) want.add(i);
      }
      this.rangeStart = from;
      this.rangeEnd = to;
    }
    return Array.from(want);
  }

  load(indices: number[]): EnvRow[] {
    const rows: EnvRow[] = [];
    const fp = fileIo.openSync(this.path, fileIo.OpenMode.READ_ONLY);
    try {
      if (stamp(fileIo.statSync(fp.fd)) !== this.version) throw new Error('env_rows_changed');
      for (const i of indices) {
        const p = this.pages[i];
        const group = parseRows(this.read(fp, p.offset, p.end - p.offset));
        if (group.length !== p.ids.length) throw new Error('env_page_changed');
        for (let j = 0; j < group.length; j++) {
          if (group[j].segmentId !== p.ids[j]) throw new Error('env_segment_changed');
          rows.push(group[j]);
        }
        this.loaded.add(i);
      }
      return rows;
    } finally {
      fileIo.closeSync(fp);
    }
  }
}
