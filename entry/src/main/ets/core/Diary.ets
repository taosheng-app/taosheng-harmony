/**
 * D1 每日回顾（日日记）：对齐原版 review.md 口径。
 * 输入只给已整理的事件 + 提取项（不给原话），输出 JSON：brief + 分栏 lines（每条带 eventId）。
 * 落盘 files/diary/<day>.json；推送 daily 时把回顾插进 <!-- resound:reviews --> 那一区。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { UiLanguage } from '../i18n/UiLanguage';
import { ReviewSource, ReviewWindow, reviewWindow, reviewMaterial } from './ReviewScope';
import { AtomicFile } from './AtomicFile';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DigestEvent, DigestItem, Digest, AskReply } from './Digest';
import { MemoryStore, TodoItem } from './MemoryStore';
import { PromptPack } from '../i18n/ContentLanguage';
import { Prompts, promptStamp } from './Prompts';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function clock(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export interface ReviewLine {
  eventDay?: string;
  eventStart?: number;
  eventFrom?: number;
  text: string;
  eventId: number;
}

export interface ReviewSection {
  title: string;
  lines: ReviewLine[];
}

export interface ReviewDoc {
  day: string;
  at: number;
  ok: boolean;
  brief: string;
  sections: ReviewSection[];
  promptStamp: string;
  /** 实际出结果的模型（主模型被截断时会切备用，写清楚免得对不上）。 */
  model?: string;
  err: string;
}

interface RawLine {
  text?: string;
  eventId?: number;
}

interface RawSection {
  title?: string;
  lines?: RawLine[];
}

interface RawReview {
  brief?: string;
  sections?: RawSection[];
}

/** 原版固定栏目顺序：模型乱序或自造栏目都在这里被收拢，界面和文档才不会一会一个样。 */
const ORDER: string[] = ['一句话', '发生了什么', '待办', '值得留意', '灵感', '心力'];

export class Diary {
  private static dir(ctx: common.Context): string {
    const p: string = `${ctx.filesDir}/diary`;
    if (!fileIo.accessSync(p)) {
      fileIo.mkdirSync(p, true);
    }
    return p;
  }

  static path(ctx: common.Context, day: string): string {
    return `${Diary.dir(ctx)}/${day}.json`;
  }

  static load(ctx: common.Context, day: string, strict: boolean = false): ReviewDoc | undefined {
    const p: string = Diary.path(ctx, day);
    if (!fileIo.accessSync(p) && !fileIo.accessSync(p + '.bak')) {
      return undefined;
    }
    try {
      const doc = JSON.parse(AtomicFile.readText(p)) as ReviewDoc;
      if (!doc || doc.day !== day || typeof doc.ok !== 'boolean') throw new Error('review_read');
      return doc;
    } catch (e) {
      if (strict) throw new Error('review_read');
      log('diary_load_error', `${day}:${e}`);
      return undefined;
    }
  }

  static sectionName(id: string): string {
    switch (id) {
      case '一句话': return UiLanguage.text($r('app.string.ui_rev_one'));
      case '发生了什么': return UiLanguage.text($r('app.string.ui_rev_events'));
      case '待办': return UiLanguage.text($r('app.string.ui_todo'));
      case '值得留意': return UiLanguage.text($r('app.string.ui_rev_matters'));
      case '灵感': return UiLanguage.text($r('app.string.ui_ch_ideas'));
      case '心力': return UiLanguage.text($r('app.string.ui_rev_energy'));
      case '要紧的': return UiLanguage.text($r('app.string.ui_rev_important'));
      case '待跟进的重点': return UiLanguage.text($r('app.string.ui_rev_follow'));
      default: return id;
    }
  }

  static markdown(doc: ReviewDoc): string {
    if (!doc.ok || doc.sections.length === 0) {
      return '';
    }
    let s: string = '## ' + UiLanguage.text($r('app.string.ui_review')) + '\n';
    if (doc.brief !== '') {
      s += `> ${doc.brief}\n\n`;
    }
    for (let i = 0; i < doc.sections.length; i++) {
      const sec: ReviewSection = doc.sections[i];
      s += `### ${Diary.sectionName(sec.title)}\n`;
      for (let j = 0; j < sec.lines.length; j++) {
        const ln: ReviewLine = sec.lines[j];
        s += `- ${ln.text}`;
        if (ln.eventId > 0 && ln.eventDay && ln.eventDay !== doc.day) {
          s += ` (${ln.eventDay} · E${ln.eventId})`;
        } else if (ln.eventId > 0) {
          s += ` <a href="#E${ln.eventId}">E${ln.eventId}</a>`;
        }
        s += '\n';
      }
    }
    return s;
  }

  private static input(scope: ReviewWindow, rows: number, events: DigestEvent[], items: DigestItem[],
    todos: TodoItem[], follow: string[]): string {
    const evs: Record<string, Object>[] = [];
    for (let i = 0; i < events.length; i++) {
      const e = events[i];
      evs.push({ 'id': i + 1, 'scene': e.scene, 'people': e.people, 'place': e.place ?? '',
        'title': e.title, 'summary': e.summary });
    }
    const its: Record<string, Object>[] = [];
    for (const item of items) {
      const hit = todos.find((t: TodoItem) => t.content === item.content);
      its.push({ 'category': item.category, 'content': item.content, 'due': item.due,
        'state': hit?.done ? 'done' : 'open' });
    }
    const data: Record<string, Object> = { 'date': scope.day, 'timeWindow': scope.label, 'rows': rows,
      'events': evs, 'items': its, 'starredStale': follow };
    return JSON.stringify(data);
  }

