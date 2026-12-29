import { Topic } from './Topic';
import { MarkRec } from './Marks';
import { EventRows } from './EventRows';
/**
 * 隐私删除（对齐原版「这段别记」/ PrivacyContract）：
 * 按时间范围、最近 N 分钟、或一件事，把录音段、原话、由它们整理出的事件和条目一起彻底删掉。
 *
 * 原版口径（PrivacyRules / RoomPrivacyActions）：
 *  - 时间段内（起点落在 [from, until]，两端都含）：录音段、原话、整件落在区间里的事件、依据被删原话的条目一起删；
 *  - 跨区间的事件保留，只删属于区间的原话，剩下的事件按新行号重新编号（鸿蒙版事件 from/to 是当天行号）；
 *  - 手动标记（marks）按时间删；标重点命中整件删，剩下的跟着重新编号；
 *  - 已确认寻物记录、每日回顾、问问历史保留；
 *  - 夜间记录（睡眠、鼾声、咳嗽）不随时间线删除（原版只有「全部清除」才清夜里，鸿蒙没有全部清除入口）；
 *  - 正在转写、还没落成原话的那一段，起点在区间里也一并丢掉（wav + 待识别表），并留墓碑挡住慢半拍写回；
 *  - 已推到坚果云 / 邮箱的旧文档、旧备份在远端，涛声不删远端文件，要用户自己去删（原版卡 214 同口径）；
 *    本地备份是整包重打的，下一次备份自然不再包含被删内容。
 */
import { ImportRecords } from './imports/ImportRecords';
import { RedoJournal } from './RedoJournal';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { AtomicFile } from './AtomicFile';
import { PlaybackReview } from './playback/PlaybackReview';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DigestEvent, DigestItem } from './Digest';
import { MemoryStore } from './MemoryStore';
import { SegmentStore, TranscriptRow, PendingJob } from './SegmentStore';
import { Stars, StarRec } from './Stars';
import { MarkBook } from './MarkBook';
import { StarWatch } from './StarWatch';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

/** 预览：这一段里会删掉多少（原版 ForgetPreview 的段数 + 时长，鸿蒙另给事件/条目数方便确认）。 */
export interface PrivacyPreview {
  lines: number;
  audioMs: number;
  events: number;
  items: number;
}

/** 删除结果（同构原版 ForgetResult）：parts=删掉的录音段文件数，lines=原话条数，events=整件删掉的事件，items=删掉的条目，marks/stars=删掉的手动标记与重点。 */
/** #316 原话多选删除结果：只删录音段和原话，整理出的事件保留。 */
export interface SegmentDeleteResult {
  ok: boolean;
  parts: number;
  lines: number;
  error: string;
}

export interface PrivacyResult {
  parts: number;
  lines: number;
  events: number;
  items: number;
  marks: number;
  stars: number;
}

interface DigestFile {
  events?: DigestEvent[];
  items?: DigestItem[];
  promptVer?: Object;
}

function emptyResult(): PrivacyResult {
  return { parts: 0, lines: 0, events: 0, items: 0, marks: 0, stars: 0 };
}

function emptyPreview(): PrivacyPreview {
  return { lines: 0, audioMs: 0, events: 0, items: 0 };
}

interface DayRemoval {
  day: string;
  rows: TranscriptRow[];
  mask: boolean[];
  marks: MarkRec[];
}

export class Privacy {
  private static index(ctx: common.Context, rows: TranscriptRow[]): EventRows {
    return new EventRows(rows, (id: number, range: TranscriptRow[]): TranscriptRow[] => {
      const topic = Topic.byId(ctx, id);
      return topic ? range.filter((r: TranscriptRow) => Topic.includesRow(topic, r)) : [];
    });
  }


  /** 原版 PrivacyRules.recentStart：最近 N 分钟从哪一刻算起。 */
  static recentStart(minutes: number, until: number): number {
    return until - minutes * 60000;
  }

