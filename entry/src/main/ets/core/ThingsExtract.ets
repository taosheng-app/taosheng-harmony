/**
 * 寻物抽取：把原话交给模型，按原版 things.md 的口径拆成「东西 + 动作 + 位置」。
 *
 * 提示词逐条对齐原版 assets/prompts/things.md（只替换 {{CALENDAR}}）。
 * 手动添加和自动检测共用同一套提示词与解析，区别只在 mode 与 lines 的来源。
 */
import { Prompts } from './Prompts';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Digest, AskReply } from './Digest';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { Things, ThingDraft, ThingDrafts, ThingRec, ThingEdit, ThingView,
  ACTION_PLACED, ACTION_LENT, ACTION_RETURNED, ACTION_TAKEN,
  STATUS_PENDING, ORIGIN_LIVE, ORIGIN_TYPED, OWNER_MINE, OWNER_FAMILY, OWNER_OTHERS } from './Things';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/** 原版提示词正文；{{CALENDAR}} 由 calendarBlock() 填。 */
interface RawItem {
  name?: string | null;
  aliases?: string[] | null;
  action?: string | null;
  place?: string | null;
  who?: string | null;
  owner?: string | null;
  lineId?: number | null;
  explicit?: boolean | null;
  knownId?: string | null;
  confident?: boolean | null;
}

interface RawOut {
  items?: RawItem[] | null;
}

export interface ThingLine {
  /** 我们自己编的连续编号（1..n），模型只回这个数。 */
  n: number;
  /** 原文行 id，用来回填 sourceLineId。 */
  rowId: string;
  text: string;
  at: number;
  speaker: string;
}

function s(v: string | null | undefined): string {
  return v === null || v === undefined ? '' : `${v}`.trim();
}

function actionOf(v: string | null | undefined): string {
  const a: string = s(v);
  if (a === ACTION_PLACED || a === ACTION_LENT || a === ACTION_RETURNED || a === ACTION_TAKEN) {
    return a;
  }
  return '';
}

function ownerOf(v: string | null | undefined): string {
  const o: string = s(v);
  if (o === OWNER_FAMILY || o === OWNER_OTHERS) {
    return o;
  }
  return OWNER_MINE;
}

function calendarBlock(): string {
  const d: Date = new Date();
  const wd: string[] = ['日', '一', '二', '三', '四', '五', '六'];
  return `今天是 ${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} 星期${wd[d.getDay()]}，` +
    `现在是 ${pad2(d.getHours())}:${pad2(d.getMinutes())}。`;
}

