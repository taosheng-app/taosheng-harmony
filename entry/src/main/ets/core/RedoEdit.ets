import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { DigestEvent, DigestItem, DigestDoneHint } from './Digest';
import { MemoryStore, StoredItem, TodoState } from './MemoryStore';
import { AtomicBatch, BatchWrite } from './AtomicBatch';
import { REDO_SNAPSHOT, RedoJournal } from './RedoJournal';
import { RedoPositions, RedoRows } from './RedoRows';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { StarRec } from './Stars';

/** 保留 JSON 中未参与此次重做的字段，例如原提示词版本和完成依据。 */
export interface RedoDigest {
  events: DigestEvent[];
  items: DigestItem[];
  hints?: DigestDoneHint[];
}

export interface RedoInput {
  rows: TranscriptRow[];
  digest?: RedoDigest;
}

interface DayCopy {
  digest?: RedoDigest;
  rows: TranscriptRow[];
  order: string[];
  stars: StarRec[];
  archive: StoredItem[];
}

export interface RedoSnapshot {
  version: number;
  day: string;
  at: number;
  scope: string;
  title: string;
  before: DayCopy;
  after: DayCopy;
  protectedIds: string[];
}

interface LegacyItems {
  items: StoredItem[];
}

function same(a?: Object, b?: Object): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

function read(ctx: common.Context, name: string): string | undefined {
  const path: string = `${ctx.filesDir}/${name}`;
  AtomicFile.recover(path);
  if (!fileIo.accessSync(path)) {
    if (fileIo.accessSync(`${path}.bak`)) {
      throw new Error('redo_read_failed');
    }
    return undefined;
  }
  const text = AtomicFile.readText(path);
  if (text.trim() === '') {
    throw new Error('redo_empty_file');
  }
  return text;
}

function checkDay(day: string): void {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) {
    throw new Error('redo_invalid_day');
  }
}

function checkSource(before: RedoInput, now: RedoInput): void {
  // 录音器可能追加了新原话，原有行和当天整理不能已被覆盖、删除或重新排序。
  if (!same(before.digest, now.digest) || before.rows.length > now.rows.length) {
    throw new Error('redo_source_changed');
  }
  for (let i: number = 0; i < before.rows.length; i++) {
    if (!same(before.rows[i], now.rows[i])) {
      throw new Error('redo_source_changed');
    }
  }
}

function readStars(ctx: common.Context): StarRec[] {
  const raw = read(ctx, 'stars.json');
  const list: StarRec[] = raw === undefined ? [] : JSON.parse(raw) as StarRec[];
  if (!Array.isArray(list)) {
    throw new Error('redo_invalid_stars');
  }
  return list;
}

function readItems(ctx: common.Context): StoredItem[] {
  const raw = read(ctx, 'items.json');
  if (raw === undefined) {
    // 老数据第一次访问由 MemoryStore 从各天整理迁移。不能把空表覆盖到已有归档上。
    MemoryStore.loadItems(ctx);
  }
  const text = raw ?? read(ctx, 'items.json');
  if (text === undefined) {
    throw new Error('redo_items_unavailable');
  }
  const box: Object = JSON.parse(text) as Object;
  const list: StoredItem[] = Array.isArray(box) ? box as StoredItem[] : (box as LegacyItems).items;
  if (!Array.isArray(list)) {
    throw new Error('redo_invalid_items');
  }
  return list;
}

function protectedIds(ctx: common.Context, day: string): Set<string> {
  let raw = read(ctx, 'todos_state.json');
  if (raw === undefined || !(JSON.parse(raw) as TodoState).seeded) {
    MemoryStore.loadState(ctx);
    raw = read(ctx, 'todos_state.json');
  }
  if (raw === undefined) {
    throw new Error('redo_state_unavailable');
  }
  const state = JSON.parse(raw) as TodoState;
  const groups: string[][] = [state.done, state.hidden, state.accepted, state.ignored, state.edited,
    state.strong, state.order, state.doneAt ? Object.keys(state.doneAt) : [],
    state.doneHints ? Object.keys(state.doneHints) : [], state.merged ? Object.keys(state.merged) : []];
  const result = new Set<string>();
  for (const group of groups) {
    if (group === undefined) {
      continue;
    }
    if (!Array.isArray(group)) {
      throw new Error('redo_invalid_flags');
    }
    for (const id of group) {
      if (id.startsWith(day + '|')) {
        result.add(id);
      }
    }
  }
  return result;
}