  /** 原版 PrivacyDao.recent 的命中口径：行起点落在 [from, until]（两端都含）。 */
  static hit(row: TranscriptRow, from: number, until: number): boolean {
    return row.startMs >= from && row.startMs <= until;
  }

  /** 预览：这段区间里会被删掉多少条原话、多长时间、几件事、几条提取。 */
  static previewRange(ctx: common.Context, from: number, until: number,
    includePending: boolean = true): PrivacyPreview {
    let a: number = from;
    let b: number = until;
    if (a > b) {
      const t: number = a;
      a = b;
      b = t;
    }
    const out: PrivacyPreview = emptyPreview();
    if (includePending) {
      for (const clip of PlaybackReview.range(ctx, a, b, false)) out.audioMs += clip.duration;
    }
    const days: string[] = MemoryStore.allDays(ctx);
    for (let d = 0; d < days.length; d++) {
      const day: string = days[d];
      const rows: TranscriptRow[] = SegmentStore.loadTranscripts(ctx, day);
      if (rows.length === 0) {
        continue;
      }
      const removed = new Set<string>();
      for (const row of rows) {
        if (!Privacy.hit(row, a, b)) continue;
        out.lines++;
        out.audioMs += Math.max(0, row.durMs || 0);
        removed.add(row.id);
      }
      if (!removed.size) continue;
      const dg: DigestFile | undefined = Privacy.readDigest(ctx, day);
      if (dg === undefined) {
        continue;
      }
      const index = Privacy.index(ctx, rows);
      for (const e of dg.events ?? []) {
        const members = index.lines(e);
        if (members.length && members.every((r: TranscriptRow) => removed.has(r.id))) out.events++;
      }
      const its: DigestItem[] = dg.items !== undefined ? dg.items : [];
      for (let i = 0; i < its.length; i++) {
        const rid: string = its[i].rowId !== undefined ? its[i].rowId as string : '';
        if (rid !== '' && removed.has(rid)) {
          out.items++;
        }
      }
    }
    return out;
  }

  /** 按时间范围彻底删（两端都含）。返回删了什么，方便界面报数。 */
  static deleteRange(ctx: common.Context, from: number, until: number, includePending: boolean = true): PrivacyResult {
    let a: number = from;
    let b: number = until;
    if (a > b) {
      const t: number = a;
      a = b;
      b = t;
    }
    const total: PrivacyResult = emptyResult();
    let originalsSaved = true;
    const days: string[] = MemoryStore.allDays(ctx);
    for (let d = 0; d < days.length; d++) {
      const day: string = days[d];
      const rows: TranscriptRow[] = SegmentStore.loadTranscripts(ctx, day, true);
      if (rows.length === 0) {
        continue;
      }
      const del: boolean[] = [];
      let any: boolean = false;
      for (let i = 0; i < rows.length; i++) {
        const h: boolean = Privacy.hit(rows[i], a, b);
        del.push(h);
        if (h) {
          any = true;
        }
      }
      if (!any) {
        continue;
      }
      const removed = Privacy.eraseRows(ctx, day, rows, del, -1);
      if (!removed.lines) originalsSaved = false;
      Privacy.addInto(total, removed);
    }
    // 尚未转写也可能有标记。整段删除的界面约定包含结束时刻。
    if (originalsSaved) total.marks += MarkBook.forget(ctx, a, b + 1);
    if (includePending) {
      total.parts += Privacy.dropPending(ctx, a, b);
      total.parts += PlaybackReview.range(ctx, a, b, true).length;
    }
    log('privacy_delete_range', `${a}~${b}:${total.parts}p/${total.lines}l/${total.events}e/${total.items}i/${total.marks}m/${total.stars}s`);
    return total;
  }

  /** 删最近 N 分钟：到「现在」为止。 */
  static deleteRecent(ctx: common.Context, minutes: number, now: number = Date.now()): PrivacyResult {
    let m: number = Math.round(minutes);
    if (m < 1) {
      m = 1;
    }
    return Privacy.deleteRange(ctx, Privacy.recentStart(m, now), now);
  }

