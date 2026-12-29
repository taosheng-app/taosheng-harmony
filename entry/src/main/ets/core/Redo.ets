import { EventRows } from './EventRows';
/**
 * 重做（对齐原版 redo/RedoContract + RedoEngine）。
 *
 * 原版四档范围，鸿蒙一一对应：
 *  - DigestOnly「只重新整理」：原话不动，用当前模型把这段重新整理成事件；
 *  - TranscribeAndDigest「重新转写并整理」：先把这几段的录音重新转成文字，再重新整理；
 *  - TranscribeOnly「只重新转写」：只换原话，事件不动（转好后可以再来整理）；
 *  - Merge 合并（#314 首页多选）：把选中的几件事交给模型重新整理成一件，保留全部原条目与重点，可撤销。
 *
 * 与原有「重新整理」（MemoryStore.runDigest，整天覆盖）的区别：
 *  - 这里只动选中的这几件事所在的时间段，当天其它事件原样保留；
 *  - 重点（stars）、已确认/已完成/改过/删过的条目按原版 commitReplace 的规则保留；
 *  - 留一份「重做前」快照，一天内、最近一次可以撤销（原版卡 219 口径）。
 *
 * 鸿蒙差异（写进文档）：
 *  - 原版事件靠数据库外键，鸿蒙事件 from/to 是当天行号：重新转写会改变行数，
 *    所以转写完必须把当天所有事件与重点按「旧行 → 新行号」重映射（remap）；
 *  - 原版 undo 恢复整张表；鸿蒙保留当天的原话变更、整理、重点和条目快照，不覆盖待办标记；
 *  - 原版选「录音段」按段删；鸿蒙一条原话一行、拆句共用一段 wav，按 base id（去掉 #n）分组处理。
 */
import { PromptPack } from '../i18n/ContentLanguage';
import { UiLanguage } from '../i18n/UiLanguage';
import { RedoEdit, RedoInput, RedoSnapshot } from './RedoEdit';
import { RedoRows, RedoPart } from './RedoRows';
import { RedoJournal, REDO_SNAPSHOT, REDO_MAX_AGE_MS } from './RedoJournal';
import { FileUse } from './FileUse';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtomicFile } from './AtomicFile';
import { Digest, DigestEvent, DigestItem, DigestTodo, DigestIgnored, AskReply } from './Digest';
import { MemoryStore } from './MemoryStore';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { StarRec } from './Stars';
import { Topic } from './Topic';
import { AsrRouter } from './AsrRouter';
import { AppFlags } from './Settings';
import { checkMerge, mergeEvents, MergeCheck, MergeSpan } from './Merge';
import { buildMergeInput, parseMergeReply, rowsOfEvents, mergeConflictReason } from './HomeBatch';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

/** 原版 RedoScope 的三档 + 首页多选「合并」。 */
export const REDO_DIGEST: string = 'digest';
export const REDO_TRANS_DIGEST: string = 'transcribeAndDigest';
export const REDO_TRANS: string = 'transcribe';
export const REDO_MERGE: string = 'merge';

/** 原版 undo 的时效：一天内最近一次。 */
export { REDO_MAX_AGE_MS } from './RedoJournal';

export interface RedoSpan {
  startMs: number;
  endMs: number;
}

/** 重做前的估算（对齐原版 RedoEstimate 里鸿蒙能算的几项）。 */
export interface RedoEstimate {
  events: number;
  lines: number;
  parts: number;
  audioMs: number;
  /** 原声已清、只能改文字的段数（原版 expiredSegments）。 */
  expiredParts: number;
  /** 原声已清、只能重新整理的事件数（原版 expiredEvents）。 */
  expiredEvents: number;
  /** 要重转写的录音里，人工改过几句（重转会覆盖，原版 editedLines）。 */
  editedLines: number;
  /** 手动改过的事件数（重做会覆盖，原版 editedEvents）。 */
  editedEvents: number;
  etaMs: number;
  /** 相邻事件最大间隙（合并判据用，原版 maxGap）。 */
  gapMs: number;
  /** 不能合并时的原因（空串=可合并）。 */
  mergeReason: string;
}

export interface RedoOutcome {
  undoAt?: number;
  ok: boolean;
  /** 新产出的事件数（撤销时是被还原的事件数）。 */
  events: number;
  lines: number;
  parts: number;
  items: number;
  expired: number;
  error: string;
}

