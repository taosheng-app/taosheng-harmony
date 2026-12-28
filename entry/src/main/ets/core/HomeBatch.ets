/**
 * #314 首页事件多选 / 批量菜单的纯逻辑（对齐原版 TodayScreen + CopyContent + MergePrompt）。
 *
 * 只放可单测、无 UI 依赖的逻辑：事件键/行区间、批量复制文本、导出标题与录音段基名、合并提示词输入/解析。
 * UI 状态机在 Record.ets；批量重做/合并执行在 Redo.ets。
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { DigestEvent, DigestItem } from './Digest';
import { TranscriptRow } from './SegmentStore';
import { SpeakerProfile } from './SpeakerProfile';

export const COPY_POINTS: string = 'points';
export const COPY_BOTH: string = 'both';
export const COPY_LINES: string = 'lines';
/** 原版 CopyContent.CLIP_LIMIT：剪贴板太大系统会直接丢掉，留余量。 */
export const CLIP_LIMIT: number = 200000;

export interface EventSpan {
  startMs: number;
  endMs: number;
}

export interface BatchCopyResult {
  text: string;
  total: number;
  fitted: number;
}

export interface BatchExportInfo {
  title: string;
  bases: string[];
  fromMs: number;
  toMs: number;
}

interface RawMerged {
  scene?: string;
  title?: string;
  summary?: string;
  points?: string[];
  people?: string[];
  place?: string | null;
  emotion?: string | null;
  intensity?: number;
  important?: boolean;
}

