import { DigestEvent } from '../Digest';
import { TranscriptRow } from '../SegmentStore';
import { SkillCard, SkillValue } from '../Skills';
import { StoredItem } from '../MemoryStore';
import { ReviewDoc } from '../Diary';
import { TopicRec } from '../Topic';
import { StarRec } from '../Stars';
import { linkDay } from './LinkRules';

interface CleanField {
  key: string;
  label: string;
  type: string;
}

export interface CardDoc {
  id: number;
  date: string;
  title: string;
  skill: string;
  summary: string;
  fields: CleanField[];
  values: Record<string, SkillValue>;
  at: number;
}

export interface EventDoc {
  id: number;
  start: number;
  end: number;
  title: string;
  summary: string;
  points: string[];
  people: string[];
  scene: string;
  important: boolean;
  starred: boolean;
  place?: string;
}

interface SectionDoc {
  title: string;
  lines: string[];
}

interface ReviewEntry {
  id: number;
  type: string;
  startDate: string;
  endDate: string;
  brief: string;
  sections: SectionDoc[];
}

interface ItemDoc {
  id: number;
  category: string;
  kind: string;
  content: string;
  status: string;
  at: number;
  due: string;
  who: string;
}

export interface DailyDoc {
  date: string;
  events: EventDoc[];
  media: EventDoc[];
  items: ItemDoc[];
  reviews: ReviewEntry[];
  cards: CardDoc[];
}

export interface ItemView {
  item: StoredItem;
  status: string;
}

export interface DaySource {
  date: string;
  events: DigestEvent[];
  rows: TranscriptRow[];
  items: ItemView[];
  cards: SkillCard[];
  stars: StarRec[];
  review?: ReviewDoc;
}

interface TimeSpan {
  start: string;
  end: string;
}

export interface SceneDoc {
  minutes: number;
  spans: TimeSpan[];
}

export interface SceneRange {
  scene: string;
  start: number;
  end: number;
}

export function sceneStats(events: SceneRange[], dayStart: number, dayEnd: number): Record<string, SceneDoc> {
  const out: Record<string, SceneDoc> = {};
  const groups = new Map<string, SceneRange[]>();
  for (const e of events) {
    if (e.scene === '媒体' || !e.scene || e.scene === '__proto__') continue;
    if (!groups.has(e.scene)) groups.set(e.scene, []);
    groups.get(e.scene)!.push(e);
  }
  groups.forEach((group: SceneRange[], scene: string) => {
    const spans: TimeSpan[] = [];
    let previous = dayStart;
    let duration = 0;
    for (const event of group.sort((a: SceneRange, b: SceneRange): number => a.start - b.start)) {
      const start = Math.max(dayStart, event.start);
      const end = Math.min(dayEnd, event.end);
      if (!(start < end)) continue;
      duration += Math.max(0, end - Math.max(previous, start));
      previous = Math.max(previous, end);
      spans.push({ start: new Date(start).toISOString(), end: new Date(end).toISOString() });
    }
    const row: SceneDoc = { minutes: Math.floor(duration / 60000), spans: spans };
    out[scene] = row;
  });
  return out;
}

function clock(at: number): string {
  const d = new Date(at);
  return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
}

// 本机的条目 ID 可能含有原文。导出只用日内序号，避免把已修改的内容从标识中带出。
function ordinal(day: string, index: number): number {
  return Number(day.replace(/-/g, '')) * 1000000 + index + 1;
}

function strings(values?: string[]): string[] {
  return (values ?? []).filter((v: string): boolean => typeof v === 'string');
}

/** 只复制确认可见的值。新加的本地字段、证据、提示词、原稿和引文不自动对外开放。 */
export function cardDoc(card: SkillCard, index: number): CardDoc {
  const fields: CleanField[] = [];
  const values: Record<string, SkillValue> = {};
  for (const field of card.fields) {
    if (field.type.toLowerCase() === 'quotes' || field.key.toLowerCase() === 'quotes' ||
      field.key === '__proto__' || field.key === 'constructor') continue;
    const v = card.values[field.key];
    if (!v) continue;
    fields.push({ key: field.key, label: field.label, type: field.type });
    const value: SkillValue = {};
    if (typeof v.text === 'string') value.text = v.text;
    if (v.items) value.items = strings(v.items);
    if (v.sections) value.sections = strings(v.sections);
    if (v.checked) value.checked = v.checked.map((b: boolean): boolean => b === true);
    if (typeof v.number === 'number') value.number = v.number;
    if (typeof v.rating === 'number') value.rating = v.rating;
    if (typeof v.unit === 'string') value.unit = v.unit;
    values[field.key] = value;
  }
  return { id: ordinal(card.date, index), date: card.date, title: card.title, skill: card.skillName,
    summary: card.summary, fields: fields, values: values, at: card.at };
}

export function eventRange(event: DigestEvent, rows: TranscriptRow[], fallback: number): SceneRange {
  const first = rows[event.from - 1];
  const last = rows[event.to - 1];
  const start = event.startMs || first?.startMs || fallback;
  const end = event.endMs || (last ? last.startMs + last.durMs : start);
  return { scene: event.scene, start: start, end: Math.max(start, end) };
}

