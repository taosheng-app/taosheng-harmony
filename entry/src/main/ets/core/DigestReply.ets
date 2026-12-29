import { DigestEvent, DigestResult, DigestDoneHint, DigestTodo } from './Digest';
import { TranscriptRow } from './SegmentStore';

// 依据校验参考 JollyX 的社区修复 3ca74d5。编号只在本批有效。
interface Evidence {
  title?: number[];
  summary?: number[];
  points?: number[][];
}

interface RawItem {
  category?: string;
  kind?: string;
  content?: string;
  due?: string;
  who?: string;
  /** 直接依据的本批原话编号（提示词里要求每条都必须给）。 */
  line?: number;
}

interface RawEvent {
  evidence?: Evidence;
  from?: number;
  to?: number;
  scene?: string;
  title?: string;
  summary?: string;
  points?: string[];
  people?: string[];
  place?: string;
}

interface RawDigest {
  events?: RawEvent[];
  items?: RawItem[];
  done_hints?: RawDoneHint[];
}

interface RawDoneHint {
  item_id?: number;
  line_id?: number;
}

function clean(value?: string): string {
  return typeof value === 'string' ? value.trim() : '';
}

function valid(n: number, lo: number, hi: number): boolean {
  return Number.isInteger(n) && n >= lo && n <= hi;
}

function supported(refs: number[] | undefined, lo: number, hi: number): boolean {
  return Array.isArray(refs) && refs.length > 0 && refs.every((n: number) => valid(n, lo, hi));
}

function eventOf(e: RawEvent, batch: TranscriptRow[], numbers: Map<string, number>,
  next: number, requireEvidence: boolean): DigestEvent {
  const a = e.from ?? 0;
  const b = e.to ?? 0;
  if (a !== next || !valid(b, a, batch.length)) throw new Error('invalid_range');
  const first = batch[a - 1];
  const last = batch[b - 1];
  const from = numbers.get(first.id) ?? 0;
  const to = numbers.get(last.id) ?? 0;
  const title = clean(e.title);
  const proof = e.evidence;
  if (!title || !from || to < from || ((requireEvidence || proof) && !supported(proof?.title, a, b))) {
    throw new Error('invalid_event');
  }
  const points: string[] = [];
  if (Array.isArray(e.points)) {
    e.points.forEach((p: string, i: number) => {
      if (clean(p) && (!proof || supported(proof.points?.[i], a, b))) points.push(clean(p));
    });
  }
  const summary = !proof || supported(proof.summary, a, b) ? clean(e.summary) : points.join(' ');
  if (requireEvidence && !summary) throw new Error('unsupported_summary');
  const members = batch.slice(a - 1, b);
  const people = Array.isArray(e.people) ? e.people.filter((name: string) =>
    clean(name) !== '' && !/^说话人\d+$/.test(name) && (!proof || members.some((r: TranscriptRow) =>
      r.spkName === name || r.text.includes(name)))) : [];
  return {
    from: from, to: to, title: title, scene: clean(e.scene) || '其他', people: people, points: points,
    rowIds: members.map((r: TranscriptRow) => r.id),
    summary: summary,
    place: e.place === 'null' ? '' : clean(e.place),
    startMs: first.startMs, endMs: last.startMs + (last.durMs > 0 ? last.durMs : 1000),
  };
}

/** 先验证整批覆盖和出处。坏事件由调用方重试，坏提取项单独丢弃。 */
export function parseDigestReply(content: string, batch: TranscriptRow[], numbers: Map<string, number>,
  todos: DigestTodo[], requireEvidence: boolean): DigestResult {
  const raw = JSON.parse(content) as RawDigest;
  if (!raw || !Array.isArray(raw.events) || !raw.events.length || !Array.isArray(raw.items)) {
    throw new Error('empty_result');
  }
  const hints: DigestDoneHint[] = [];
  const out: DigestResult = { events: [], items: [], doneIds: [], hints: hints };
  let next = 1;
  for (const e of raw.events) {
    out.events.push(eventOf(e, batch, numbers, next, requireEvidence));
    next = (e.to ?? 0) + 1;
  }
  if (next !== batch.length + 1) throw new Error('incomplete_batch');
  for (const item of raw.items) {
    const line = item?.line ?? 0;
    if (!valid(line, 1, batch.length) || !clean(item.content)) continue;
    const category = clean(item.category);
    if (!['待办', '约定', '灵感', '关键信息', '决定', '知识'].includes(category)) continue;
    if (category === '待办' && clean(item.kind) === '别人答应我') continue;
    out.items.push({ category: category, content: clean(item.content), kind: clean(item.kind),
      due: clean(item.due), who: clean(item.who), rowId: batch[line - 1].id });
  }
  const allowed = new Set<number>(todos.map((t: DigestTodo) => t.id));
  if (Array.isArray(raw.done_hints)) {
    for (const hint of raw.done_hints) {
      const id = hint?.item_id ?? 0;
      const line = hint?.line_id ?? 0;
      if (!allowed.has(id) || !valid(line, 1, batch.length)) continue;
      const row = batch[line - 1];
      const lineId = numbers.get(row.id);
      if (!lineId || !clean(row.text)) continue;
      allowed.delete(id);
      hints.push({ itemId: id, lineId: lineId, text: row.text.trim().slice(0, 120) });
      out.doneIds.push(id);
    }
  }
  return out;
}