function archiveId(day: string, item: DigestItem): string {
  return MemoryStore.todoId(day, item.content);
}

function encodeRows(rows: TranscriptRow[]): string {
  const lines: string[] = [];
  for (const row of rows) {
    lines.push(JSON.stringify(row));
  }
  return lines.join('\n') + '\n';
}

/** 仅在模型全部完成后新建。所有写操作先编辑内存中的独立副本，save 一次性提交。 */
export class RedoEdit {
  readonly day: string;
  rows: TranscriptRow[];
  digest?: RedoDigest;
  stars: StarRec[];
  archive: StoredItem[];
  readonly guarded: Set<string>;
  private readonly ctx: common.Context;
  private readonly otherStars: StarRec[];
  private readonly otherItems: StoredItem[];
  private readonly before: DayCopy;
  private readonly fresh: TranscriptRow[];

  constructor(ctx: common.Context, day: string, input: RedoInput, fresh: TranscriptRow[]) {
    const current = RedoEdit.load(ctx, day);
    checkSource(input, current);
    this.ctx = ctx;
    this.day = day;
    this.fresh = fresh;
    this.rows = current.rows;
    this.digest = current.digest;
    const stars = readStars(ctx);
    this.stars = stars.filter((s: StarRec): boolean => s.day === day);
    this.otherStars = stars.filter((s: StarRec): boolean => s.day !== day);
    const archive = readItems(ctx);
    this.archive = archive.filter((s: StoredItem): boolean => s.day === day);
    this.otherItems = archive.filter((s: StoredItem): boolean => s.day !== day);
    this.guarded = protectedIds(ctx, day);
    this.before = JSON.parse(JSON.stringify(this.copy())) as DayCopy;
    if (fresh.length > 0) {
      const added = current.rows.slice(input.rows.length);
      if (RedoRows.expand(added, fresh).length > 0) {
        throw new Error('redo_source_changed');
      }
      this.rows = RedoRows.replace(current.rows, fresh);
      this.remap(new RedoPositions(current.rows, this.rows, fresh));
    }
  }

  /** 读取严格版本。解析失败不能像只读浏览那样跳过坏行后再写回。 */
  static load(ctx: common.Context, day: string): RedoInput {
    checkDay(day);
    RedoJournal.recover(ctx);
    const raw = read(ctx, `transcripts/${day}.jsonl`) ?? '';
    const rows: TranscriptRow[] = [];
    const ids = new Set<string>();
    for (const line of raw.split('\n')) {
      if (!line.trim()) {
        continue;
      }
      const row = JSON.parse(line) as TranscriptRow;
      if (!row.id || ids.has(row.id) || !Number.isFinite(row.startMs)) {
        throw new Error('redo_invalid_row');
      }
      ids.add(row.id);
      rows.push(row);
    }
    const text = read(ctx, `digest/${day}.json`);
    const digest = text === undefined ? undefined : JSON.parse(text) as RedoDigest;
    if (digest !== undefined) {
      digest.items = digest.items ?? [];
      digest.events = digest.events ?? [];
      if (!Array.isArray(digest.events) || !Array.isArray(digest.items)) {
        throw new Error('redo_invalid_digest');
      }
    }
    return { rows: rows, digest: digest };
  }

  wasSelected(index: number, picked: DigestEvent[]): boolean {
    const event = this.before.digest?.events[index];
    return event !== undefined && picked.some((p: DigestEvent): boolean => p.from === event.from && p.to === event.to);
  }

  private copy(): DayCopy {
    return {
      digest: this.digest, rows: RedoRows.expand(this.rows, this.fresh),
      order: this.rows.map((row: TranscriptRow): string => row.id),
      stars: this.stars, archive: this.archive
    };
  }

  private remap(map: RedoPositions): void {
    for (const event of this.digest?.events ?? []) {
      if (event.rowIds) event.rowIds = map.members(event.rowIds);
      event.from = map.start(event.from);
      event.to = Math.max(event.from, map.end(event.to));
    }
    for (const star of this.stars) {
      star.from = map.start(star.from);
      star.to = Math.max(star.from, map.end(star.to));
    }
    for (const hint of this.digest?.hints ?? []) {
      hint.lineId = map.start(hint.lineId);
    }
    for (const item of this.digest?.items ?? []) {
      if (item.rowId) {
        item.rowId = map.id(item.rowId);
      }
    }
    for (const item of this.archive) {
      if (item.rowId) {
        item.rowId = map.id(item.rowId);
      }
    }
  }