  /**
   * #316 原版 DeleteSegmentsSheet：按录音段（base id）只删录音与原话，整理出的事件保留。
   * 鸿蒙事件 from/to 是当天行号，删行后把事件与重点重排到剩余行，避免指错。
   */
  static deleteSegments(ctx: common.Context, day: string, baseIds: string[]): SegmentDeleteResult {
    const out: SegmentDeleteResult = { ok: false, parts: 0, lines: 0, error: '' };
    if (baseIds.length === 0) {
      out.error = '先选要删的录音';
      return out;
    }
    const rows = SegmentStore.loadTranscripts(ctx, day, true);
    const dg = Privacy.readDigest(ctx, day, true);
    const del: boolean[] = [];
    const delIds: string[] = [];
    const delBases: string[] = [];
    const paths: Set<string> = new Set<string>();
    for (let i = 0; i < rows.length; i++) {
      del.push(false);
    }
    for (let i = 0; i < rows.length; i++) {
      const b: string = Privacy.baseId(rows[i].id);
      if (baseIds.indexOf(b) < 0) {
        continue;
      }
      del[i] = true;
      delIds.push(rows[i].id);
      if (delBases.indexOf(b) < 0) {
        delBases.push(b);
      }
      out.lines++;
      const p: string = SegmentStore.findSegment(ctx, rows[i]);
      if (p !== '') {
        paths.add(p);
      }
    }
    if (delIds.length === 0) {
      out.error = '选中的录音已经不在了';
      return out;
    }
    if (rows.some((row: TranscriptRow): boolean => !!row.importId)) {
      ImportRecords.forget(ctx, rows, del);
    }
    RedoJournal.discard(ctx, day);
    const spliced: boolean = SegmentStore.spliceRows(ctx, day, delIds, []);
    if (!spliced) {
      out.error = '删除原话失败';
      return out;
    }
    SegmentStore.markPrivacyDeleted(ctx, delBases);
    paths.forEach((p: string) => {
      try {
        if (fileIo.accessSync(p)) {
          fileIo.unlinkSync(p);
          out.parts++;
        }
      } catch (e) {
        log('privacy_seg_unlink_error', `${p}:${e}`);
      }
    });
    const pref: number[] = [0];
    for (let i = 0; i < rows.length; i++) {
      pref.push(pref[i] + (del[i] ? 0 : 1));
    }
    const index = Privacy.index(ctx, rows);
    const remaining = new Map<string, number>();
    rows.forEach((row: TranscriptRow, i: number) => {
      if (!del[i]) remaining.set(row.id, pref[i + 1]);
    });
    const mapped = new Map<string, number[]>();
    if (dg?.events) {
      // 没有原话的旧事件仍保留摘要。使用独立的非行号键，避免星标和邻句共用坐标。
      let detached = 0;
      for (const e of dg.events) detached = Math.min(detached, e.from);
      for (const e of dg.events) {
        const members = index.lines(e);
        if (!members.length) continue;
        const key = e.from + '-' + e.to;
        const ids = members.map((r: TranscriptRow) => r.id).filter((id: string) => remaining.has(id));
        if (ids.length !== members.length) e.rowIds = ids;
        if (ids.length) {
          e.from = remaining.get(ids[0]) ?? e.from;
          e.to = remaining.get(ids[ids.length - 1]) ?? e.to;
        } else {
          detached--;
          e.from = detached;
          e.to = detached;
        }
        mapped.set(key, [e.from, e.to]);
      }
      Privacy.writeDigest(ctx, day, dg);
    }
    const recs: StarRec[] = Stars.load(ctx);
    let starChanged: boolean = false;
    for (let i = 0; i < recs.length; i++) {
      const s: StarRec = recs[i];
      if (s.day !== day || s.from <= 0 || s.to < s.from) {
        continue;
      }
      const m = mapped.get(s.from + '-' + s.to);
      if (!m) continue;
      if (m[0] !== s.from || m[1] !== s.to) {
        StarWatch.forget(ctx, day, s.from, s.to);
        s.from = m[0];
        s.to = m[1];
        starChanged = true;
      }
    }
    if (starChanged) {
      Stars.saveAll(ctx, recs);
    }
    log('privacy_del_segments', `${day}:${delBases.length}seg/${out.lines}行/${out.parts}段`);
    out.ok = true;
    return out;
  }

