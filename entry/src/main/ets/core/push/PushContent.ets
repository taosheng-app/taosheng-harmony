import { common } from '@kit.AbilityKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { MediaGuard } from '../MediaGuard';
import { MemoryStore } from '../MemoryStore';
import { MarkBook } from '../MarkBook';
import { LineMarks } from '../LineMarks';
import { DocIds } from '../DocIds';
import { MemoryDocs } from '../MemoryDocs';
import { SegmentStore, TranscriptRow } from '../SegmentStore';
import { Stars } from '../Stars';
import { Diary } from '../Diary';
import { FootprintBuilder } from '../Footprint';
import { NightThread } from '../NightThread';
import { ScreenArchive } from '../screentime/ScreenArchive';
import { parseDue } from '../TodoReminder';
import { PushDaily, PushSub } from '../PushDaily';
import { ChannelPlan } from './ChannelRules';

export interface RecordPayload {
  id?: number;
  start?: number;
  end?: number;
  title?: string;
  summary?: string;
  scene?: string;
  points?: string[];
  people?: string[];
  important?: boolean;
  starred?: boolean;
  category?: string;
  kind?: string;
  content?: string;
  due?: string;
  who?: string;
  at?: number;
  speaker?: string;
  text?: string;
}

export interface PushPart {
  data?: RecordPayload;
  kind?: string;
  id: string;
  text: string;
}

export function topicLabel(key: string): Resource {
  switch (key) {
    case 'records': return $r('app.string.ui_ch_record');
    case 'lines': return $r('app.string.ui_imp_origin');
    case 'dailyReview': return $r('app.string.ui_review');
    case 'weeklyReview': return $r('app.string.ui_ch_weekly');
    case 'skillCards': return $r('app.string.ui_ch_cards');
    case 'reminders': return $r('app.string.ui_reminders');
    case 'topics': return $r('app.string.ui_ch_topics');
    case 'things': return $r('app.string.ui_ch_things');
    case 'footprint': return $r('app.string.ui_ch_footprint');
    case 'screenTime': return $r('app.string.ui_screen_time');
    case 'sleep': return $r('app.string.ui_ch_sleep');
    case 'audio': return $r('app.string.ui_ch_audio');
    case 'timeline': return $r('app.string.ui_sc_timeline');
    case 'todos': return $r('app.string.ui_ch_todos');
    case 'ideas': return $r('app.string.ui_ch_ideas');
    case 'decisions': return $r('app.string.ui_ch_decisions');
    case 'starred': return $r('app.string.ui_ch_starred');
    default: return $r('app.string.ui_push');
  }
}

export function topicType(topic: string): string {
  if (topic === 'dailyReview') return 'daily_review';
  if (topic === 'weeklyReview') return 'weekly_review';
  if (topic === 'skillCards') return 'skill_card';
  if (topic === 'reminders') return 'todo_reminder';
  if (topic === 'footprint') return 'footprint';
  if (topic === 'screenTime') return 'screen_time';
  if (topic === 'lines') return 'transcript';
  if (topic === 'sleep' || topic === 'things' || topic === 'topics') return topic;
  return 'daily_memory';
}

export function docPath(topic: string, day: string, layout: string): string {
  if (layout === 'day') return 'days/' + day.substring(0, 7) + '/' + day + '/' + topicType(topic) + '.md';
  if (topic === 'records') return MemoryDocs.dailyPath(day);
  if (topic === 'lines') return MemoryDocs.transcriptPath(day);
  const name = topicType(topic);
  return name + '/' + day.substring(0, 7) + '/' + day + '_' + name + '.md';
}

export function pushClock(at: number): string {
  if (!at) return '';
  const d = new Date(at);
  return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
}

export function acceptsLine(row: TranscriptRow, sub: PushSub): boolean {
  if (!row.text.trim() || sub.lines === 'off') return false;
  if (sub.lines === 'me' && (row.spkName !== '我' || row.spkNotMe === true)) return false;
  if (sub.excludeMedia && row.spkName === '外放') return false;
  return sub.lines === 'me' || sub.lines === 'all';
}

function single(key: string, text: string): PushPart[] {
  return text.trim() ? [{ id: key, text: text.trim() }] : [];
}