/** 单次重做的可选覆盖：重做最重要的价值是换一种转写方式/模型再识别，以提高准确度。 */
export interface RedoOpts {
  /** 单次重做指定转写来源：local/custom/doubao；缺省=全局当前来源。 */
  asrSource?: string;
  /** 单次重做指定整理模型 id（Providers.ProviderRec.id）；缺省=主备默认。 */
  llmProviderId?: string;
  /** 保留社区版的本地合并，不请求整理模型。 */
  localMerge?: boolean;
}

export interface RedoUndoInfo {
  day: string;
  at: number;
  scope: string;
  title: string;
  events: number;
}

function emptyEstimate(): RedoEstimate {
  return { events: 0, lines: 0, parts: 0, audioMs: 0, expiredParts: 0, expiredEvents: 0,
    editedLines: 0, editedEvents: 0, etaMs: 0, gapMs: 0, mergeReason: '' };
}

function fail(msg: string): RedoOutcome {
  return { ok: false, events: 0, lines: 0, parts: 0, items: 0, expired: 0, error: msg };
}

function overlapLen(a: number, b: number, c: number, d: number): number {
  return Math.max(0, Math.min(b, d) - Math.max(a, c));
}

function endOf(r: TranscriptRow): number {
  return r.startMs + (r.durMs > 0 ? r.durMs : 1000);
}

export class Redo {
  static scopeLabel(scope: string): string {
    if (scope === REDO_MERGE) {
      return UiLanguage.text($r('app.string.ui_redo_scope_merge'));
    }
    if (scope === REDO_TRANS) {
      return UiLanguage.text($r('app.string.ui_redo_scope_trans'));
    }
    if (scope === REDO_TRANS_DIGEST) {
      return UiLanguage.text($r('app.string.ui_redo_scope_both'));
    }
    return UiLanguage.text($r('app.string.ui_redo_scope_digest'));
  }

  /** 拆句共用一个 wav：`<base>#3` 的 base 是前面那段。 */
  static baseOf(id: string): string {
    return RedoRows.baseOf(id);
  }

  /** 一件事的真实起止。优先用事件自带的毫秒（整理时就写好了），老数据用行号换算。 */
  static spanOf(rows: TranscriptRow[], ev: DigestEvent): RedoSpan {
    const s: number = ev.startMs !== undefined ? ev.startMs : 0;
    const e: number = ev.endMs !== undefined ? ev.endMs : 0;
    if (s > 0 && e > s) {
      return { startMs: s, endMs: e };
    }
    if (rows.length === 0 || ev.from <= 0) {
      return { startMs: 0, endMs: 0 };
    }
    const ai: number = Math.max(0, Math.min(rows.length - 1, ev.from - 1));
    const bi: number = Math.max(0, Math.min(rows.length - 1, ev.to > 0 ? ev.to - 1 : ev.from - 1));
    return { startMs: rows[ai].startMs, endMs: endOf(rows[bi]) };
  }