  /** 删一件事（原版 forgetEvent）：这件事的原话、录音段、事件本身、依据原话的条目一起删。 */
  static forgetEvent(ctx: common.Context, day: string, eventIdx: number): PrivacyResult {
    const dg: DigestFile | undefined = Privacy.readDigest(ctx, day);
    const evs: DigestEvent[] = dg !== undefined && dg.events !== undefined ? dg.events : [];
    if (eventIdx < 0 || eventIdx >= evs.length) {
      log('privacy_forget_event_miss', `${day}:${eventIdx}/${evs.length}`);
      return emptyResult();
    }
    const e: DigestEvent = evs[eventIdx];
    const rows = SegmentStore.loadTranscripts(ctx, day, true);
    const index = Privacy.index(ctx, rows);
    const selected = index.ids([e]);
    const shared = index.ids(evs.filter((other: DigestEvent) => other !== e &&
      (!!other.sourceEventId || other.rowIds !== undefined)));
    const del = rows.map((row: TranscriptRow) =>
      selected.has(row.id) && !shared.has(row.id) && (e.rowIds !== undefined || !!e.sourceEventId || row.playbackDigest !== 1));
    // 跨日来源事件需要用时间窗找到其他日期，具体删除仍按原话身份。
    const plan: DayRemoval[] = [{ day: day, rows: rows, mask: del, marks: MarkBook.forRows(ctx, day, rows, del) }];
    if (e.sourceEventId && e.startMs && e.endMs) {
      const begin = SegmentStore.dayOf(e.startMs);
      const last = SegmentStore.dayOf(e.endMs);
      if (last !== begin) {
        for (const date of MemoryStore.transcriptDays(ctx)) {
          if (date === day || date < begin || date > last) continue;
          const other = SegmentStore.loadTranscripts(ctx, date, true);
          const mask = other.map((row: TranscriptRow) => row.sourceEventId === e.sourceEventId &&
            (!row.sourceEventDay || row.sourceEventDay === day));
          if (!mask.includes(true)) continue;
          Privacy.readDigest(ctx, date, true);
          plan.push({ day: date, rows: other, mask: mask, marks: MarkBook.forRows(ctx, date, other, mask) });
        }
      }
    }
    const r = emptyResult();
    for (const part of plan) {
      const result = Privacy.eraseRows(ctx, part.day, part.rows, part.mask, part.day === day ? eventIdx : -1);
      if (part.day === day && !result.events) return result;
      if (result.lines) {
        for (const mark of part.marks) {
          if (MarkBook.remove(ctx, mark)) result.marks++;
        }
      }
      Privacy.addInto(r, result);
    }
    log('privacy_forget_event', `${day}:${eventIdx}:${r.parts}p/${r.lines}l/${r.events}e/${r.items}i/${r.marks}m/${r.stars}s`);
    return r;
  }

