import { recordingFile } from './recordings/RecordingFile';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { AudioHold } from './push/AudioHold';
import { AudioProtection, beforeCutoff, ProtectedDay } from './AudioProtection';
import { FileUse } from './FileUse';
import { SegmentStore } from './SegmentStore';

interface Candidate {
  path: string;
  size: number;
  stamp: string;
  day: string;
}

interface SessionMeta {
  startedAt: number;
  endedAt: number;
  dataBytes: number;
}

interface Transaction {
  phase: string;
}

export interface CleanupDay {
  day: string;
  bytes: number;
  segs: number;
}

export interface ClipWindow {
  from: number;
  until: number;
}

export interface CleanupPlan {
  window?: ClipWindow;
  kind: string;
  age: number;
  keepStarred: boolean;
  files: Candidate[];
  days: CleanupDay[];
  segs: number;
  bytes: number;
  starSegs: number;
  starBytes: number;
  kept: string;
  blocked: boolean;
}

export interface CleanupResult {
  bytes: number;
  removed: number;
  skipped: number;
  failed: number;
  blocked: boolean;
}

function names(dir: string): string[] {
  if (!fileIo.accessSync(dir)) {
    return [];
  }
  const st = fileIo.lstatSync(dir);
  if (!st.isDirectory() || st.isSymbolicLink()) {
    throw new Error('bad_cleanup_directory');
  }
  return fileIo.listFileSync(dir);
}

function inspect(path: string, day: string, oldest: number): Candidate | undefined {
  const st = fileIo.lstatSync(path);
  const at = st.mtime < 100000000000 ? st.mtime * 1000 : st.mtime;
  if (!st.isFile() || st.isSymbolicLink() || !(at > 0 && at < oldest) || !(st.size > 0)) {
    return undefined;
  }
  return { path: path, size: st.size, day: day, stamp: `${st.ino}/${st.mtimeNs ?? st.mtime}/${st.size}` };
}

function include(out: CleanupPlan, entry: Candidate): void {
  out.files.push(entry);
  out.bytes += entry.size;
  out.segs++;
}

/** 预览和确认都从白名单重新扫描。只删除两次扫描中身份和大小均未变化的文件。 */
export class StorageCleanup {
  static plan(ctx: common.Context, kind: string, days: number, keepStarred: boolean,
    now: number = Date.now(), window?: ClipWindow): CleanupPlan {
    const out: CleanupPlan = {
      window: window, kind: kind, age: days, keepStarred: keepStarred, files: [], days: [], segs: 0, bytes: 0,
      starSegs: 0, starBytes: 0, kept: '', blocked: false,
    };
    try {
      if (FileUse.busy() || !Number.isInteger(days) || days < 0 || days > 365 || !Number.isFinite(now)) {
        out.blocked = true;
      } else if (kind === 'clips') {
        if (!window || !Number.isSafeInteger(window.from) || !Number.isSafeInteger(window.until) ||
          window.from <= 0 || window.until > now || window.until < window.from) {
          out.blocked = true;
        } else {
          StorageCleanup.segments(ctx, new AudioProtection(ctx, keepStarred), out, now);
        }
      } else if (kind === 'audio' || kind === 'segments' || kind === 'sessions') {
        const guard = new AudioProtection(ctx, keepStarred);
        if (kind !== 'sessions') {
          StorageCleanup.segments(ctx, guard, out, now);
        }
        if (kind !== 'segments') {
          StorageCleanup.sessions(ctx, guard, out, now);
        }
      } else if (kind === 'cache') {
        StorageCleanup.cache(ctx, out, now);
      } else if (kind === 'safety') {
        StorageCleanup.safety(ctx, out, now);
      } else {
        out.blocked = true;
      }
    } catch (e) {
      out.blocked = true;
    }
    if (out.blocked) {
      out.files = [];
      out.days = [];
      out.bytes = 0;
      out.segs = 0;
    }
    return out;
  }

  private static segments(ctx: common.Context, guard: AudioProtection, out: CleanupPlan, now: number): void {
    const root: string = ctx.filesDir + '/segments';
    const hold = new AudioHold(ctx, now);
    let pending: number = 0;
    let unconfirmed: number = 0;
    for (const day of names(root)) {
      if (out.window && (day < SegmentStore.dayOf(out.window.from) || day > SegmentStore.dayOf(out.window.until))) continue;
      if (!out.window && !beforeCutoff(day, out.age, now)) {
        continue;
      }
      if (guard.inUse(day)) {
        pending++;
        continue;
      }
      const info: ProtectedDay | undefined = guard.loadDay(ctx, day);
      if (!info) {
        unconfirmed++;
        continue;
      }
      const dir = root + '/' + day;
      const waiting = hold.pending(day);
      if (waiting.size) pending++;
      const count: CleanupDay = { day: day, bytes: 0, segs: 0 };
      for (const name of names(dir)) {
        if (!name.endsWith('.wav') || name.includes('/')) {
          continue;
        }
        // 旧录音刚导入时不要按历史录制日立即过期。以接收日和录制日中更晚的一天起算。
        const imported = /_(\d{13,15})\.wav$/.exec(name);
        if (out.window) {
          const clip = recordingFile(day, name);
          if (!clip || clip.at < out.window.from || clip.at > out.window.until) continue;
        }
        if (!out.window && imported && !beforeCutoff(SegmentStore.dayOf(Number(imported[1])), out.age, now)) {
          continue;
        }
        const entry = inspect(dir + '/' + name, day, out.window ? now : now - 3600000);
        if (!entry) {
          continue;
        }
        if (waiting.has(entry.path)) continue;
        const verdict = guard.eligible(info, entry.path, day, name, entry.size);
        if (verdict === 2) {
          out.starBytes += entry.size;
          out.starSegs++;
        } else if (verdict === 1) {
          include(out, entry);
          count.bytes += entry.size;
          count.segs++;
        }
      }
      if (count.segs > 0) {
        out.days.push(count);
      }
    }
    if (pending || unconfirmed) {
      out.kept = `pending=${pending},guarded=${unconfirmed}`;
    }
  }

