/**
 * #283 坚果云推送文档格式对齐原版 MemoryFolder：
 * - 每份 Markdown 都有原版 YAML 文件头（类型/日期/内容/更新/来源/条数）
 * - 每日记录、原话、我的重点、待办与约定、灵感、决定与关键信息、最近30天索引、README
 * - 事件 E / 条目 I / 原话 L 编号全部可回链，归档一年以前条目
 * 只生成文本，不联网；上传仍由 PushDaily / Nutstore 完成。
 */
import { common } from '@kit.AbilityKit';
import { DigestEvent, DigestResult } from './Digest';
import { TranscriptRow } from './SegmentStore';
import { MemoryStore, StoredItem, TodoItem, TodoState } from './MemoryStore';
import { ReviewDoc, Diary } from './Diary';
import { StarRec, Stars } from './Stars';
import { DocIds } from './DocIds';
import { DayThreadSource } from './DayThreadSource';
import { EnvSound } from './EnvSound';
import { Slicer } from './Coop';

const DOW_SHORT: string[] = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const DOW_CN: string[] = ['星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六'];
const DOW_CN_SHORT: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function clock(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

function dateOfMs(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function parseDay(day: string): Date {
  const p: string[] = day.split('-');
  if (p.length === 3) {
    return new Date(Number(p[0]), Number(p[1]) - 1, Number(p[2]), 0, 0, 0);
  }
  return new Date();
}

function offsetText(now: number): string {
  const off: number = -new Date(now).getTimezoneOffset();
  const sign: string = off >= 0 ? '+' : '-';
  const a: number = Math.abs(off);
  return `${sign}${pad2(Math.floor(a / 60))}:${pad2(a % 60)}`;
}

export interface DocItem {
  id: string;
  day: string;
  category: string;
  kind: string;
  content: string;
  due: string;
  who: string;
  done: boolean;
  pending: boolean;
  doneDay: string;
  srcRowId: string;
  manual: boolean;
  origin: string;
  createdAt: number;
}

export interface CatalogFlags {
  starred: boolean;
  todos: boolean;
  ideas: boolean;
  decisions: boolean;
  byCategory: boolean;
}

export interface CatalogDoc {
  path: string;
  md: string;
}

export interface DailyBuildOpts {
  ctx: common.Context;
  day: string;
  rows: TranscriptRow[];
  digest: DigestResult;
  review?: ReviewDoc;
  showReview: boolean;
  showTimeline: boolean;
  showItems: boolean;
  showTranscriptLink: boolean;
  transcriptRows: TranscriptRow[];
  transcriptPath: string;
  now: number;
  cardsMd: string;
  cardsCount: number;
  sleepMd: string;
  starredOn: boolean;
  allowTodos?: boolean;
  allowIdeas?: boolean;
  allowDecisions?: boolean;
}

export interface DailyBuildResult {
  dailyPath: string;
  dailyMd: string;
  transcriptPath: string;
  transcriptMd: string;
}

export class MemoryDocs {
  static updatedText(at: number): string {
    const d: Date = new Date(at);
    return `${dateOfMs(at)} ${pad2(d.getHours())}:${pad2(d.getMinutes())} ${offsetText(at)}`;
  }

  static dailyPath(day: string): string {
    const ym: string = day.substring(0, 7);
    const dow: string = DOW_SHORT[parseDay(day).getDay()];
    return `daily/${ym}/${day}-${dow}_daily-record.md`;
  }

  static transcriptPath(day: string): string {
    const ym: string = day.substring(0, 7);
    const dow: string = DOW_SHORT[parseDay(day).getDay()];
    return `transcripts/${ym}/${day}-${dow}_transcript.md`;
  }

  static card(type: string, date: string, content: string, title: string, count: number, body: string,
    now: number = Date.now()): string {
    const upd: string = MemoryDocs.updatedText(now);
    return `---\n类型: ${JSON.stringify(type)}\n日期: ${JSON.stringify(date)}\n内容: ${JSON.stringify(content)}\n` +
      `更新: ${JSON.stringify(upd)}\n来源: 自动生成，请勿手动修改（改了会被覆盖）\n条数: ${count}\n---\n` +
      `# ${title}\n\n${body.trim()}\n`;
  }

  static eventNo(day: string, from: number, to: number, e?: DigestEvent, rows?: TranscriptRow[]): number {
    let title: string = '';
    let startMs: number = 0;
    let endMs: number = 0;
    if (e !== undefined) {
      title = e.title;
      if (rows !== undefined) {
        startMs = MemoryDocs.eventStart(e, rows);
        endMs = MemoryDocs.eventEnd(e, rows);
      } else {
        startMs = e.startMs !== undefined ? e.startMs : 0;
        endMs = e.endMs !== undefined ? e.endMs : 0;
      }
    }
    return DocIds.eventNo(day, from, to, title, startMs, endMs);
  }

  static itemNo(id: string): number {
    return DocIds.itemNo(id);
  }

  static lineNo(id: string): number {
    return DocIds.lineNo(id);
  }

  static cnDate(day: string): string {
    const d: Date = parseDay(day);
    return `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日 ${DOW_CN[d.getDay()]}`;
  }

  static shortWeek(day: string): string {
    return DOW_CN_SHORT[parseDay(day).getDay()];
  }

  static statusText(it: DocItem): string {
    if (it.done) {
      return '已完成';
    }
    return it.pending ? '待确认' : '进行中';
  }

  private static rowNo(rows: TranscriptRow[], rowId: string): number {
    if (rowId === undefined || rowId === null || rowId === '') {
      return 0;
    }
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === rowId) {
        return i + 1;
      }
    }
    return 0;
  }

  private static lineSpans(rows: TranscriptRow[], e: DigestEvent): number[] {
    const from: number = e.from > 0 ? e.from : 1;
    const to: number = e.to >= from ? e.to : from;
    const out: number[] = [];
    out.push(from);
    out.push(to);
    return out;
  }

  private static eventStart(e: DigestEvent, rows: TranscriptRow[]): number {
    if (e.startMs !== undefined && e.startMs > 0) {
      return e.startMs;
    }
    if (e.from > 0 && e.from <= rows.length) {
      return rows[e.from - 1].startMs;
    }
    return 0;
  }

  private static eventEnd(e: DigestEvent, rows: TranscriptRow[]): number {
    const st: number = MemoryDocs.eventStart(e, rows);
    let en: number = e.endMs !== undefined && e.endMs > 0 ? e.endMs : 0;
    if (en <= 0 && e.to > 0 && e.to <= rows.length) {
      const r: TranscriptRow = rows[e.to - 1];
      en = r.startMs + (r.durMs > 0 ? r.durMs : 0);
    }
    return en > st ? en : st;
  }

  static allDocItems(ctx: common.Context): DocItem[] {
    const st: TodoState = MemoryStore.loadState(ctx);
    const items: StoredItem[] = MemoryStore.loadItems(ctx);
    const todos: TodoItem[] = MemoryStore.listTodos(ctx, true);
    const todoMap: Map<string, TodoItem> = new Map<string, TodoItem>();
    for (let i = 0; i < todos.length; i++) {
      todoMap.set(todos[i].id, todos[i]);
    }
    const out: DocItem[] = [];
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < items.length; i++) {
      const it: StoredItem = items[i];
      if (st.hidden.includes(it.id) || st.ignored.includes(it.id)) {
        continue;
      }
      const td: TodoItem | undefined = todoMap.get(it.id);
      const done: boolean = td !== undefined ? td.done : st.done.includes(it.id);
      let doneDay: string = st.doneAt[it.id] !== undefined ? st.doneAt[it.id] : '';
      if (done && doneDay === '' && td !== undefined) {
        doneDay = td.doneDay;
      }
      let origin: string = '';
      for (let m = 0; m < st.manual.length; m++) {
        if (st.manual[m].id === it.id) {
          origin = st.manual[m].origin !== undefined ? st.manual[m].origin as string : 'typed';
          break;
        }
      }
      out.push({
        id: it.id, day: it.day, category: it.category, kind: it.kind, content: it.content,
        due: it.due, who: it.who, done: done, pending: !st.accepted.includes(it.id),
        doneDay: doneDay, srcRowId: it.rowId !== undefined ? it.rowId : '', manual: origin !== '',
        origin: origin, createdAt: it.createdAt,
      });
      seen.add(it.id);
    }
    for (let i = 0; i < st.manual.length; i++) {
      const m = st.manual[i];
      if (seen.has(m.id) || st.hidden.includes(m.id) || st.ignored.includes(m.id)) {
        continue;
      }
      const done: boolean = st.done.includes(m.id);
      out.push({
        id: m.id, day: m.day, category: m.category, kind: m.kind, content: m.content,
        due: m.due, who: m.who, done: done, pending: false,
        doneDay: st.doneAt[m.id] !== undefined ? st.doneAt[m.id] : '',
        srcRowId: '', manual: true, origin: m.origin !== undefined ? m.origin as string : 'typed',
        createdAt: m.createdAt,
      });
    }
    out.sort((a: DocItem, b: DocItem): number => {
      if (a.createdAt !== b.createdAt) {
        return a.createdAt - b.createdAt;
      }
      return a.id < b.id ? -1 : 1;
    });
    return out;
  }

  static itemLine(it: DocItem, day: string, events: DigestEvent[], rows: TranscriptRow[]): string {
    let origin: string = '';
    const rowNo: number = MemoryDocs.rowNo(rows, it.srcRowId);
    if (rowNo > 0) {
      for (let i = 0; i < events.length; i++) {
        const e: DigestEvent = events[i];
        const from: number = e.from > 0 ? e.from : 1;
        const to: number = e.to >= from ? e.to : from;
        if (rowNo >= from && rowNo <= to) {
          origin = `[[${MemoryDocs.dailyPath(day)}#E${MemoryDocs.eventNo(day, e.from, e.to, e, rows)}]]`;
          break;
        }
      }
    }
    if (origin === '' && it.manual) {
      origin = it.origin === 'voice' ? '语音添加' : '手动添加';
    }
    let s: string = `- I${MemoryDocs.itemNo(it.id)} · ${it.category}${it.kind !== '' ? ` / ${it.kind}` : ''} · ${it.content} · ${MemoryDocs.statusText(it)}`;
    if (it.who !== '') {
      s += ` · ${it.who}`;
    }
    if (it.due !== '') {
      s += ` · 到期 ${it.due.length === 10 ? `${it.due} 00:00` : it.due}`;
    }
    s += ` · ${origin}`;
    return s;
  }

  private static reviewMd(r: ReviewDoc, ctx: common.Context, day: string,
    events: DigestEvent[], rows: TranscriptRow[]): string {
    const lines: string[] = [];
    if (r.brief !== '') {
      lines.push(r.brief);
    }
    for (let i = 0; i < r.sections.length; i++) {
      const sec = r.sections[i];
      lines.push(`### ${sec.title}`);
      for (let j = 0; j < sec.lines.length; j++) {
        lines.push(`- ${sec.lines[j].text}`);
        const eid: number = sec.lines[j].eventId;
        if (eid > 0 && eid <= events.length) {
          const evItem: DigestEvent = events[eid - 1];
          const env: string = EnvSound.docLine(ctx, day, { from: evItem.from, to: evItem.to }, rows);
          if (env !== '') {
            lines.push(env);
          }
        }
      }
    }
    return lines.join('\n');
  }

  private static progressLine(day: string, e: DigestEvent, allItems: DocItem[], rows: TranscriptRow[]): string {
    const from: number = e.from > 0 ? e.from : 1;
    const to: number = e.to >= from ? e.to : from;
    const related: DocItem[] = [];
    let completed: boolean = false;
    for (let i = 0; i < allItems.length; i++) {
      const it: DocItem = allItems[i];
      if (it.day !== day) {
        continue;
      }
      const rowNo: number = MemoryDocs.rowNo(rows, it.srcRowId);
      if (rowNo >= from && rowNo <= to) {
        related.push(it);
        if (it.done && (it.doneDay === '' || it.doneDay >= day)) {
          completed = true;
        }
      }
    }
    const parts: string[] = [];
    for (let i = 0; i < related.length; i++) {
      parts.push(`I${MemoryDocs.itemNo(related[i].id)} ${related[i].content}（${MemoryDocs.statusText(related[i])}）`);
    }
    const body: string = parts.length > 0 ? parts.join('；') : '暂无相关条目';
    return `进展：${body}；标星后${completed ? '已有完成' : '尚无完成'}。`;
  }

  static transcriptMd(day: string, rows: TranscriptRow[], now: number): string {
    const blocks: string[] = [];
    for (let i = 0; i < rows.length; i++) {
      const r: TranscriptRow = rows[i];
      const who: string = r.spkName !== undefined && r.spkName !== '' ? r.spkName : '某人';
      blocks.push(`### L${MemoryDocs.lineNo(r.id)} · ${day} ${clock(r.startMs)} · ${who}\n${r.text}`);
    }
    return MemoryDocs.card('原话', day, '按时间排列的原话', `${MemoryDocs.cnDate(day)} · 原话`, rows.length,
      blocks.join('\n\n'), now);
  }

  private static itemAllowed(o: DailyBuildOpts, it: DocItem): boolean {
    if (it.category === '待办' || it.category === '约定' || it.category === '备忘' || it.kind === '我要做') {
      return o.allowTodos !== false;
    }
    if (it.category === '灵感') {
      return o.allowIdeas !== false;
    }
    if (it.category === '决定' || it.category === '关键信息' || it.category === '知识') {
      return o.allowDecisions !== false;
    }
    return true;
  }

  static dailyMd(o: DailyBuildOpts): string {
    DocIds.ensure(o.ctx);
    const rows: TranscriptRow[] = o.rows;
    const es: DigestEvent[] = o.digest.events;
    const eventNos: number[] = [];
    for (let i = 0; i < es.length; i++) {
      eventNos.push(MemoryDocs.eventNo(o.day, es[i].from, es[i].to, es[i], rows));
    }
    const allItems: DocItem[] = MemoryDocs.allDocItems(o.ctx);
    const dayItems: DocItem[] = [];
    for (let i = 0; i < allItems.length; i++) {
      const it: DocItem = allItems[i];
      if (it.day === o.day || (it.due !== '' && it.due.startsWith(o.day)) ||
        (it.doneDay !== '' && it.doneDay === o.day)) {
        if (MemoryDocs.itemAllowed(o, it)) {
          dayItems.push(it);
        }
      }
    }
    const stars: StarRec[] = Stars.load(o.ctx);
    const starredOf = (e: DigestEvent): boolean => {
      for (let i = 0; i < stars.length; i++) {
        if (stars[i].day === o.day && stars[i].from === e.from && stars[i].to === e.to) {
          return true;
        }
      }
      return false;
    };
    const top: string = (() => {
      for (let i = 0; i < es.length; i++) {
        if (starredOf(es[i])) {
          return es[i].title;
        }
      }
      if (es.length > 0) {
        return es[0].title;
      }
      if (o.review !== undefined && o.review.ok && o.review.brief !== '') {
        const first: string = o.review.brief.split('\n')[0].trim();
        if (first !== '') {
          return first;
        }
      }
      return '当日记录';
    })();
    const title: string = `${MemoryDocs.cnDate(o.day)} · ${top}等 ${es.length} 件事`;
    const lines: string[] = [];
    const thread: string = DayThreadSource.build(o.ctx, o.day, es, rows, eventNos);
    lines.push('<!-- resound:day-thread -->');
    lines.push('本文时间为 UTC+8');
    lines.push('');
    if (thread !== '') {
      lines.push(thread.trim());
      lines.push('');
    }
    lines.push('<!-- /resound:day-thread -->');
    lines.push('');
    lines.push('本文时间为 UTC+8');
    lines.push('');
    lines.push('<!-- resound:reviews:start -->');
    if (o.showReview && o.review !== undefined && o.review.ok) {
      lines.push(`## 当天回顾\n${MemoryDocs.reviewMd(o.review, o.ctx, o.day, es, rows)}`);
    }
    lines.push('<!-- resound:reviews:end -->');
    if (o.showTimeline) {
      if (es.length > 0) {
        lines.push('## 时间线');
      }
      for (let i = 0; i < es.length; i++) {
        const e: DigestEvent = es[i];
        const eno: number = eventNos[i];
        const st: number = MemoryDocs.eventStart(e, rows);
        const en: number = MemoryDocs.eventEnd(e, rows);
        const star: string = starredOf(e) ? '★ 重点 · ' : '';
        lines.push(`<a id="E${eno}"></a>`);
        lines.push(`### E${eno} · ${o.day} ${MemoryDocs.shortWeek(o.day)} ${clock(st)}–${clock(en)} ${star}${e.title}`);
        const people: string = e.people !== undefined && e.people.length > 0 ? e.people.join('、') : '';
        lines.push(`场景：${e.scene} · 参与人：${people}`);
        lines.push(e.summary);
        const env: string = EnvSound.docLine(o.ctx, o.day, { from: e.from, to: e.to }, rows);
        if (env !== '') {
          lines.push(env);
        }
        for (let p = 0; p < e.points.length; p++) {
          lines.push(`- ${e.points[p]}`);
        }
        for (let k = 0; k < dayItems.length; k++) {
          const it: DocItem = dayItems[k];
          if (it.day !== o.day) {
            continue;
          }
          const rowNo: number = MemoryDocs.rowNo(rows, it.srcRowId);
          const from: number = e.from > 0 ? e.from : 1;
          const to: number = e.to >= from ? e.to : from;
          if (rowNo >= from && rowNo <= to) {
            lines.push(MemoryDocs.itemLine(it, o.day, es, rows));
          }
        }
      }
    }
    if (o.showItems && dayItems.length > 0) {
      lines.push('## 当天待办与提取项');
      for (let i = 0; i < dayItems.length; i++) {
        const it: DocItem = dayItems[i];
        const tags: string[] = [];
        if (it.day === o.day) {
          tags.push('新提');
        }
        if (it.due !== '' && it.due.startsWith(o.day)) {
          tags.push('到期');
        }
        if (it.doneDay === o.day) {
          tags.push('完成');
        }
        const srcDay: string = it.day !== '' ? it.day : o.day;
        if (srcDay === o.day) {
          lines.push(`${MemoryDocs.itemLine(it, srcDay, es, rows)} · ${tags.join(' / ')}`);
        } else {
          const srcDg: DigestResult = MemoryStore.loadDay(o.ctx, srcDay);
          const srcRows: TranscriptRow[] = MemoryStore.transcripts(o.ctx, srcDay);
          lines.push(`${MemoryDocs.itemLine(it, srcDay, srcDg.events, srcRows)} · ${tags.join(' / ')}`);
        }
      }
    }
    if (o.starredOn) {
      for (let i = 0; i < es.length; i++) {
        if (starredOf(es[i])) {
          lines.push(MemoryDocs.progressLine(o.day, es[i], allItems, rows));
        }
      }
    }
    lines.push('<!-- resound:cards:start -->');
    if (o.cardsMd.trim() !== '') {
      lines.push('## 技能卡片');
      lines.push(o.cardsMd.trim());
    }
    lines.push('<!-- resound:cards:end -->');
    if (o.showTranscriptLink && o.transcriptRows.length > 0) {
      lines.push('');
      lines.push(`原话：[[${o.transcriptPath}]]`);
    }
    const count: number = es.length + dayItems.length + (o.review !== undefined && o.review.ok ? 1 : 0) + o.cardsCount;
    const card: string = MemoryDocs.card('每日记录', o.day, '回顾、时间线、当天条目、技能卡片', title, count,
      lines.join('\n'), o.now);
    return o.sleepMd.trim() !== '' ? MemoryDocs.withSleepSection(card, o.sleepMd.trim()) : card;
  }

  static withSleepSection(doc: string, section: string): string {
    const headerEnd: number = doc.indexOf('\n---\n');
    if (headerEnd < 0) {
      return doc;
    }
    const cut: number = headerEnd + 5;
    const head: string = doc.substring(0, cut).trimEnd();
    const rest: string = doc.substring(cut).trimStart();
    return `${head}\n\n<!-- resound:sleep -->\n${section}\n<!-- /resound:sleep -->\n\n${rest}`;
  }

  static buildDaily(o: DailyBuildOpts): DailyBuildResult {
    const dp: string = MemoryDocs.dailyPath(o.day);
    const tp: string = MemoryDocs.transcriptPath(o.day);
    const daily: string = MemoryDocs.dailyMd(o);
    const tr: string = o.transcriptRows.length > 0 ? MemoryDocs.transcriptMd(o.day, o.transcriptRows, o.now) : '';
    return { dailyPath: dp, dailyMd: daily, transcriptPath: tp, transcriptMd: tr };
  }

  static async buildCatalog(ctx: common.Context, flags: CatalogFlags, now: number = Date.now()): Promise<CatalogDoc[]> {
    const out: CatalogDoc[] = [];
    DocIds.ensure(ctx);
    if (!flags.byCategory) {
      return out;
    }
    // 分类汇总要遍历全部历史条目/重点，过去在推送时同步反复读原话文件，60 天数据把主线程堵了 13 秒，
    // 录音看门狗随即报麦克风停顿（12-27 12:01）。这里用时间片让出 + 当前天缓存，单次读盘不再串成长阻塞。
    const slicer: Slicer = new Slicer();
    let rowsDay: string = '';
    let rowsCache: TranscriptRow[] = [];
    let dgDay: string = '';
    let dgCache: DigestResult = { events: [], items: [], doneIds: [] };
    const all: DocItem[] = MemoryDocs.allDocItems(ctx);
    const today: string = dateOfMs(now);
    const cutoff: string = `${parseDay(today).getFullYear() - 1}-${pad2(parseDay(today).getMonth() + 1)}-${pad2(parseDay(today).getDate())}`;
    const todoRows: string[] = [];
    const ideaRows: string[] = [];
    const decisionRows: string[] = [];
    const archiveIdeas: Map<string, string[]> = new Map<string, string[]>();
    const archiveDecisions: Map<string, string[]> = new Map<string, string[]>();
    const monthAgo: string = dateOfMs(now - 29 * 86400000);
    for (let i = 0; i < all.length; i++) {
      await slicer.step();
      const it: DocItem = all[i];
      if (it.day !== rowsDay) {
        rowsDay = it.day;
        rowsCache = MemoryStore.transcripts(ctx, it.day);
      }
      if (it.day !== dgDay) {
        dgDay = it.day;
        dgCache = MemoryStore.loadDay(ctx, it.day);
      }
      const rows: TranscriptRow[] = rowsCache;
      const dg: DigestResult = dgCache;
      const line: string = MemoryDocs.itemLine(it, it.day, dg.events, rows);
      if (it.category === '待办' || it.category === '约定' || it.category === '备忘' || it.kind === '我要做') {
        if (!it.done || (it.doneDay !== '' && it.doneDay >= monthAgo)) {
          todoRows.push(line);
        }
      } else if (it.category === '灵感') {
        if (it.day < cutoff) {
          const year: string = it.day.substring(0, 4);
          if (!archiveIdeas.has(year)) {
            archiveIdeas.set(year, []);
          }
          const arr: string[] | undefined = archiveIdeas.get(year);
          if (arr !== undefined) {
            arr.push(line);
          }
        } else {
          ideaRows.push(line);
        }
      } else if (it.category === '决定' || it.category === '关键信息' || it.category === '知识') {
        if (it.day < cutoff) {
          const year: string = it.day.substring(0, 4);
          if (!archiveDecisions.has(year)) {
            archiveDecisions.set(year, []);
          }
          const arr: string[] | undefined = archiveDecisions.get(year);
          if (arr !== undefined) {
            arr.push(line);
          }
        } else {
          decisionRows.push(line);
        }
      }
    }
    const stars: string[] = [];
    const starRecs: StarRec[] = Stars.load(ctx);
    starRecs.sort((a: StarRec, b: StarRec): number => {
      if (a.day !== b.day) {
        return a.day < b.day ? -1 : 1;
      }
      return a.from - b.from;
    });
    for (let i = 0; i < starRecs.length; i++) {
      await slicer.step();
      const rec: StarRec = starRecs[i];
      if (rec.day !== rowsDay) {
        rowsDay = rec.day;
        rowsCache = MemoryStore.transcripts(ctx, rec.day);
      }
      if (rec.day !== dgDay) {
        dgDay = rec.day;
        dgCache = MemoryStore.loadDay(ctx, rec.day);
      }
      const rows: TranscriptRow[] = rowsCache;
      const dg: DigestResult = dgCache;
      let found: DigestEvent | undefined = undefined;
      for (let j = 0; j < dg.events.length; j++) {
        if (dg.events[j].from === rec.from && dg.events[j].to === rec.to) {
          found = dg.events[j];
          break;
        }
      }
      const title: string = found !== undefined && found.title !== '' ? found.title : rec.title;
      const eno: number = MemoryDocs.eventNo(rec.day, rec.from, rec.to, found, rows);
      const ev: DigestEvent = found !== undefined ? found : {
        from: rec.from, to: rec.to, scene: '', title: title, summary: '', points: [], people: [],
      };
      stars.push(`- E${eno} · ${title} · [[${MemoryDocs.dailyPath(rec.day)}#E${eno}]]\n` +
        MemoryDocs.progressLine(rec.day, ev, all, rows));
    }
    if (flags.todos) {
      out.push({
        path: 'todos-and-appointments.md',
        md: MemoryDocs.card('待办与约定', '进行中及最近30天完成', '状态、到期和来源', '待办与约定', todoRows.length,
          todoRows.join('\n'), now),
      });
    }
    if (flags.ideas) {
      out.push({
        path: 'ideas.md',
        md: MemoryDocs.card('灵感', `${cutoff}—${today}`, '最近一年，旧条目见 archive', '灵感', ideaRows.length,
          ideaRows.join('\n'), now),
      });
      archiveIdeas.forEach((rows: string[], year: string) => {
        out.push({
          path: `archive/${year}/ideas.md`,
          md: MemoryDocs.card('灵感', year, '一年以前的归档', `${year} 年 · 灵感`, rows.length, rows.join('\n'), now),
        });
      });
    }
    if (flags.decisions) {
      out.push({
        path: 'decisions-and-facts.md',
        md: MemoryDocs.card('决定与关键信息', `${cutoff}—${today}`, '最近一年，旧条目见 archive', '决定与关键信息',
          decisionRows.length, decisionRows.join('\n'), now),
      });
      archiveDecisions.forEach((rows: string[], year: string) => {
        out.push({
          path: `archive/${year}/decisions-and-facts.md`,
          md: MemoryDocs.card('决定与关键信息', year, '一年以前的归档', `${year} 年 · 决定与关键信息`, rows.length,
            rows.join('\n'), now),
        });
      });
    }
    if (flags.starred) {
      out.push({
        path: 'starred-highlights.md',
        md: MemoryDocs.card('我的重点', '订阅范围', '标星与进展', '我的重点', stars.length, stars.join('\n'), now),
      });
    }
    // 最近 30 天索引：对齐原版 TimedPush.categoryFiles：
    // - 日期 · N 件事 · 当日标题 · N 个重点 · 有当天文档时附 daily 链接
    const idx: string[] = [];
    for (let i = 0; i < 30; i++) {
      await slicer.step();
      const d: string = dateOfMs(now - i * 86400000);
      if (d !== dgDay) {
        dgDay = d;
        dgCache = MemoryStore.loadDay(ctx, d);
      }
      const dg: DigestResult = dgCache;
      const es: DigestEvent[] = dg.events;
      const rv: ReviewDoc | undefined = Diary.load(ctx, d);
      let sc: number = 0;
      for (let s = 0; s < starRecs.length; s++) {
        if (starRecs[s].day === d) {
          sc++;
        }
      }
      let top: string = '';
      for (let e = 0; e < es.length; e++) {
        let starred: boolean = false;
        for (let s = 0; s < starRecs.length; s++) {
          if (starRecs[s].day === d && starRecs[s].from === es[e].from && starRecs[s].to === es[e].to) {
            starred = true;
            break;
          }
        }
        if (starred) {
          top = es[e].title;
          break;
        }
        if (top === '') {
          top = es[e].title;
        }
      }
      const rvOk: boolean = rv !== undefined && rv.ok;
      if (top === '' && rvOk && rv !== undefined && rv.brief.trim() !== '') {
        top = rv.brief.split('\n')[0].trim();
      }
      const hasDay: boolean = es.length > 0 || rvOk;
      const title: string = hasDay ? `${top !== '' ? top : '当日记录'}等 ${es.length} 件事` : '暂无记录';
      let row: string = `- ${d} · ${es.length} 件事 · ${title} · ${sc} 个重点`;
      if (hasDay) {
        row += ` · [[${MemoryDocs.dailyPath(d)}]]`;
      }
      idx.push(row);
    }
    out.push({
      path: 'recent-days-index.md',
      md: MemoryDocs.card('索引', '最近30天', '每天一行', '最近 30 天', 30, idx.join('\n'), now),
    });
    // README：保留原版给智能体的约定（按布局给对应说明，不掺鸿蒙自定义目录行）
    const count: number = out.length + 30;
    const readme: string[] = [
      '| 文件 / 文件夹 | 内容 | 更新 |',
      '| --- | --- | --- |',
      '| daily/ | 每日回顾、时间线、条目、卡片 | 按订阅触发 |',
      '| weekly/ | 每周回顾 | 回顾生成后 |',
      '| transcripts/ | 原话（仅开启时） | 按订阅触发 |',
      '| footprint/ | 每日足迹（仅开启足迹时）：到家/外出时长、移动距离、停留、位置变化 | 每天或随每日推送 |',
    ];
    if (flags.byCategory) {
      readme.push('| recent-days-index.md | 最近30天导航 | 同步时 |');
      readme.push('| starred-highlights.md | 重点与进展 | 同步时 |');
      readme.push('| todos-and-appointments.md | 待办与约定 | 同步时 |');
      readme.push('| ideas.md、decisions-and-facts.md | 最近一年提取项 | 同步时 |');
      readme.push('| archive/ | 一年以前的提取项 | 同步时 |');
      readme.push('| inbox/ | 预留；只建空目录，不读取 | 不处理 |');
      readme.push('| my-notes/ | 归用户所有 | 涛声永不读写、不删除 |');
    }
    readme.push('');
    readme.push('## 给智能体的用法');
    readme.push('问某天在哪、用了什么、听了什么，读那天 daily 文件开头的“一天的线索”。');
    readme.push('- 足迹文件：`footprint/YYYY-MM/YYYY-MM-DD_footprint.json`（同名 `.md` 为可读摘要）。字段：date、timezone、homeMinutes、awayMinutes、distanceMeters、stays[{start,end,minutes,name,address,placeSource,home,lat,lng,accuracyMeters}]、spans[{start,end,kind}]、points[{at,lat,lng,accuracy}]。这些字段已稳定，后续只做向后兼容的新增，不改名不删除。');
    readme.push(flags.byCategory
      ? '先读 recent-days-index.md → 某天细节读 daily/ → 核对原话读 transcripts/；重点和待办直接读汇总文件。'
      : '先按日期读 daily/，其中包含当天汇总；核对原话读 transcripts/；每周总结读 weekly/。');
    readme.push('my-notes/ 归用户；其余自动生成的文件请勿手动修改，改了会被覆盖。inbox/ 预留，不读取。');
    readme.push('缺少某类文件表示未订阅或没有内容。条目 I 编号、事件 E 编号用于引用来源。');
    readme.push('');
    readme.push('## 智能体读取须知');
    readme.push('- 本文件夹由用户手机上的「涛声」App 自动写入：全天录音 → 转写 → 整理成事件、待办和回顾。用户问“我之前……”“我答应过谁……”“某天做了什么”时来这里查。');
    readme.push('- 按日期找：每日记录在 daily/年-月/年-月-日-星期_daily-record.md（如 daily/2026-11/2026-11-16-Mon_daily-record.md），当天原话在 transcripts/ 下同名的 _transcript.md，每周回顾在 weekly/。路径都能按日期直接拼出，一般不用列目录。');
    readme.push('- 时间以每天文档开头写的 UTC 偏移为准。内容由录音自动整理，可能有错字或认错人；拿不准时以原话为准，并告诉用户“记录里是这么写的”，不要补写记录里没有的内容。');
    readme.push('- 通过 WebDAV 只读访问：只用 GET（和列目录用的 PROPFIND），不要 PUT、DELETE、MOVE、MKCOL。内容只用来回答用户本人，不要转发或上传到别处。');
    readme.push('- 本说明随涛声更新，以这里写的为准。');
    out.push({
      path: 'README.md',
      md: MemoryDocs.card('使用说明', '订阅范围', '文件与智能体使用方法', '记忆 · Resound-Memory', count,
        readme.join('\n'), now),
    });
    return out;
  }
}