  /**
   * 真删一天：录音段文件、原话行、整理文件（整件命中删、跨区间重新编号）、归档条目、标记、重点。
   * dropEventIdx >= 0 时那件事强制整件删掉（forgetEvent）；del[i] 为 true 的第 i 行被删。
   */
  private static eraseRows(ctx: common.Context, day: string, rows: TranscriptRow[], del: boolean[],
    dropEventIdx: number): PrivacyResult {
    const out: PrivacyResult = emptyResult();
    const dg = Privacy.readDigest(ctx, day, true);
    const delIds: string[] = [];
    const delBase: string[] = [];
    const keptBases = new Set<string>();
    for (let i = 0; i < rows.length; i++) {
      if (del[i]) {
        delIds.push(rows[i].id);
        delBase.push(Privacy.baseId(rows[i].id));
        out.lines++;
      } else {
        keptBases.add(Privacy.baseId(rows[i].id));
      }
    }
    if (rows.some((row: TranscriptRow): boolean => !!row.importId)) {
      ImportRecords.forget(ctx, rows, del);
    }
    RedoJournal.discard(ctx, day);
    // 1) 录音段文件：拆句带 # 后缀的行共用一个段 wav；只要还有没删的行用它，文件就不能删
    const keptPaths: Set<string> = new Set<string>();
    for (let i = 0; i < rows.length; i++) {
      if (del[i]) {
        continue;
      }
      const p: string = SegmentStore.findSegment(ctx, rows[i]);
      if (p !== '') {
        keptPaths.add(p);
      }
    }
    const delPaths: Set<string> = new Set<string>();
    for (let i = 0; i < rows.length; i++) {
      if (!del[i]) {
        continue;
      }
      const p: string = SegmentStore.findSegment(ctx, rows[i]);
      if (p !== '' && !keptPaths.has(p)) {
        delPaths.add(p);
      }
    }
    // 原文写入失败时保留所有音频。未完成的请求不能计作已删除。
    if (delIds.length > 0) {
      if (!SegmentStore.spliceRows(ctx, day, delIds, [])) {
        return emptyResult();
      }
      SegmentStore.markPrivacyDeleted(ctx, delBase.filter((base: string) => !keptBases.has(base)));
    }
    delPaths.forEach((p: string) => {
      try {
        if (fileIo.accessSync(p)) {
          fileIo.unlinkSync(p);
          out.parts++;
        }
      } catch (e) {
        log('privacy_unlink_error', 1);
      }
    });
    const byEvent = Privacy.index(ctx, rows);
    const keptNo = new Map<string, number>();
    const remap = new Map<string, number[]>();
    rows.forEach((row: TranscriptRow, i: number) => {
      if (!del[i]) keptNo.set(row.id, keptNo.size + 1);
    });
    // 3) 当天整理文件：事件整件命中删；跨区间的保留并按新行号重新编号；条目按 rowId 删
    if (dg !== undefined) {
      const evs: DigestEvent[] = dg.events !== undefined ? dg.events : [];
      const keptEvs: DigestEvent[] = [];
      for (let i = 0; i < evs.length; i++) {
        const e: DigestEvent = evs[i];
        const key = e.from + '-' + e.to;
        const members = byEvent.lines(e);
        const remaining = members.filter((row: TranscriptRow) => keptNo.has(row.id));
        if (i === dropEventIdx || (members.length > 0 && !remaining.length)) {
          remap.set(key, []);
          out.events++;
          continue;
        }
        if (remaining.length > 0) {
          e.from = keptNo.get(remaining[0].id) ?? e.from;
          e.to = keptNo.get(remaining[remaining.length - 1].id) ?? e.to;
          if (e.rowIds) e.rowIds = remaining.map((row: TranscriptRow) => row.id);
          remap.set(key, [e.from, e.to]);
        }
        keptEvs.push(e);
      }
      const its: DigestItem[] = dg.items !== undefined ? dg.items : [];
      const keptIts: DigestItem[] = [];
      const purge: string[] = [];
      for (let i = 0; i < its.length; i++) {
        const rid: string = its[i].rowId !== undefined ? its[i].rowId as string : '';
        if (rid !== '' && delIds.indexOf(rid) >= 0) {
          out.items++;
          purge.push(its[i].content);
        } else {
          keptIts.push(its[i]);
        }
      }
      dg.events = keptEvs;
      dg.items = keptIts;
      Privacy.writeDigest(ctx, day, dg);
      if (purge.length > 0) {
        MemoryStore.purgeItems(ctx, day, purge);
      }
    }
    // 4) 重点（stars.json，按当天行号记账）：命中整件删，剩下的重新编号
    const allStars: StarRec[] = Stars.load(ctx);
    const nextStars: StarRec[] = [];
    let starChanged: boolean = false;
    for (let i = 0; i < allStars.length; i++) {
      const s: StarRec = allStars[i];
      if (s.day !== day) {
        nextStars.push(s);
        continue;
      }
      const at = remap.get(s.from + '-' + s.to);
      if (at || (s.from > 0 && s.to >= s.from && s.to <= rows.length)) {
        const nf = at ? at[0] : Privacy.keptBefore(del, s.from - 1) + 1;
        const nt = at ? at[1] : Privacy.keptBefore(del, s.to);
        if (at?.length === 0 || nt < nf) {
          out.stars++;
          starChanged = true;
          StarWatch.forget(ctx, day, s.from, s.to);
          continue;
        }
        if (nf !== s.from || nt !== s.to) {
          StarWatch.forget(ctx, day, s.from, s.to);
          s.from = nf;
          s.to = nt;
          starChanged = true;
        }
        nextStars.push(s);
      } else {
        nextStars.push(s);
      }
    }
    if (starChanged) {
      Stars.saveAll(ctx, nextStars);
    }
    return out;
  }