  private static sessions(ctx: common.Context, guard: AudioProtection, out: CleanupPlan, now: number): void {
    const root = ctx.filesDir + '/sessions';
    for (const name of names(root)) {
      if (!/^\d{8}-\d{6}(-\d+)?$/.test(name)) {
        continue;
      }
      const dir = root + '/' + name;
      const list = names(dir);
      if (!list.includes('meta.json') || !list.includes('audio.wav')) {
        continue;
      }
      const metaPath = dir + '/meta.json';
      if (!inspect(metaPath, '', now - 3600000)) {
        continue;
      }
      const meta = JSON.parse(AtomicFile.readText(metaPath)) as SessionMeta;
      if (!meta || !Number.isFinite(meta.startedAt) || !Number.isFinite(meta.endedAt) ||
        meta.endedAt <= meta.startedAt || meta.endedAt >= now - 3600000) {
        continue;
      }
      const day: string = SegmentStore.dayOf(meta.endedAt);
      const path = dir + '/audio.wav';
      if (SegmentStore.dayOf(meta.startedAt) !== day || !beforeCutoff(day, out.age, now) ||
        guard.sessionProtected(day, path)) {
        continue;
      }
      const entry = inspect(path, day, now - 3600000);
      if (entry && meta.dataBytes > 0 && entry.size === meta.dataBytes + 44) {
        include(out, entry);
      }
    }
  }

  private static cache(ctx: common.Context, out: CleanupPlan, now: number): void {
    for (const dir of ['quick', 'export', 'export/share', 'export/diary']) {
      if (dir.startsWith('export/') && !names(ctx.filesDir + '/export').includes(dir.substring(7))) {
        continue;
      }
      const root = ctx.filesDir + '/' + dir;
      for (const name of names(root)) {
        if (name.includes('/') || name.startsWith('.') || name.startsWith('orig') ||
          (dir === 'quick' ? name !== 'quick_last.wav' : !/\.(md|json|txt|csv|eml|wav|m4a|png|jpg)$/i.test(name))) {
          continue;
        }
        const entry = inspect(root + '/' + name, '', now - 3600000);
        if (entry) {
          include(out, entry);
        }
      }
    }
  }

  private static safety(ctx: common.Context, out: CleanupPlan, now: number): void {
    const root = ctx.filesDir + '/before-restore';
    const list = names(root);
    if (list.some((name: string) => name.startsWith('pending'))) {
      throw new Error('pending_restore');
    }
    for (const name of list) {
      if (name.startsWith('tx-')) {
        const dir = root + '/' + name;
        if (!names(dir).includes('journal.json')) {
          throw new Error('unknown_transaction');
        }
        const tx: Transaction = JSON.parse(AtomicFile.readText(dir + '/journal.json')) as Transaction;
        if (!tx || (tx.phase !== 'committed' && tx.phase !== 'rolledback')) {
          throw new Error('restore_in_progress');
        }
      }
      if (/^snapshot-[0-9_-]+-[0-9a-f]{8}\.zip(\.enc)?$/.test(name)) {
        const entry = inspect(root + '/' + name, '', now - 3600000);
        if (entry) {
          include(out, entry);
        }
      }
    }
  }

  static apply(ctx: common.Context, preview: CleanupPlan, now: number = Date.now()): CleanupResult {
    const result: CleanupResult = { bytes: 0, removed: 0, skipped: preview.segs, failed: 0, blocked: preview.blocked };
    if (preview.blocked || !preview.files.length) {
      return result;
    }
    const live = StorageCleanup.plan(ctx, preview.kind, preview.age, preview.keepStarred, now, preview.window);
    if (live.blocked) {
      result.blocked = true;
      return result;
    }
    const expected = new Map<string, string>();
    for (const file of preview.files) {
      expected.set(file.path, file.stamp);
    }
    for (const item of live.files) {
      if (expected.get(item.path) !== item.stamp) {
        continue;
      }
      result.skipped--;
      try {
        fileIo.unlinkSync(item.path);
        result.removed++;
        result.bytes += item.size;
      } catch (e) {
        result.failed++;
      }
    }
    return result;
  }
}