interface RawMergeResp {
  merged?: RawMerged;
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/** HH:MM */
export function clockOf(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

function weekdayOf(ms: number): string {
  const ws: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  return ws[new Date(ms).getDay()];
}

/** 2026-10-29 周四（与记忆文件 / 单条复制一致）。 */
export function fullDateOf(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${weekdayOf(ms)}`;
}

function dayKeyOf(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function monthDayOf(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

/** 事件在首页/星标/选择里的键：`from-to`（与 HomeEventView.key、Stars.key 同口径）。 */
export function eventKeyOf(e: DigestEvent): string {
  return `${e.from}-${e.to}`;
}

/** 事件真实起止毫秒：优先 startMs/endMs，老数据用 from/to 行号换算。 */
export function spanOfEvent(e: DigestEvent, rows: TranscriptRow[]): EventSpan {
  let s: number = e.startMs !== undefined && e.startMs > 0 ? e.startMs : 0;
  let en: number = e.endMs !== undefined && e.endMs > 0 ? e.endMs : 0;
  if (s <= 0 && e.from >= 1 && e.from <= rows.length) {
    s = rows[e.from - 1].startMs;
  }
  if (en <= s && e.to >= 1 && e.to <= rows.length) {
    const r: TranscriptRow = rows[e.to - 1];
    en = r.startMs + (r.durMs > 0 ? r.durMs : 1000);
  }
  if (en <= s) {
    en = s + 1000;
  }
  return { startMs: s, endMs: en };
}

/** 属于这件事的原话行（rowIds 精确成员优先；老数据按 from/to 1 起区间，无效时按时间窗兜底）。 */
export function rowsOfEvent(e: DigestEvent, rows: TranscriptRow[]): TranscriptRow[] {
  const out: TranscriptRow[] = [];
  if (e.rowIds !== undefined && e.rowIds.length > 0) {
    for (let i = 0; i < rows.length; i++) {
      if (e.rowIds.indexOf(rows[i].id) >= 0) {
        out.push(rows[i]);
      }
    }
    if (out.length > 0) {
      return out;
    }
  }
  if (e.from > 0 && e.to >= e.from && e.to <= rows.length) {
    for (let i = e.from - 1; i < e.to; i++) {
      out.push(rows[i]);
    }
    return out;
  }
  const sp: EventSpan = spanOfEvent(e, rows);
  for (let i = 0; i < rows.length; i++) {
    const r: TranscriptRow = rows[i];
    const end: number = r.startMs + (r.durMs > 0 ? r.durMs : 1000);
    if (end > sp.startMs && r.startMs < sp.endMs) {
      out.push(r);
    }
  }
  return out;
}

/** 多件事的原话行合集（按时间排序、按行 id 去重）。 */
export function rowsOfEvents(events: DigestEvent[], rows: TranscriptRow[]): TranscriptRow[] {
  const seen: Set<string> = new Set<string>();
  const out: TranscriptRow[] = [];
  for (let i = 0; i < events.length; i++) {
    const list: TranscriptRow[] = rowsOfEvent(events[i], rows);
    for (let k = 0; k < list.length; k++) {
      if (!seen.has(list[k].id)) {
        seen.add(list[k].id);
        out.push(list[k]);
      }
    }
  }
  out.sort((a: TranscriptRow, b: TranscriptRow): number => a.startMs - b.startMs);
  return out;
}

/** 拆句 `base#n` 归到同一个录音段。 */
export function baseOfRow(id: string): string {
  const i: number = id.indexOf('#');
  return i > 0 ? id.substring(0, i) : id;
}

export function basesOfEvents(events: DigestEvent[], rows: TranscriptRow[]): string[] {
  const list: TranscriptRow[] = rowsOfEvents(events, rows);
  const out: string[] = [];
  for (let i = 0; i < list.length; i++) {
    const b: string = baseOfRow(list[i].id);
    if (b !== '' && out.indexOf(b) < 0) {
      out.push(b);
    }
  }
  return out;
}

function speakerNameOf(r: TranscriptRow): string {
  const nm: string = r.spkName !== undefined && r.spkName !== null ? r.spkName.trim() : '';
  if (nm !== '') {
    return nm;
  }
  if (r.spkProfile !== undefined && r.spkProfile !== '') {
    return SpeakerProfile.profileName(r.day, r.spkProfile);
  }
  return '';
}

export function speakerLabelOf(r: TranscriptRow): string {
  const nm: string = speakerNameOf(r);
  return nm !== '' ? nm : `说话人${r.speaker + 1}`;
}

/** 属于这件事的提取项：rowId 落在事件行区间；老数据无 rowId 时在原话里找最像的一句（同 EventSheet）。 */
export function eventItemsOf(e: DigestEvent, items: DigestItem[], allRows: TranscriptRow[]): DigestItem[] {
  const rowOrder: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < allRows.length; i++) {
    rowOrder.set(allRows[i].id, i);
  }
  const mine: TranscriptRow[] = rowsOfEvent(e, allRows);
  const out: DigestItem[] = [];
  for (let i = 0; i < items.length; i++) {
    const it: DigestItem = items[i];
    const rowId: string = it.rowId !== undefined ? it.rowId : '';
    if (rowId !== '') {
      if (e.rowIds !== undefined && e.rowIds.length > 0) {
        if (e.rowIds.indexOf(rowId) >= 0) {
          out.push(it);
        }
        continue;
      }
      const at: number | undefined = rowOrder.get(rowId);
      const n: number = at !== undefined ? at + 1 : -1;
      if (n >= e.from && n <= e.to) {
        out.push(it);
      }
      continue;
    }
    const probe: string = it.content.trim();
    if (probe.length >= 4) {
      let hit: boolean = false;
      for (let k = 0; k < mine.length; k++) {
        const tx: string = mine[k].text ? mine[k].text : '';
        if (tx.indexOf(probe.substring(0, Math.min(6, probe.length))) >= 0) {
          hit = true;
          break;
        }
      }
      if (hit) {
        out.push(it);
      }
    }
  }
  return out;
}

/**
 * 一件事的复制文本（对齐 CopyContent.eventCopyText）：
 * 标题、完整日期时间；按 mode 接要点（含提取项）和/或原话；跨午夜在换天那句前标日期。
 */
export function eventCopyText(e: DigestEvent, mode: string, allRows: TranscriptRow[],
  items: DigestItem[]): string {
  const sp: EventSpan = spanOfEvent(e, allRows);
  const lines: TranscriptRow[] = rowsOfEvent(e, allRows);
  const endDay: string = dayKeyOf(sp.endMs);
  const startDay: string = dayKeyOf(sp.startMs);
  let out: string = `${e.title}\n${fullDateOf(sp.startMs)} ${clockOf(sp.startMs)}–` +
    `${endDay !== startDay ? `${fullDateOf(sp.endMs)} ` : ''}${clockOf(sp.endMs)} · ${e.scene}`;
  if (mode !== COPY_LINES) {
    out += `\n\n${e.summary}`;
    if (e.points.length > 0) {
      out += '\n\n';
      for (let i = 0; i < e.points.length; i++) {
        out += `${i > 0 ? '\n' : ''}· ${e.points[i]}`;
      }
    }
    const its: DigestItem[] = eventItemsOf(e, items, allRows);
    if (its.length > 0) {
      out += '\n\n';
      for (let i = 0; i < its.length; i++) {
        out += `${i > 0 ? '\n' : ''}【${its[i].category}】${its[i].content}`;
      }
    }
  }
  if (mode !== COPY_POINTS && lines.length > 0) {
    out += '\n\n原话：';
    let lastDay: string = startDay;
    for (let i = 0; i < lines.length; i++) {
      const r: TranscriptRow = lines[i];
      const dk: string = dayKeyOf(r.startMs);
      if (dk !== lastDay) {
        out += `\n—— ${fullDateOf(r.startMs)} ——`;
        lastDay = dk;
      }
      out += `\n${clockOf(r.startMs)} ${speakerLabelOf(r)}：${r.text}`;
    }
  }
  return out.trimEnd();
}

/**
 * 多件事合成一段（对齐 CopyContent.batchCopyText）：
 * 开头“10月29日 · 3 件事”（跨天写“10月28日–10月29日”），每件事之间分隔线；超长只放得下的前 N 件。
 */
export function batchCopyText(events: DigestEvent[], mode: string, allRows: TranscriptRow[],
  items: DigestItem[]): BatchCopyResult {
  const sorted: DigestEvent[] = events.slice();
  sorted.sort((a: DigestEvent, b: DigestEvent): number => spanOfEvent(a, allRows).startMs - spanOfEvent(b, allRows).startMs);
  // 原版 CopySheet：只选一件直接复制单条文案，不加“M月D日 · 1 件事”抬头；多件才套 batchCopyText。
  if (sorted.length === 1) {
    return { text: eventCopyText(sorted[0], mode, allRows, items), total: 1, fitted: 1 };
  }
  let first: number = 0;
  let last: number = 0;
  for (let i = 0; i < sorted.length; i++) {
    const at: number = spanOfEvent(sorted[i], allRows).startMs;
    if (i === 0 || at < first) {
      first = at;
    }
    if (i === 0 || at > last) {
      last = at;
    }
  }
  const range: string = dayKeyOf(first) === dayKeyOf(last)
    ? monthDayOf(first) : `${monthDayOf(first)}–${monthDayOf(last)}`;
  let out: string = '';
  let fitted: number = 0;
  for (let i = 0; i < sorted.length; i++) {
    const text: string = eventCopyText(sorted[i], mode, allRows, items);
    const piece: string = `${fitted > 0 ? '\n\n————————\n\n' : ''}${text}`;
    if (out.length + piece.length > CLIP_LIMIT && fitted > 0) {
      break;
    }
    out += piece;
    fitted++;
  }
  return { text: `${range} · ${sorted.length} 件事\n\n${out}`, total: sorted.length, fitted: fitted };
}

function safeName(raw: string): string {
  const bad: string = '/\\:*?"<>|\n\r\t';
  let out: string = '';
  let lastSpace: boolean = false;
  for (let i = 0; i < raw.length; i++) {
    let ch: string = raw.charAt(i);
    if (bad.indexOf(ch) >= 0) {
      ch = ' ';
    }
    if (ch === ' ') {
      if (lastSpace) {
        continue;
      }
      lastSpace = true;
      out += ' ';
    } else {
      lastSpace = false;
      out += ch;
    }
  }
  out = out.trim();
  return out.length > 60 ? out.substring(0, 60) : out;
}

/**
 * 多件事导出的标题与录音段集合（对齐原版 exportTitle + 首页导出取事件行所属 segmentIds）：
 * 占时最长那件 + “等 N 件事”；只有一件就是“日期 时间 标题”；无事件兜底“日期 时间-时间 录音”。
 */
export function exportInfoOf(events: DigestEvent[], rows: TranscriptRow[]): BatchExportInfo {
  const out: BatchExportInfo = { title: '', bases: [], fromMs: 0, toMs: 0 };
  if (events.length === 0) {
    return out;
  }
  let startAll: number = 0;
  let endAll: number = 0;
  let main: DigestEvent | undefined = undefined;
  let mainLen: number = -1;
  let mainSpan: EventSpan = { startMs: 0, endMs: 0 };
  for (let i = 0; i < events.length; i++) {
    const sp: EventSpan = spanOfEvent(events[i], rows);
    if (i === 0 || sp.startMs < startAll) {
      startAll = sp.startMs;
    }
    if (i === 0 || sp.endMs > endAll) {
      endAll = sp.endMs;
    }
  }
  for (let i = 0; i < events.length; i++) {
    const sp: EventSpan = spanOfEvent(events[i], rows);
    const len: number = Math.min(sp.endMs, endAll) - Math.max(sp.startMs, startAll);
    if (len > mainLen) {
      mainLen = len;
      main = events[i];
      mainSpan = sp;
    }
  }
  const day: string = dayKeyOf(mainSpan.startMs);
  const hm: string = clockOf(mainSpan.startMs).replace(':', '.');
  if (main !== undefined) {
    const mainEv: DigestEvent = main;
    if (events.length === 1) {
      out.title = safeName(`${day} ${hm} ${mainEv.title}`);
    } else {
      out.title = safeName(`${day} ${hm} ${mainEv.title} 等 ${events.length} 件事`);
    }
  } else {
    out.title = safeName(`${dayKeyOf(startAll)} ${clockOf(startAll).replace(':', '.')}-${clockOf(endAll).replace(':', '.')} 录音`);
  }
  out.fromMs = startAll;
  out.toMs = endAll;
  out.bases = basesOfEvents(events, rows);
  return out;
}

/**
 * 合并前检查：选中的事件之间不能夹着未选中的事件。
 * 鸿蒙版事件只存 from/to 行号区间，合并后新区间会覆盖中间所有行；若夹着别的事件，
 * 它的原话会被并进来的新事件重复占有（原版按行 id 合并可跳过中间事件，鸿蒙模型做不到）。
 * 有冲突返回给人看的原因；没有返回空串。
 */
export function mergeConflictReason(picked: DigestEvent[], all: DigestEvent[]): string {
  if (picked.length === 0) {
    return '';
  }
  const keys: string[] = [];
  let lo: number = 0;
  let hi: number = 0;
  for (let i = 0; i < picked.length; i++) {
    keys.push(eventKeyOf(picked[i]));
    const e: DigestEvent = picked[i];
    if (e.from > 0 && e.to >= e.from) {
      if (lo === 0 || e.from < lo) {
        lo = e.from;
      }
      if (e.to > hi) {
        hi = e.to;
      }
    }
  }
  if (lo === 0 || hi < lo) {
    return '';
  }
  for (let i = 0; i < all.length; i++) {
    const e: DigestEvent = all[i];
    if (keys.indexOf(eventKeyOf(e)) >= 0) {
      continue;
    }
    if (e.from > 0 && e.to >= e.from && e.from <= hi && e.to >= lo) {
      return '选中的事中间还夹着别的事，请把中间那件也一起选上，或只选连续的几件';
    }
  }
  return '';
}

/**
 * 合并输入（对齐 MergePrompt.input）：按时间先后列出每件事已整理好的标题、摘要、要点、人、地点。
 */
export function buildMergeInput(events: DigestEvent[], rows: TranscriptRow[]): string {
  const sorted: DigestEvent[] = events.slice();
  sorted.sort((a: DigestEvent, b: DigestEvent): number => {
    const sa: EventSpan = spanOfEvent(a, rows);
    const sb: EventSpan = spanOfEvent(b, rows);
    return (sa.startMs - sb.startMs) || (a.from - b.from);
  });
  const sections: string[] = [];
  for (let i = 0; i < sorted.length; i++) {
    const e: DigestEvent = sorted[i];
    const sp: EventSpan = spanOfEvent(e, rows);
    const lines: string[] = [];
    lines.push(`【记录 ${i + 1}】${clockOf(sp.startMs)}–${clockOf(sp.endMs)} · ${e.scene !== '' ? e.scene : '其他'}`);
    lines.push(`标题：${e.title}`);
    const sm: string = e.summary.trim();
    if (sm !== '') {
      lines.push(`摘要：${sm}`);
    }
    if (e.points.length > 0) {
      lines.push(`要点：${e.points.join('；')}`);
    }
    if (e.people.length > 0) {
      lines.push(`提到的人：${e.people.join('、')}`);
    }
    if (e.place !== undefined && e.place !== '') {
      lines.push(`地点：${e.place}`);
    }
    sections.push(lines.join('\n'));
  }
  return sections.join('\n\n').trim();
}

/**
 * 解析合并回复（对齐 MergePrompt.parse 的 merged 部分）：
 * 缺 merged / JSON 不合法返回 undefined；标题空兜底“未命名”、截 30 字；people 去掉“说话人…”匿名项。
 */
export function parseMergeReply(content: string, from: number, to: number,
  startMs: number, endMs: number): DigestEvent | undefined {
  const raw: string = content.trim();
  let body: string = raw;
  if (body.startsWith('```')) {
    const nl: number = body.indexOf('\n');
    if (nl >= 0) {
      body = body.substring(nl + 1);
    }
    if (body.endsWith('```')) {
      body = body.substring(0, body.length - 3);
    }
  }
  const a: number = body.indexOf('{');
  const b: number = body.lastIndexOf('}');
  if (a < 0 || b <= a) {
    return undefined;
  }
  body = body.substring(a, b + 1).trim();
  let resp: RawMergeResp | undefined = undefined;
  try {
    resp = JSON.parse(body) as RawMergeResp;
  } catch (err) {
    return undefined;
  }
  if (resp === undefined || resp === null) {
    return undefined;
  }
  const m: RawMerged | undefined = resp.merged;
  if (m === undefined || m === null) {
    return undefined;
  }
  const scene: string = m.scene !== undefined && m.scene !== null && m.scene.trim() !== '' ? m.scene.trim() : '其他';
  let title: string = m.title !== undefined && m.title !== null && m.title.trim() !== '' ? m.title.trim() : '未命名';
  if (title.length > 30) {
    title = title.substring(0, 30);
  }
  const summary: string = m.summary !== undefined && m.summary !== null ? `${m.summary}` : '';
  const points: string[] = [];
  const rawPoints: string[] | undefined = m.points;
  if (rawPoints !== undefined && rawPoints !== null) {
    for (let i = 0; i < rawPoints.length; i++) {
      const p: string = `${rawPoints[i]}`.trim();
      if (p !== '') {
        points.push(p);
      }
    }
  }
  const people: string[] = [];
  const rawPeople: string[] | undefined = m.people;
  if (rawPeople !== undefined && rawPeople !== null) {
    for (let i = 0; i < rawPeople.length; i++) {
      const p: string = `${rawPeople[i]}`.trim();
      if (p !== '' && !p.startsWith('说话人') && people.indexOf(p) < 0) {
        people.push(p);
      }
    }
  }
  const ev: DigestEvent = {
    from: from, to: to, scene: scene, title: title, summary: summary,
    points: points, people: people, startMs: startMs, endMs: endMs
  };
  if (m.place !== undefined && m.place !== null && `${m.place}`.trim() !== '' && `${m.place}` !== 'null') {
    ev.place = `${m.place}`.trim();
  }
  return ev;
}

function prefsOf(ctx: common.Context): preferences.Preferences {
  return preferences.getPreferencesSync(ctx, { name: 'home_batch' });
}

/** 记住上次复制方式（默认“仅要点”，同原版 ui.copyMode）。 */
export function loadCopyMode(ctx: common.Context): string {
  let m: string = COPY_POINTS;
  try {
    const p: preferences.Preferences = prefsOf(ctx);
    const v: string = `${p.getSync('copyMode', COPY_POINTS)}`;
    if (v === COPY_POINTS || v === COPY_BOTH || v === COPY_LINES) {
      m = v;
    }
  } catch (e) {
    m = COPY_POINTS;
  }
  return m;
}

export function saveCopyMode(ctx: common.Context, mode: string): void {
  try {
    const p: preferences.Preferences = prefsOf(ctx);
    p.putSync('copyMode', mode);
    p.flush();
  } catch (e) {
  }
}

/** 复制方式标签（对齐 CopyMode.label）。 */
export function copyModeLabel(mode: string): string {
  if (mode === COPY_BOTH) {
    return '要点 + 原话';
  }
  if (mode === COPY_LINES) {
    return '仅原话';
  }
  return '仅要点';
}