  private static active = new Map<string, Promise<ReviewDoc>>();

  static async generate(ctx: common.Context, day: string): Promise<ReviewDoc> {
    const current = Diary.active.get(day);
    if (current) return current;
    const work = Diary.createReview(ctx, day);
    Diary.active.set(day, work);
    try {
      return await work;
    } finally {
      Diary.active.delete(day);
    }
  }

  private static async createReview(ctx: common.Context, day: string): Promise<ReviewDoc> {
    const now: number = Date.now();
    const packLanguage: PromptPack = new PromptPack(ctx);
    const tpl: string = PromptPack.fill(Prompts.text(ctx, 'review', packLanguage),
      { 'APP_NAME': packLanguage.text('app_name') });
    const stamp: string = promptStamp(tpl);
    const fail = (err: string): ReviewDoc => {
      const d: ReviewDoc = {
        day: day, at: now, ok: false, brief: '', sections: [], promptStamp: stamp, err: err,
      };
      log('diary_fail', `${day}:${err}`);
      return d;
    };
    const scope = reviewWindow(day);
    const data = reviewMaterial(ctx, scope);
    if (!data.events.length && !data.items.length) {
      if (!data.follow.length) return fail(UiLanguage.text($r('app.string.ui_rev_empty')));
      const section: ReviewSection = { title: '待跟进的重点',
        lines: data.follow.map((title: string): ReviewLine => ({ text: title, eventId: 0 })) };
      const local: ReviewDoc = { day: day, at: now, ok: true, brief: '', sections: [section],
        promptStamp: stamp, model: 'local-starred-followup', err: '' };
      AtomicFile.writeText(Diary.path(ctx, day), JSON.stringify(local));
      return local;
    }
    if (!Digest.load(ctx)) return fail(UiLanguage.text($r('app.string.ui_rev_no_model')));
    const todos = MemoryStore.listTodos(ctx, true);
    const user = Diary.input(scope, data.count, data.events, data.items, todos, data.follow);
    let reply: AskReply;
    try {
      reply = await Digest.ask(ctx, tpl, user, '回顾');
    } catch (_) {
      return fail(UiLanguage.text($r('app.string.ui_rev_failed')));
    }
    const doc: ReviewDoc = Diary.parse(day, reply.content, stamp, data.sources);
    doc.model = reply.provider;
    if (!doc.ok) {
      return doc;
    }
    try {
      AtomicFile.writeText(Diary.path(ctx, day), JSON.stringify(doc));
    } catch (e) {
      log('diary_save_error', day);
      return fail(UiLanguage.text($r('app.string.ui_rev_failed')));
    }
    log('diary_done', `${day}:${doc.sections.length}栏/${doc.brief.length}字/${reply.provider}`);
    return doc;
  }

  static parse(day: string, content: string, stamp: string, sources?: ReviewSource[]): ReviewDoc {
    const at: number = Date.now();
    let body: string = content.trim();
    if (body.startsWith('```')) {
      const nl: number = body.indexOf('\n');
      body = nl >= 0 ? body.substring(nl + 1) : body;
      if (body.endsWith('```')) {
        body = body.substring(0, body.length - 3);
      }
    }
    const l: number = body.indexOf('{');
    const r: number = body.lastIndexOf('}');
    if (l >= 0 && r > l) {
      body = body.substring(l, r + 1);
    }
    let raw: RawReview;
    try {
      raw = JSON.parse(body) as RawReview;
      if (!raw || !Array.isArray(raw.sections)) throw new Error('review_sections');
    } catch (e) {
      return {
        day: day, at: at, ok: false, brief: '', sections: [], promptStamp: stamp,
        err: UiLanguage.text($r('app.string.ui_rev_error_parse')),
      };
    }
    const secs: ReviewSection[] = [];
    const rawSecs: RawSection[] = raw.sections ? raw.sections : [];
    for (let i = 0; i < ORDER.length; i++) {
      const name: string = ORDER[i];
      for (let j = 0; j < rawSecs.length; j++) {
        const rs: RawSection = rawSecs[j];
        if (!rs || typeof rs.title !== 'string' || rs.title.trim() !== name) {
          continue;
        }
        const lines: ReviewLine[] = [];
        const rl: RawLine[] = Array.isArray(rs.lines) ? rs.lines : [];
        for (let k = 0; k < rl.length; k++) {
          const t: string = typeof rl[k]?.text === 'string' ? rl[k].text as string : '';
          if (t.trim() === '') {
            continue;
          }
          const id: number = Number(rl[k].eventId);
          const valid = Number.isSafeInteger(id) && id > 0;
          const link = valid && sources ? sources[id - 1] : undefined;
          if (link) {
            lines.push({ text: t.trim(), eventId: link.number, eventDay: link.day,
              eventFrom: link.from, eventStart: link.start });
          } else {
            lines.push({ text: t.trim(), eventId: valid && !sources ? id : 0 });
          }
        }
        if (lines.length > 0) {
          secs.push({ title: name, lines: lines });
        }
      }
    }
    const brief: string = typeof raw.brief === 'string' ? raw.brief.trim() : '';
    if (secs.length === 0) {
      return {
        day: day, at: at, ok: false, brief: brief, sections: [], promptStamp: stamp,
        err: UiLanguage.text($r('app.string.ui_rev_error_parse')),
      };
    }
    return { day: day, at: at, ok: true, brief: brief, sections: secs, promptStamp: stamp, err: '' };
  }

  static timeText(ms: number): string {
    return clock(ms);
  }
}