function records(ctx: common.Context, day: string, sub: PushSub): PushPart[] {
  const out: PushPart[] = [];
  const rows = SegmentStore.loadTranscripts(ctx, day, true);
  const selected = sub.records;
  const media = sub.excludeMedia ? MediaGuard.ranges(rows) : [];
  const stars = selected.includes('starred') ? Stars.load(ctx) : [];
  const events = MemoryStore.loadDay(ctx, day, true).events;
  for (const event of events) {
    if (sub.excludeMedia && rows.slice(Math.max(0, event.from - 1), event.to).some(row =>
      row.spkName === '外放' || MediaGuard.isMedia(row.startMs, media))) continue;
    const marked = selected.includes('starred') && (event.important === true ||
      stars.some(star => star.day === day && star.from === event.from && star.to === event.to));
    if (!selected.includes('timeline') && !marked) continue;
    const time = pushClock(event.startMs ?? rows[event.from - 1]?.startMs ?? 0);
    const header = '### ' + (marked ? '★ ' : '') + time + ' ' + event.title;
    const parts: string[] = [header.trim(), event.summary];
    for (const point of event.points ?? []) parts.push('- ' + point);
    const key = event.sourceEventId ? 'e' + event.sourceEventId : 'e:' + event.from + '-' + event.to;
    const last = rows[event.to - 1];
    const data: RecordPayload = { start: event.startMs ?? rows[event.from - 1]?.startMs ?? 0,
      end: event.endMs ?? (last ? last.startMs + last.durMs : 0), title: event.title, summary: event.summary,
      points: event.points, people: event.people, scene: event.scene, important: event.important === true, starred: marked };
    out.push({ id: key, kind: 'event', data: data, text: parts.filter(s => s !== '').join('\n') });
  }
  const items = MemoryStore.itemsOfDay(ctx, day, true);
  for (const item of items) {
    if (!PushDaily.itemOn(sub, item.category, item.kind)) continue;
    const time = item.due ? ' · ' + item.due : '';
    const line = item.rowId ? rows.find(row => row.id === item.rowId) : undefined;
    if (line && sub.excludeMedia && (line.spkName === '外放' || MediaGuard.isMedia(line.startMs, media))) continue;
    const data: RecordPayload = { category: item.category, kind: item.kind, content: item.content,
      due: item.due, who: item.who, at: line?.startMs };
    out.push({ id: 'i:' + (item.rowId || item.content) + ':' + item.category, kind: 'item', data: data,
      text: '- **' + item.category + '** ' + item.content + time });
  }
  return out;
}

async function screen(ctx: common.Context, day: string): Promise<PushPart[]> {
  if (!ScreenArchive.available(ctx.filesDir)) return [];
  const archive = new ScreenArchive(ctx.filesDir);
  await archive.open();
  const report = await archive.report(new Date(day + 'T12:00:00').getTime(), false);
  if (report.minutes <= 0) return [];
  const lines: string[] = [UiLanguage.text($r('app.string.ui_sc_minutes'), [String(report.minutes)])];
  for (const app of report.apps) {
    lines.push('- ' + app.name + ' · ' + UiLanguage.text($r('app.string.ui_sc_minutes'), [String(app.minutes)]));
  }
  return single('screenTime', lines.join('\n'));
}

/** 只读用户已经生成的结果。预览、重试、定时同步均不重新转写或调用模型。 */
export async function collectContent(ctx: common.Context, day: string, topic: string, plan: ChannelPlan,
  now: number, folder: boolean = false): Promise<PushPart[]> {
  const sub = plan.sub;
  if (topic === 'records' && sub.records.length) return records(ctx, day, sub);
  if (topic === 'lines' && sub.lines !== 'off') {
    const out: PushPart[] = [];
    const rows = SegmentStore.loadTranscripts(ctx, day, true);
    const marks = folder ? MarkBook.index(ctx, day, rows, true) : undefined;
    if (marks && marks.byRow.size) DocIds.ensure(ctx);
    const media = sub.excludeMedia ? MediaGuard.ranges(rows) : [];
    for (const row of rows) {
      if (!acceptsLine(row, sub) || MediaGuard.isMedia(row.startMs, media)) continue;
      const label = row.spkName ? row.spkName + ' · ' : '';
      const data: RecordPayload = { at: row.startMs, end: row.startMs + row.durMs, speaker: row.spkName, text: row.text };
      const hits = marks?.byRow.get(row.id);
      const suffix = hits ? ' · L' + MemoryDocs.lineNo(row.id) + LineMarks.suffix(hits) : '';
      out.push({ id: row.id, kind: 'line', data: data, text: '- ' + pushClock(row.startMs) + ' ' + label + row.text + suffix });
    }
    return out;
  }
  if (topic === 'dailyReview' && sub.dailyReview) {
    const review = Diary.load(ctx, day);
    return review ? single(topic, Diary.markdown(review)) : [];
  }
  if ((topic === 'weeklyReview' && sub.weeklyReview) || (topic === 'skillCards' && sub.skillCards)) {
    return single(topic, PushDaily.cardsMarkdown(ctx, day, sub, topic));
  }
  if (topic === 'reminders' && sub.reminders) {
    const tasks: PushPart[] = [];
    for (const item of MemoryStore.listTodos(ctx, false)) {
      if (item.done || !item.due.startsWith(day)) continue;
      const due = parseDue(item.due);
      if (due > 0 && due <= now) tasks.push({ id: String(item.id) + ':' + item.due, text: '- ' + item.due + ' · ' + item.content });
    }
    return tasks;
  }
  if (topic === 'footprint' && sub.footprint) {
    const report = FootprintBuilder.build(ctx, day, now);
    return report ? single(topic, FootprintBuilder.markdown(report)) : [];
  }
  if (topic === 'screenTime' && sub.screenTime) return screen(ctx, day);
  if (topic === 'sleep' && sub.sleep) return single(topic, NightThread.forDay(ctx, day));
  if (topic === 'topics' && sub.topics) return single(topic, PushDaily.topicsMarkdown(ctx, day));
  if (topic === 'things' && sub.things) return single(topic, PushDaily.thingsMarkdown(ctx, day));
  return [];
}