export function dailyDoc(input: DaySource, places: boolean, now: number): DailyDoc {
  const day = input.date;
  const doc: DailyDoc = { date: day, events: [], items: [], cards: [], reviews: [], media: [] };
  const start = new Date(day + 'T00:00:00').getTime();
  let number = 0;
  for (const event of input.events) {
    const at = eventRange(event, input.rows, start);
    if (linkDay(at.start) !== day || at.start > now) continue;
    const marked = input.stars.some((r: StarRec): boolean => r.day === day && r.from === event.from && r.to === event.to);
    const row: EventDoc = { id: ordinal(day, number++), start: at.start, end: Math.min(at.end, now), title: event.title,
      summary: event.summary, points: strings(event.points), people: strings(event.people), scene: event.scene,
      important: event.important === true, starred: marked };
    if (places && event.place) row.place = event.place;
    if (event.scene === '媒体') doc.media.push(row);
    else doc.events.push(row);
  }
  for (const entry of input.items) {
    const item = entry.item;
    if (item.day !== day) continue;
    doc.items.push({ id: ordinal(day, doc.items.length), category: item.category, kind: item.kind, content: item.content,
      status: entry.status, at: item.createdAt, due: item.due, who: item.who });
  }
  const review = input.review;
  if (review?.ok && review.day === day) {
    const sections: SectionDoc[] = [];
    for (const section of review.sections) {
      sections.push({ title: section.title, lines: strings(section.lines.map(line => line.text)) });
    }
    doc.reviews.push({ id: ordinal(day, 0), type: 'daily', startDate: day, endDate: day,
      brief: review.brief, sections: sections });
  }
  for (const card of input.cards) {
    if (card.date === day && !card.deletedAt && card.skillId !== 'weekly') doc.cards.push(cardDoc(card, doc.cards.length));
  }
  return doc;
}

export function cardMarkdown(card: CardDoc): string {
  const out: string[] = ['## ' + card.date + ' · ' + (card.title || card.skill), card.summary];
  for (const field of card.fields) {
    const value = card.values[field.key];
    const blocks: string[] = [];
    if (value.text) blocks.push(value.text);
    if (value.number !== undefined) blocks.push(String(value.number) + (value.unit ?? ''));
    if (value.rating !== undefined) blocks.push(String(value.rating));
    for (const s of value.sections ?? []) blocks.push(s);
    const items = value.items ?? [];
    for (let i = 0; i < items.length; i++) {
      const mark = value.checked ? (value.checked[i] ? '[x] ' : '[ ] ') : '';
      blocks.push('- ' + mark + items[i]);
    }
    if (blocks.length) out.push('### ' + field.label, blocks.join('\n'));
  }
  return out.filter((s: string): boolean => !!s).join('\n\n') + '\n';
}

export function topicMarkdown(topic: TopicRec): string {
  const out: string[] = ['## ' + linkDay(topic.createdAt) + ' · ' + (topic.name || topic.kind)];
  // 口播的原稿、会中打点和可恢复的旧纪要都不属于整理结果。
  if (topic.summary) out.push(topic.summary);
  const blocked = new Set<string>();
  if (topic.sourceCard) {
    for (const f of topic.sourceCard.fields) if (f.type === 'Quotes') blocked.add(f.key);
  }
  for (const s of topic.sections ?? []) {
    if (blocked.has(s.key) || s.kind.toLowerCase() === 'quotes' || s.key.toLowerCase() === 'quotes') continue;
    if (s.text || s.items.length) out.push('### ' + s.label);
    if (s.text) out.push(s.text);
    for (const text of strings(s.items)) out.push('- ' + text);
  }
  if (out.length === 1 && topic.organized) out.push(topic.organized);
  for (const text of strings(topic.points)) out.push('- ' + text);
  return out.join('\n\n') + '\n';
}

export function itemMarkdown(item: StoredItem): string {
  return '- ' + item.day + ' · ' + item.category + ' · ' + item.content + (item.due ? ' · ' + item.due : '') +
    (item.who ? ' · ' + item.who : '');
}

export function dailyMarkdown(doc: DailyDoc): string {
  const out: string[] = ['# ' + doc.date];
  for (const review of doc.reviews) {
    out.push('## 每日回顾', review.brief);
    for (const section of review.sections) {
      out.push('### ' + section.title);
      for (const line of section.lines) out.push('- ' + line);
    }
  }
  for (const kind of ['events', 'media']) {
    const events = kind === 'events' ? doc.events : doc.media;
    if (!events.length) continue;
    out.push(kind === 'events' ? '## 时间线' : '## 媒体');
    for (const event of events) {
      out.push('### ' + (event.starred ? '★ ' : '') + clock(event.start) + ' · ' + event.title);
      if (event.place) out.push(event.place);
      if (event.summary) out.push(event.summary);
      for (const text of event.points) out.push('- ' + text);
    }
  }
  for (const item of doc.items) {
    out.push('- ' + item.category + ' · ' + item.content + (item.due ? ' · ' + item.due : ''));
  }
  for (const card of doc.cards) out.push(cardMarkdown(card));
  return out.join('\n\n') + '\n';
}

export function transcriptMarkdown(rows: TranscriptRow[], day: string, now: number): string {
  const out = ['# ' + day + ' · 原话'];
  for (let n = 0; n < rows.length; n++) {
    const row = rows[n];
    if (!row.text.trim() || row.startMs > now || linkDay(row.startMs) !== day) continue;
    out.push('\n### L' + ordinal(day, n) + ' · ' + clock(row.startMs) + ' · ' + (row.spkName || row.spkTag || '某人'));
    out.push(row.text);
  }
  return out.join('\n') + '\n';
}