  /** 还没转写完、挂在 asr_pending 里的段：起点落在区间里就连 wav 一起丢掉，并留墓碑免得又冒出来。 */
  private static dropPending(ctx: common.Context, from: number, until: number): number {
    const jobs: PendingJob[] = SegmentStore.loadPending(ctx);
    if (jobs.length === 0) {
      return 0;
    }
    const kept: PendingJob[] = [];
    const tomb: string[] = [];
    let gone: number = 0;
    for (let i = 0; i < jobs.length; i++) {
      const j: PendingJob = jobs[i];
      if (j.startMs >= from && j.startMs <= until) {
        gone++;
        tomb.push(Privacy.baseId(j.id));
        try {
          if (fileIo.accessSync(j.path)) {
            fileIo.unlinkSync(j.path);
          }
        } catch (e) {
          log('privacy_pending_unlink_error', `${j.path}:${e}`);
        }
      } else {
        kept.push(j);
      }
    }
    if (gone > 0) {
      SegmentStore.markPrivacyDeleted(ctx, tomb);
      SegmentStore.savePending(ctx, kept);
    }
    return gone;
  }

  /** 旧行号 idx 之前还剩几行（行号重排用）。 */
  private static keptBefore(del: boolean[], idx: number): number {
    let n: number = 0;
    const end: number = idx < del.length ? idx : del.length;
    for (let k = 0; k < end; k++) {
      if (!del[k]) {
        n++;
      }
    }
    return n;
  }

  private static baseId(id: string): string {
    const h: number = id.indexOf('#');
    return h >= 0 ? id.substring(0, h) : id;
  }

  private static addInto(total: PrivacyResult, one: PrivacyResult): void {
    total.parts += one.parts;
    total.lines += one.lines;
    total.events += one.events;
    total.items += one.items;
    total.marks += one.marks;
    total.stars += one.stars;
  }

  private static readDigest(ctx: common.Context, day: string, strict: boolean = false): DigestFile | undefined {
    const path: string = `${ctx.filesDir}/digest/${day}.json`;
    if (!fileIo.accessSync(path)) {
      return undefined;
    }
    try {
      const data = JSON.parse(AtomicFile.readText(path)) as DigestFile;
      if (!data || !Array.isArray(data.events) || (data.items !== undefined && !Array.isArray(data.items))) {
        throw new Error('invalid_digest');
      }
      return data;
    } catch (e) {
      if (strict) throw new Error('unreadable_digest');
      log('privacy_digest_read_error', `${day}:${e}`);
      return undefined;
    }
  }

  private static writeDigest(ctx: common.Context, day: string, dg: DigestFile): void {
    const path: string = `${ctx.filesDir}/digest/${day}.json`;
    try {
      AtomicFile.writeText(path, JSON.stringify(dg));
    } catch (e) {
      throw new Error('digest_write_failed');
    }
  }
}