  /** 不改待办状态，不替换已经确认、修改、排序、忽略或处理过的条目。 */
  updateItems(removed: DigestItem[], added: DigestItem[]): void {
    if (this.digest === undefined) {
      throw new Error('redo_digest_missing');
    }
    const kept = new Set<string>();
    for (const item of this.digest.items) {
      kept.add(archiveId(this.day, item));
    }
    const purge = new Set<string>();
    for (const item of removed) {
      const id = archiveId(this.day, item);
      if (!this.guarded.has(id) && !kept.has(id)) {
        purge.add(id);
      }
    }
    this.archive = this.archive.filter((item: StoredItem): boolean => !purge.has(item.id));
    const seen = new Set<string>();
    const origins = new Set<string>();
    for (const entry of this.archive) {
      seen.add(entry.id);
      if (entry.rowId) {
        origins.add(entry.rowId);
      }
    }
    for (const item of added) {
      const id = archiveId(this.day, item);
      if (this.guarded.has(id) || seen.has(id) || (item.rowId && origins.has(item.rowId))) {
        continue;
      }
      this.archive.push({ day: this.day, id: id, content: item.content, kind: item.kind, category: item.category,
        due: item.due, who: item.who, createdAt: Date.now(), rowId: item.rowId ?? '' });
      seen.add(id);
      if (item.rowId) {
        origins.add(item.rowId);
      }
    }
  }

  save(scope: string, title: string): number {
    const snap: RedoSnapshot = {
      version: 2, day: this.day, at: Date.now(), scope: scope, title: title,
      before: this.before, after: this.copy(), protectedIds: Array.from(this.guarded).sort()
    };
    this.persist(JSON.stringify(snap));
    return snap.at;
  }

  private persist(snapshot?: string, writeRows: boolean = this.fresh.length > 0): void {
    const writes: BatchWrite[] = [];
    if (writeRows) {
      writes.push({ name: `transcripts/${this.day}.jsonl`, text: encodeRows(this.rows) });
    }
    if (this.digest !== undefined && !same(this.before.digest, this.digest)) {
      writes.push({ name: `digest/${this.day}.json`, text: JSON.stringify(this.digest) });
    }
    if (!same(this.before.stars, this.stars)) {
      writes.push({ name: 'stars.json', text: JSON.stringify(this.otherStars.concat(this.stars)) });
    }
    if (!same(this.before.archive, this.archive)) {
      writes.push({ name: 'items.json', text: JSON.stringify(this.otherItems.concat(this.archive)) });
    }
    writes.push({ name: REDO_SNAPSHOT, text: snapshot });
    AtomicBatch.commit(this.ctx, this.day, writes);
    SegmentStore.dropTranscriptCache(this.day);
  }

  /** 撤销只回填本次替换过的录音段，保留后录入的原话和其它日期的数据。 */
  static undo(ctx: common.Context, snap: RedoSnapshot): void {
    const input = RedoEdit.load(ctx, snap.day);
    const edit = new RedoEdit(ctx, snap.day, input, []);
    const after = snap.after;
    const rows = input.rows.slice(0, after.order.length);
    if (!same(rows.map((row: TranscriptRow): string => row.id), after.order) ||
      !same(RedoRows.expand(input.rows, after.rows), after.rows) ||
      !same(edit.digest, after.digest) || !same(edit.stars, after.stars) ||
      !same(edit.archive, after.archive) || !same(Array.from(edit.guarded).sort(), snap.protectedIds)) {
      throw new Error('redo_source_changed');
    }
    const before = snap.before;
    if (before.rows.length > 0) {
      const originals = new Map<string, TranscriptRow>();
      for (const row of RedoRows.replace(rows, before.rows)) {
        originals.set(row.id, row);
      }
      const restored: TranscriptRow[] = [];
      for (const id of before.order) {
        const old = originals.get(id);
        if (old === undefined) {
          throw new Error('redo_source_changed');
        }
        restored.push(old);
      }
      edit.rows = restored.concat(input.rows.slice(after.order.length));
    }
    edit.digest = before.digest;
    edit.stars = before.stars;
    edit.archive = before.archive;
    edit.persist(undefined, before.rows.length > 0);
  }
}