/** 「今天 14:20」这种给模型看的绝对时间。 */
function stampFull(at: number): string {
  const d: Date = new Date(at);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export class ThingsExtract {
  /** 取一段原话 + 已知物品，问一次模型。返回严格按「行 → 事实」的草稿（未入库）。 */
  private static async ask(ctx: common.Context, mode: string, lines: ThingLine[],
    contextTexts: string[]): Promise<ThingDraft[]> {
    const known: string[] = [];
    const views: ThingView[] = Things.things(ctx);
    for (let i = 0; i < views.length && i < 60; i++) {
      const t: ThingView = views[i];
      known.push(JSON.stringify({
        id: t.id, name: t.name, aliases: t.aliases,
        place: t.lastPlace !== '' ? t.lastPlace : t.latest.place,
        action: t.latest.action, who: t.latest.who,
      }));
    }
    const lineJson: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      lineJson.push(JSON.stringify({
        id: lines[i].n, at: stampFull(lines[i].at), segmentId: 0,
        speaker: lines[i].speaker === '' ? '未知' : lines[i].speaker, text: lines[i].text,
      }));
    }
    const ctxJson: string[] = [];
    for (let i = 0; i < contextTexts.length; i++) {
      ctxJson.push(JSON.stringify(contextTexts[i]));
    }
    const user: string = `{"mode":"${mode}","lines":[${lineJson.join(',')}],` +
      `"context":[${ctxJson.join(',')}],"known":[${known.join(',')}]}`;
    const system: string = Prompts.text(ctx, 'things').replace('{{CALENDAR}}', () => calendarBlock());
    const reply: AskReply = await Digest.ask(ctx, system, user, '寻物');
    const out: ThingDraft[] = ThingsExtract.parse(reply.content, lines, ctx);
    log('thing_ask', `${mode}:${lines.length}:${out.length}:${reply.provider}`);
    return out;
  }

  /** 手动添加：一段话拆成多条，失败回落成「一条，名字=原话前 12 字」。 */
  static async manual(ctx: common.Context, text: string): Promise<ThingDrafts> {
    const raw: string = text.trim();
    const fallback: ThingDrafts = {
      items: [{ name: raw.substring(0, 12), action: ACTION_PLACED, place: '', who: '',
        owner: OWNER_MINE, thingId: '', sameAsId: '', n: 0 }],
      parsed: false,
    };
    if (raw === '') {
      return { items: [], parsed: false };
    }
    const line: ThingLine = { n: 1, rowId: '', text: raw, at: Date.now(), speaker: '我' };
    try {
      const items: ThingDraft[] = await ThingsExtract.withTimeout(
        ThingsExtract.ask(ctx, 'manual', [line], []), 20000);
      if (items.length === 0) {
        log('thing_manual_empty', raw.length);
        return fallback;
      }
      return { items: items, parsed: true };
    } catch (e) {
      log('thing_manual_fallback', `${e}`);
      return fallback;
    }
  }

  private static withTimeout(p: Promise<ThingDraft[]>, ms: number): Promise<ThingDraft[]> {
    return new Promise<ThingDraft[]>((resolve: (v: ThingDraft[]) => void,
      reject: (e: Error) => void) => {
      let done: boolean = false;
      const timer: number = setTimeout(() => {
        if (!done) {
          done = true;
          reject(new Error('timeout'));
        }
      }, ms);
      p.then((v: ThingDraft[]) => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve(v);
        }
      }).catch((e: Error) => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          reject(e);
        }
      });
    });
  }

  /** 解析模型输出：只认文档里那套字段，非法动作丢掉，lineId 必须来自本批。 */
  static parse(content: string, lines: ThingLine[], ctx: common.Context): ThingDraft[] {
    const rawOut: string = ThingsExtract.jsonSlice(content);
    if (rawOut === '') {
      log('thing_parse_nojson', content.length);
      return [];
    }
    let body: RawOut;
    try {
      body = JSON.parse(rawOut) as RawOut;
    } catch (e) {
      log('thing_parse_error', `${e}`);
      return [];
    }
    if (!body || !body.items) {
      return [];
    }
    const out: ThingDraft[] = [];
    for (let i = 0; i < body.items.length; i++) {
      const it: RawItem = body.items[i];
      const name: string = s(it.name);
      const action: string = actionOf(it.action);
      if (name === '' || action === '') {
        continue;
      }
      const place: string = s(it.place);
      const who: string = s(it.who);
      // 门禁与原版一致：放在必须给位置，借给必须给借给谁；其余位置可空。
      if (action === ACTION_PLACED && place === '') {
        continue;
      }
      if (action === ACTION_LENT && who === '') {
        continue;
      }
      let n: number = 0;
      if (it.lineId !== null && it.lineId !== undefined) {
        for (let k = 0; k < lines.length; k++) {
          if (lines[k].n === it.lineId) {
            n = it.lineId;
            break;
          }
        }
      }
      let thingId: string = '';
      let sameAsId: string = '';
      const knownId: string = s(it.knownId);
      if (knownId !== '') {
        const view: ThingView | undefined = Things.thing(ctx, knownId);
        if (view !== undefined) {
          if (it.confident === true) {
            thingId = view.id;
          } else {
            // 疑似同一实物：确认时问一句「是之前的『xx』吗？」，答新的一样就新建。
            sameAsId = view.id;
          }
        }
      }
      out.push({
        name: name, action: action, place: place,
        who: action === ACTION_LENT || action === ACTION_RETURNED ? who : '',
        owner: ownerOf(it.owner), thingId: thingId, sameAsId: sameAsId, n: n,
      });
    }
    return out;
  }

  private static jsonSlice(content: string): string {
    const a: number = content.indexOf('{');
    const b: number = content.lastIndexOf('}');
    if (a < 0 || b <= a) {
      return '';
    }
    return content.substring(a, b + 1);
  }

  /** 自动检测用：把一批原话抽成待确认记录（不入库，交给 Things.propose）。 */
  static async live(ctx: common.Context, rows: TranscriptRow[]): Promise<ThingRec[]> {
    const lines: ThingLine[] = [];
    const byN: Map<number, TranscriptRow> = new Map<number, TranscriptRow>();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].text.trim() === '') {
        continue;
      }
      const n: number = lines.length + 1;
      lines.push({
        n: n, rowId: rows[i].id, text: rows[i].text, at: rows[i].startMs,
        speaker: rows[i].spkName !== undefined ? rows[i].spkName : '',
      });
      byN.set(n, rows[i]);
    }
    if (lines.length === 0) {
      return [];
    }
    const drafts: ThingDraft[] = await ThingsExtract.ask(ctx, 'live', lines, []);
    const out: ThingRec[] = [];
    for (let i = 0; i < drafts.length; i++) {
      const d: ThingDraft = drafts[i];
      const row: TranscriptRow | undefined = d.n > 0 ? byN.get(d.n) : undefined;
      out.push({
        id: '', thingId: d.thingId, name: d.name, action: d.action, place: d.place, who: d.who,
        owner: d.owner, at: row !== undefined ? row.startMs : Date.now(),
        sourceLineId: row !== undefined ? row.id : '',
        sourceText: row !== undefined ? row.text : '',
        status: STATUS_PENDING,
        origin: ORIGIN_LIVE, explicit: false, sameAsId: d.sameAsId, createdAt: 0, acceptedAt: 0,
        aliases: [],
      });
    }
    return out;
  }

  /** 手动添加落库（origin=Typed）。 */
  static saveManual(ctx: common.Context, drafts: ThingDraft[], sourceText: string): number {
    return Things.add(ctx, drafts, ORIGIN_TYPED, sourceText);
  }

  /** 一条草稿的可读预览：电钻 → 阳台柜（原版 ThingEditFields 的实时预览）。 */
  static preview(name: string, action: string, place: string, who: string): string {
    const n: string = name.trim() === '' ? '这样东西' : name.trim();
    if (action === ACTION_LENT) {
      return `${n} 借给 ${who.trim() === '' ? '谁' : who.trim()}`;
    }
    if (action === ACTION_TAKEN) {
      return `${n} 带走了`;
    }
    if (action === ACTION_RETURNED) {
      return place.trim() === '' ? `${n} 还回来了` : `${n} 还回来了 · 放在 ${place.trim()}`;
    }
    return `${n} → ${place.trim() === '' ? '哪儿' : place.trim()}`;
  }

  static editOf(name: string, action: string, place: string, who: string, owner: string): ThingEdit {
    return { name: name, action: action, place: place, who: who, owner: owner };
  }
}