  static rowNoOf(rows: TranscriptRow[], id: string): number {
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        return i + 1;
      }
    }
    return 0;
  }

  /** 行与任一段区间相交（原版 `startAt < end AND endAt > start`）。 */
  static rowHit(r: TranscriptRow, spans: RedoSpan[]): boolean {
    const a: number = r.startMs;
    const b: number = endOf(r);
    for (let i = 0; i < spans.length; i++) {
      if (a < spans[i].endMs && spans[i].startMs < b) {
        return true;
      }
    }
    return false;
  }

  static rowsIn(rows: TranscriptRow[], spans: RedoSpan[]): TranscriptRow[] {
    const out: TranscriptRow[] = [];
    for (let i = 0; i < rows.length; i++) {
      if (Redo.rowHit(rows[i], spans)) {
        out.push(rows[i]);
      }
    }
    return out;
  }

  /**
   * 一段毫秒区间落在当天的哪几行：`[首行, 末行]`，找不到给 `[0, 0]`。
   *
   * 重做只把「选中的那几行」交进去整理，模型回的行号是相对这一小撮的；真实文档里要的是
   * 当天行号，靠「相对号 + 起点偏移」在批内混排（有的批起点不为 0、有的模型直接给绝对号）时
   * 会算错（真机踩过：21:55 的事被写成第 1059 行，卡片时间变 `--:--`）。
   * 整理结果本来就带真实起止毫秒，直接用毫秒在当天原话里定位最稳。
   */
  static spanRows(rows: TranscriptRow[], sMs: number, eMs: number): number[] {
    let first: number = 0;
    let last: number = 0;
    for (let i = 0; i < rows.length; i++) {
      const s: number = rows[i].startMs;
      const e: number = endOf(rows[i]);
      if (s < eMs && sMs < e) {
        if (first === 0) {
          first = i + 1;
        }
        last = i + 1;
      }
    }
    return [first, last];
  }

  /**
   * 选中的几件事 → 要重做的区间。
   * 原版 joinNearby：相邻两件挨得近（间隔不超过整理停顿）、中间也没有没选的事，就并成一段一起整理，
   * 这样碎事才有机会合成一件；否则各整各的，碎的还是碎的。
   */
  static spansOf(rows: TranscriptRow[], picked: DigestEvent[], allEvents: DigestEvent[],
    gapMs: number): RedoSpan[] {
    const raw: RedoSpan[] = [];
    for (let i = 0; i < picked.length; i++) {
      const sp: RedoSpan = Redo.spanOf(rows, picked[i]);
      if (sp.endMs > sp.startMs && sp.startMs > 0) {
        raw.push(sp);
      }
    }
    raw.sort((x: RedoSpan, y: RedoSpan): number => x.startMs - y.startMs);
    // 先合并自身的重叠
    const merged: RedoSpan[] = [];
    for (let i = 0; i < raw.length; i++) {
      const last: RedoSpan | undefined = merged.length > 0 ? merged[merged.length - 1] : undefined;
      if (last !== undefined && raw[i].startMs <= last.endMs) {
        if (raw[i].endMs > last.endMs) {
          last.endMs = raw[i].endMs;
        }
      } else {
        merged.push({ startMs: raw[i].startMs, endMs: raw[i].endMs });
      }
    }
    if (gapMs <= 0) {
      return merged;
    }
    const pickedKeys: string[] = [];
    for (let i = 0; i < picked.length; i++) {
      pickedKeys.push(`${picked[i].from}_${picked[i].to}`);
    }
    const out: RedoSpan[] = [];
    for (let i = 0; i < merged.length; i++) {
      const last: RedoSpan | undefined = out.length > 0 ? out[out.length - 1] : undefined;
      if (last !== undefined && merged[i].startMs - last.endMs <= gapMs &&
        Redo.middleAllPicked(allEvents, last.endMs, merged[i].startMs, pickedKeys)) {
        last.endMs = Math.max(last.endMs, merged[i].endMs);
      } else {
        out.push({ startMs: merged[i].startMs, endMs: merged[i].endMs });
      }
    }
    return out;
  }

  /** 两个区间之间有没有「没被选中」的事件（有就不能并段）。 */
  private static middleAllPicked(all: DigestEvent[], from: number, until: number,
    pickedKeys: string[]): boolean {
    for (let i = 0; i < all.length; i++) {
      const ev: DigestEvent = all[i];
      const sms: number | undefined = ev.startMs;
      const s: number = sms !== undefined ? sms : 0;
      if (s < from || s >= until) {
        continue;
      }
      if (pickedKeys.indexOf(`${ev.from}_${ev.to}`) < 0) {
        return false;
      }
    }
    return true;
  }

  static estimateSegments(ctx: common.Context, day: string, ids: string[]): RedoEstimate {
    const out = emptyEstimate();
    const bases = new Set<string>(ids);
    const selected = SegmentStore.loadTranscripts(ctx, day).filter((r: TranscriptRow): boolean =>
      bases.has(RedoRows.baseOf(r.id)));
    out.lines = selected.length;
    const parts = RedoRows.partsOf(selected);
    out.parts = parts.length;
    for (const part of parts) {
      if (!SegmentStore.findSegment(ctx, part.rows[0])) {
        out.expiredParts++;
        continue;
      }
      for (const row of part.rows) {
        if (row.textManual) {
          out.editedLines++;
        }
        out.audioMs += Math.max(row.durMs, 0);
      }
    }
    out.etaMs = Math.round(out.audioMs * 0.5);
    return out;
  }

  static estimate(ctx: common.Context, day: string, picked: DigestEvent[], scope: string): RedoEstimate {
    const out: RedoEstimate = emptyEstimate();
    out.events = picked.length;
    if (picked.length === 0) {
      return out;
    }
    const rows: TranscriptRow[] = SegmentStore.loadTranscripts(ctx, day);
    const all: DigestEvent[] = MemoryStore.loadDay(ctx, day).events;
    if (scope === REDO_MERGE) {
      const mergeSpans: MergeSpan[] = [];
      for (let i = 0; i < picked.length; i++) {
        const sp: RedoSpan = Redo.spanOf(rows, picked[i]);
        mergeSpans.push({ startMs: sp.startMs, endMs: sp.endMs });
        const ea: number = picked[i].editedAt !== undefined ? picked[i].editedAt as number : 0;
        if (ea > 0) {
          out.editedEvents++;
        }
      }
      const mc: MergeCheck = checkMerge(mergeSpans);
      out.gapMs = mc.gapMs;
      const conflict: string = mergeConflictReason(picked, all);
      out.mergeReason = mc.reason !== '' ? mc.reason : conflict;
      const rowsForMerge: TranscriptRow[] = rowsOfEvents(picked, rows);
      out.lines = rowsForMerge.length;
      for (let i = 0; i < rowsForMerge.length; i++) {
        if (rowsForMerge[i].textManual === true) {
          out.editedLines++;
        }
      }
      out.etaMs = 15000;
      return out;
    }
    const spans: RedoSpan[] = Redo.spansOf(rows, picked, all, 0);
    if (spans.length === 0) {
      return out;
    }
    const selected = rowsOfEvents(picked, rows);
    const sel = scope === REDO_DIGEST ? selected : RedoRows.expand(rows, selected);
    out.lines = sel.length;
    for (let i = 0; i < sel.length; i++) {
      out.audioMs += sel[i].durMs > 0 ? sel[i].durMs : 0;
      if (sel[i].textManual === true) {
        out.editedLines++;
      }
    }
    for (let i = 0; i < picked.length; i++) {
      const ea: number = picked[i].editedAt !== undefined ? picked[i].editedAt as number : 0;
      if (ea > 0) {
        out.editedEvents++;
      }
    }
    const parts: RedoPart[] = RedoRows.partsOf(sel);
    out.parts = parts.length;
    let alive: number = 0;
    let aliveMs: number = 0;
    for (let i = 0; i < parts.length; i++) {
      const path: string = SegmentStore.findSegment(ctx, parts[i].rows[0]);
      if (path === '') {
        out.expiredParts++;
      } else {
        alive++;
        for (let k = 0; k < parts[i].rows.length; k++) {
          aliveMs += parts[i].rows[k].durMs > 0 ? parts[i].rows[k].durMs : 0;
        }
      }
    }
    out.audioMs = aliveMs;
    // 事件级过期：这件事覆盖的段一个都还在才算能重转写
    for (let i = 0; i < picked.length; i++) {
      const sp: RedoSpan = Redo.spanOf(rows, picked[i]);
      let has: boolean = false;
      for (let k = 0; k < parts.length; k++) {
        if (SegmentStore.findSegment(ctx, parts[k].rows[0]) === '') {
          continue;
        }
        for (let m = 0; m < parts[k].rows.length; m++) {
          const r: TranscriptRow = parts[k].rows[m];
          if (overlapLen(sp.startMs, sp.endMs, r.startMs, endOf(r)) > 0) {
            has = true;
            break;
          }
        }
        if (has) {
          break;
        }
      }
      if (!has) {
        out.expiredEvents++;
      }
    }
    // 估算：转写按本机经验 0.5 倍音频耗时（云端串行），整理每段 15 秒（原版 15_000 * ranges）
    if (scope !== REDO_DIGEST) {
      out.etaMs += Math.round(aliveMs * 0.5);
    }
    if (scope !== REDO_TRANS) {
      out.etaMs += 15000 * spans.length;
    }
    if (alive === 0 && scope !== REDO_DIGEST) {
      out.etaMs = 15000 * spans.length;
    }
    return out;
  }

  /** 所有推理结束且原始记录仍有效时才提交，一次只运行一个重做任务。 */
  private static active: boolean = false;

  static async run(ctx: common.Context, day: string, picked: DigestEvent[], scope: string,
    onStage: (stage: string) => void, opts?: RedoOpts): Promise<RedoOutcome> {
    return Redo.execute(ctx, day, picked, scope, onStage, opts);
  }

  static async retranscribeSegments(ctx: common.Context, day: string, baseIds: string[],
    onStage: (stage: string) => void, asrSource: string = ''): Promise<RedoOutcome> {
    return Redo.execute(ctx, day, [], REDO_TRANS, onStage, { asrSource: asrSource }, baseIds);
  }

  private static async execute(ctx: common.Context, day: string, picked: DigestEvent[], scope: string,
    onStage: (stage: string) => void, opts?: RedoOpts, baseIds?: string[]): Promise<RedoOutcome> {
    if (Redo.active) {
      return fail(UiLanguage.text($r('app.string.ui_redo_busy')));
    }
    Redo.active = true;
    try {
      const input = RedoEdit.load(ctx, day);
      if (input.rows.length === 0) {
        return fail(UiLanguage.text($r('app.string.ui_redo_no_rows')));
      }
      const source = AsrRouter.resolve(opts?.asrSource);
      const llm: string = opts?.llmProviderId ?? '';
      if (baseIds === undefined) {
        if (picked.length === 0) {
          return fail(UiLanguage.text($r('app.string.ui_redo_pick')));
        }
        Redo.checkSelection(picked, input.digest?.events ?? []);
      }
      if (scope === REDO_MERGE) {
        return await FileUse.during<RedoOutcome>(() => Redo.runMerge(ctx, day, picked, onStage, llm, input, opts?.localMerge === true));
      }
      return await FileUse.during<RedoOutcome>(() =>
        Redo.runWithFiles(ctx, day, picked, scope, onStage, source, llm, input, baseIds));
    } catch (e) {
      const code = (e as Error).message;
      if (code === 'redo_source_changed') {
        return fail(UiLanguage.text($r('app.string.ui_redo_changed')));
      }
      log('redo_failed', scope);
      return fail(UiLanguage.text($r('app.string.ui_redo_failed')));
    } finally {
      Redo.active = false;
      onStage('');
    }
  }

  /** 防止弹窗打开后发生编辑或删除，又用旧标题去覆盖新记录。 */
  private static checkSelection(picked: DigestEvent[], all: DigestEvent[]): void {
    const seen = new Set<string>();
    for (const pick of picked) {
      const key = `${pick.from}_${pick.to}`;
      const match = all.filter((e: DigestEvent): boolean => e.from === pick.from && e.to === pick.to);
      if (seen.has(key) || match.length !== 1 || match[0].title !== pick.title ||
        match[0].summary !== pick.summary || JSON.stringify(match[0].rowIds) !== JSON.stringify(pick.rowIds) || (match[0].editedAt ?? 0) !== (pick.editedAt ?? 0) ||
        (match[0].topicId ?? 0) > 0) {
        throw new Error('redo_source_changed');
      }
      seen.add(key);
    }
  }

  private static async runWithFiles(ctx: common.Context, day: string, picked: DigestEvent[], scope: string,
    onStage: (stage: string) => void, source: string, llm: string, input: RedoInput,
    baseIds?: string[]): Promise<RedoOutcome> {
    if (scope !== REDO_DIGEST && scope !== REDO_TRANS_DIGEST && scope !== REDO_TRANS) {
      return fail(UiLanguage.text($r('app.string.ui_redo_pick')));
    }
    const rows0 = input.rows;
    const spans = Redo.spansOf(rows0, picked, input.digest?.events ?? [], AppFlags.autoDigestIntervalMin * 60000);
    const ids = new Set<string>(baseIds ?? []);
    const selected = baseIds !== undefined ?
      rows0.filter((r: TranscriptRow): boolean => ids.has(RedoRows.baseOf(r.id))) : rowsOfEvents(picked, rows0);
    if (selected.length === 0) {
      return fail(UiLanguage.text($r('app.string.ui_redo_empty')));
    }
    if (scope !== REDO_TRANS && !Digest.load(ctx) && !llm) {
      return fail(UiLanguage.text($r('app.string.ui_redo_no_model')));
    }
    const sel = scope === REDO_DIGEST ? selected : RedoRows.expand(rows0, selected);
    // 同一音频片段含未选原话时，整段重转会连带覆盖它们。仍允许只重新整理。
    if (!baseIds && sel.length !== selected.length &&
      (picked.some((event: DigestEvent) => !!event.sourceEventId || event.rowIds !== undefined) ||
        sel.some((row: TranscriptRow) => row.playbackDigest === 1))) {
      return fail(UiLanguage.text($r('app.string.ui_redo_shared_audio')));
    }
    const fresh: TranscriptRow[] = [];
    let parts: number = 0;
    let expired: number = 0;
    if (scope !== REDO_DIGEST) {
      if (source === '' || !AsrRouter.ready(ctx, source)) {
        return fail(UiLanguage.text($r('app.string.ui_redo_no_asr')));
      }
      const groups = RedoRows.partsOf(sel);
      for (let i = 0; i < groups.length; i++) {
        onStage(UiLanguage.text($r('app.string.ui_redo_progress'), [`${i + 1}`, `${groups.length}`]));
        const g = groups[i];
        const path: string = SegmentStore.findSegment(ctx, g.rows[0]);
        if (path === '') {
          expired++;
          continue;
        }
        const result = await AsrRouter.transcribe(ctx, path, source, g.startMs, g.rows[0].importKind);
        if (!result.ok) {
          return fail(UiLanguage.text($r('app.string.ui_redo_part_failed'), [`${i + 1}`]));
        }
        const next = RedoRows.build(day, g.base, g.startMs, g.rows, result);
        if (next.length === 0) {
          expired++;
          continue;
        }
        for (const line of next) {
          fresh.push(line);
        }
        parts++;
      }
      if (parts === 0) {
        return fail(UiLanguage.text($r('app.string.ui_redo_all_expired')));
      }
    }

    const events: DigestEvent[] = [];
    const items: DigestItem[] = [];
    if (scope !== REDO_TRANS) {
      onStage(UiLanguage.text($r('app.string.ui_redo_scope_digest')));
      const projected = RedoRows.replace(rows0, fresh);
      const selectedBases = new Set<string>(selected.map((row: TranscriptRow) => RedoRows.baseOf(row.id)));
      const eligible = fresh.length ?
        projected.filter((row: TranscriptRow) => selectedBases.has(RedoRows.baseOf(row.id))) : selected;
      const todos: DigestTodo[] = MemoryStore.digestTodos(ctx);
      const ignored: DigestIgnored[] = MemoryStore.digestIgnored(ctx);
      const pack = new PromptPack(ctx);
      // 非连续区间分别处理。原话索引始终以预计写回的整天为准，不把中间未选的记录合在一起。
      for (const span of spans) {
        const rows = Topic.outside(ctx, Redo.rowsIn(eligible, [span]));
        if (rows.length === 0) {
          return fail(UiLanguage.text($r('app.string.ui_redo_empty_range')));
        }
        const res = await Digest.run(ctx, rows, day, todos, ignored, undefined, false, llm, false, projected, pack);
        if (res.events.length === 0) {
          return fail(res.note === 'broadcast' ? UiLanguage.text($r('app.string.ui_redo_broadcast')) : UiLanguage.text($r('app.string.ui_redo_model_empty')));
        }
        for (const event of res.events) {
          if (event.from <= 0 || event.to < event.from || event.to > projected.length) {
            return fail(UiLanguage.text($r('app.string.ui_redo_model_empty')));
          }
          events.push(event);
        }
        for (const item of res.items) {
          items.push(item);
        }
      }
      MemoryStore.applyPeopleEditsToBatch(projected, picked, events, items);
    }
    const edit = new RedoEdit(ctx, day, input, fresh);
    const added: number = scope === REDO_TRANS ? 0 : Redo.replaceEvents(edit, picked, events, items);
    const title = baseIds !== undefined ? UiLanguage.text($r('app.string.ui_redo_raw_title'), [`${parts}`]) :
      UiLanguage.text($r('app.string.ui_redo_title'), [`${picked.length}`]);
    const undoAt = edit.save(scope, title);
    log('redo_done', `${scope}:${events.length}e/${added}i/${parts}p/${expired}expired`);
    return { ok: true, undoAt: undoAt, events: events.length, lines: sel.length, parts: parts, items: added,
      expired: expired, error: '' };
  }

  /**
   * 合并（对齐原版 RedoEngine.runMerge / MergePrompt）：
   * - 至少 2 件、相邻最大间隙 < 30 分钟、必须有原话；
   * - 送给模型的是各件已整理好的标题/摘要/要点（不重读长原话），由 merge.md 重新整理成一件；
   * - 新事件覆盖从最早原话开始到最晚原话结束，from/to 指向全部选中原话；
   * - 保留全部原条目、不改条目状态；重点继承（任一原事件为重点则新事件为重点）；
   * - 快照存整天 events/items 与当天重点，undo 时一并还原。
   */
  private static async runMerge(ctx: common.Context, day: string, picked: DigestEvent[],
    onStage: (stage: string) => void, llmProviderId: string, input: RedoInput,
    local: boolean): Promise<RedoOutcome> {
    if (picked.length < 2) {
      return fail(UiLanguage.text($r('app.string.ui_redo_merge_min')));
    }
    const rows0 = input.rows;
    if (rows0.length === 0) {
      return fail(UiLanguage.text($r('app.string.ui_redo_no_rows')));
    }
    const spans: MergeSpan[] = [];
    for (let i = 0; i < picked.length; i++) {
      const sp: RedoSpan = Redo.spanOf(rows0, picked[i]);
      spans.push({ startMs: sp.startMs, endMs: sp.endMs });
    }
    const mc: MergeCheck = checkMerge(spans);
    if (!mc.ok) {
      return fail(mc.reason);
    }
    const lines: TranscriptRow[] = rowsOfEvents(picked, rows0);
    if (lines.length === 0) {
      return fail(UiLanguage.text($r('app.string.ui_redo_merge_rows')));
    }
    const firstNo: number = Redo.rowNoOf(rows0, lines[0].id);
    const lastNo: number = Redo.rowNoOf(rows0, lines[lines.length - 1].id);
    if (firstNo <= 0 || lastNo < firstNo) {
      return fail(UiLanguage.text($r('app.string.ui_redo_merge_missing')));
    }
    let startMs: number = lines[0].startMs;
    let endMs: number = endOf(lines[lines.length - 1]);
    for (let i = 0; i < picked.length; i++) {
      const sp: RedoSpan = Redo.spanOf(rows0, picked[i]);
      if (sp.startMs > 0 && sp.startMs < startMs) {
        startMs = sp.startMs;
      }
      if (sp.endMs > endMs) {
        endMs = sp.endMs;
      }
    }
    const all: DigestEvent[] = input.digest?.events ?? [];
    const conflict: string = mergeConflictReason(picked, all);
    if (conflict !== '') {
      return fail(conflict);
    }
    onStage(UiLanguage.text($r('app.string.ui_redo_merging')));
    let merged: DigestEvent | undefined = undefined;
    if (local) {
      merged = mergeEvents(picked);
      if (merged !== undefined) {
        merged.from = firstNo;
        merged.to = lastNo;
        merged.startMs = startMs;
        merged.endMs = endMs;
      }
    } else {
      if (!Digest.load(ctx) && !llmProviderId) {
        return fail(UiLanguage.text($r('app.string.ui_redo_no_model')));
      }
      const pack = new PromptPack(ctx);
      const system: string = Digest.mergePromptFor(ctx, day, pack);
      const user: string = buildMergeInput(picked, rows0, pack);
      const reply: AskReply = await Digest.ask(ctx, system, user, '合并', llmProviderId);
      merged = parseMergeReply(reply.content, firstNo, lastNo, startMs, endMs);
    }
    if (merged === undefined) {
      return fail(UiLanguage.text($r('app.string.ui_redo_merge_failed')));
    }
    const edit = new RedoEdit(ctx, day, input, []);
    merged.rowIds = lines.map((r: TranscriptRow) => r.id);
    MemoryStore.applyPeopleEditsToBatch(rows0, picked, [merged], []);
    Redo.replaceEvents(edit, picked, [merged], [], true);
    const undoAt = edit.save(REDO_MERGE, UiLanguage.text($r('app.string.ui_redo_merge_title'), [`${picked.length}`]));
    return { ok: true, undoAt: undoAt, events: 1, lines: lines.length, parts: 0, items: 0, expired: 0, error: '' };
  }

  private static replaceEvents(edit: RedoEdit, picked: DigestEvent[], fresh: DigestEvent[],
    items: DigestItem[], merge: boolean = false): number {
    const dg = edit.digest;
    if (dg === undefined || fresh.length === 0) {
      throw new Error('redo_source_changed');
    }
    const hit: DigestEvent[] = [];
    const kept: DigestEvent[] = [];
    for (let i: number = 0; i < dg.events.length; i++) {
      if (edit.wasSelected(i, picked)) {
        hit.push(dg.events[i]);
      } else {
        kept.push(dg.events[i]);
      }
    }
    if (hit.length !== picked.length) {
      throw new Error('redo_source_changed');
    }
    const nextStars: StarRec[] = [];
    const inherit = new Map<number, StarRec>();
    for (const star of edit.stars) {
      const match = hit.find((event: DigestEvent): boolean => event.from === star.from && event.to === star.to);
      if (match === undefined) {
        nextStars.push(star);
        continue;
      }
      const span = Redo.spanOf(edit.rows, match);
      let best: number = 0;
      let score: number = -Infinity;
      for (let i: number = 0; i < fresh.length; i++) {
        const now = Redo.spanOf(edit.rows, fresh[i]);
        const overlap = Math.min(span.endMs, now.endMs) - Math.max(span.startMs, now.startMs);
        if (overlap > score) {
          best = i;
          score = overlap;
        }
      }
      const old = inherit.get(best);
      if (old === undefined || old.at > star.at) {
        const event = fresh[best];
        inherit.set(best, { day: edit.day, from: event.from, to: event.to, title: event.title, at: star.at });
      }
    }
    inherit.forEach((star: StarRec) => {
      nextStars.push(star);
    });
    edit.stars = nextStars;
    dg.events = kept.concat(fresh).sort((a: DigestEvent, b: DigestEvent): number =>
      Redo.spanOf(edit.rows, a).startMs - Redo.spanOf(edit.rows, b).startMs || a.from - b.from);
    if (merge) {
      return 0;
    }
    // 原记录有明确出处、属于本次选择、且用户尚未处理，才允许用新条目替换。
    const index = new EventRows(edit.rows);
    const selected = index.ids(hit);
    const unselected = index.ids(kept);
    const removed: DigestItem[] = [];
    const next: DigestItem[] = [];
    const seen = new Set<string>();
    const protectedRows = new Set<string>();
    for (const item of dg.items) {
      const guarded = edit.guarded.has(MemoryStore.todoId(edit.day, item.content));
      if (item.rowId && selected.has(item.rowId) && !unselected.has(item.rowId) && !guarded) {
        removed.push(item);
      } else {
        next.push(item);
        seen.add(`${item.category}|${item.content}`);
        if (guarded && item.rowId) {
          protectedRows.add(item.rowId);
        }
      }
    }
    const added: DigestItem[] = [];
    for (const item of items) {
      const key = `${item.category}|${item.content}`;
      if (!seen.has(key) && !edit.guarded.has(MemoryStore.todoId(edit.day, item.content)) &&
        (!item.rowId || !protectedRows.has(item.rowId))) {
        next.push(item);
        added.push(item);
        seen.add(key);
      }
    }
    dg.items = next;
    edit.updateItems(removed, added);
    return added.length;
  }

  static undoInfo(ctx: common.Context): RedoUndoInfo | undefined {
    const snap = Redo.readSnap(ctx);
    if (snap === undefined) {
      return undefined;
    }
    return { day: snap.day, at: snap.at, scope: snap.scope, title: snap.title,
      events: snap.after.digest?.events.length ?? 0 };
  }

  static undo(ctx: common.Context, expectedAt: number = 0): RedoOutcome {
    if (Redo.active) {
      return fail(UiLanguage.text($r('app.string.ui_redo_busy')));
    }
    const snap = Redo.readSnap(ctx);
    if (snap === undefined) {
      return fail(UiLanguage.text($r('app.string.ui_redo_undo_no')));
    }
    if (expectedAt > 0 && expectedAt !== snap.at) {
      return fail(UiLanguage.text($r('app.string.ui_redo_unavailable')));
    }
    try {
      RedoEdit.undo(ctx, snap);
      return { ok: true, events: snap.before.digest?.events.length ?? 0, lines: snap.before.rows.length,
        parts: RedoRows.partsOf(snap.before.rows).length, items: snap.before.digest?.items.length ?? 0,
        expired: 0, error: '' };
    } catch (e) {
      if ((e as Error).message === 'redo_source_changed') {
        Redo.dropUndo(ctx);
        return fail(UiLanguage.text($r('app.string.ui_redo_undo_changed')));
      }
      return fail(UiLanguage.text($r('app.string.ui_redo_undo_failed')));
    }
  }

  static dropUndo(ctx: common.Context): void {
    try {
      RedoJournal.discard(ctx);
    } catch (_) {
      log('redo_snapshot_discard_failed', 1);
    }
  }

  private static readSnap(ctx: common.Context): RedoSnapshot | undefined {
    try {
      const path = `${ctx.filesDir}/${REDO_SNAPSHOT}`;
      if (!fileIo.accessSync(path)) {
        return undefined;
      }
      const snap = JSON.parse(AtomicFile.readText(path)) as RedoSnapshot;
      if (snap.version !== 2 || !snap.before || !snap.after || !Number.isFinite(snap.at) ||
        Date.now() - snap.at > REDO_MAX_AGE_MS) {
        Redo.dropUndo(ctx);
        return undefined;
      }
      return snap;
    } catch (_) {
      log('redo_snapshot_read_failed', 1);
      return undefined;
    }
  }
}
