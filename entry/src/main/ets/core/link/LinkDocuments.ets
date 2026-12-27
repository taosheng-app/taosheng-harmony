import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { documentZip } from 'libtaobackup.so';
import { Diary } from '../Diary';
import { FootprintBuilder } from '../Footprint';
import { MemoryStore, StoredItem } from '../MemoryStore';
import { NightPoint, NightTrend } from '../NightTrend';
import { ScreenArchive } from '../screentime/ScreenArchive';
import { SegmentStore } from '../SegmentStore';
import { AppFlags } from '../Settings';
import { Skills, SkillCard } from '../Skills';
import { Stars, StarRec } from '../Stars';
import { ST_DONE, Topic, TopicRec } from '../Topic';
import { LinkSelection, LinkShares, PackSpec, linkDay, nextDay, packSpecs, scopeOf, validDay, validLink } from './LinkRules';
import { ItemView, SceneDoc, SceneRange, cardDoc, cardMarkdown, dailyDoc, dailyMarkdown, eventRange, itemMarkdown,
  sceneStats, topicMarkdown, transcriptMarkdown } from './LinkFormat';

interface Manifest extends PackSpec {
  v: number;
  link: string;
}

interface SleepDay {
  onset: string;
  wake: string;
  sleepMillis: number;
}

interface AppTime {
  name: string;
  package: string;
  minutes: number;
}

interface ScreenDay {
  totalMinutes: number;
  apps: AppTime[];
}

interface Stop {
  start: string;
  end: string;
  minutes: number;
  name: string;
}

interface Stops {
  stays: Stop[];
}

interface DayStats {
  date: string;
  scenes: Record<string, SceneDoc>;
  sleep?: SleepDay;
  screenTime?: ScreenDay;
  places?: Stop[];
}

interface WeekStats {
  days: DayStats[];
}

export function availableShares(ctx: common.Context): LinkShares {
  return { transcript: true, places: AppFlags.locationOn, sleep: AppFlags.autoSleep && AppFlags.nightIncludeInPush,
    screen: ScreenArchive.available(ctx.filesDir) };
}

function readDates(dir: string, prefix: string, days: Set<string>): void {
  if (!fileIo.accessSync(dir)) return;
  for (const name of fileIo.listFileSync(dir)) {
    if (name.startsWith(prefix) && name.endsWith('.json')) {
      const key = name.slice(prefix.length, -5);
      if (validDay(key)) days.add(key);
    }
  }
}

function activity(kind: string, category: string): boolean {
  return ['待办', '约定', '备忘'].includes(category) || kind === '我要做';
}

function addItem(map: Map<string, ItemView[]>, item: StoredItem, status: string): void {
  if (!validDay(item.day)) return;
  if (!map.has(item.day)) map.set(item.day, []);
  map.get(item.day)!.push({ item: item, status: status });
}

function linkItems(ctx: common.Context): Map<string, ItemView[]> {
  const state = MemoryStore.loadState(ctx);
  const done = new Set<string>(state.done);
  const accepted = new Set<string>(state.accepted);
  const excluded = new Set<string>(state.hidden.concat(state.ignored));
  const out = new Map<string, ItemView[]>();
  for (const row of MemoryStore.loadItems(ctx, true)) {
    if (excluded.has(row.id)) continue;
    const action = activity(row.kind, row.category);
    addItem(out, row, done.has(row.id) ? 'Done' : (!action || accepted.has(row.id) ? 'Accepted' : 'Pending'));
  }
  for (const entry of state.manual) {
    if (excluded.has(entry.id)) continue;
    const item: StoredItem = { id: entry.id, day: entry.day, category: entry.category, kind: entry.kind,
      content: entry.content, due: entry.due, who: entry.who, createdAt: entry.createdAt };
    addItem(out, item, done.has(entry.id) ? 'Done' : 'Accepted');
  }
  return out;
}

/** 每次刷新重读本机可见记录。只把白名单字段交给内存 ZIP，文件系统上不暂存明文。 */
export class LinkDocuments {
  private readonly ctx: common.Context;
  private readonly now: number;
  private readonly today: string;
  private readonly enabled: LinkShares;
  private readonly selection: LinkSelection;
  private readonly days = new Set<string>();
  private readonly cards = new Map<string, SkillCard[]>();
  private readonly nights = new Map<string, NightPoint>();
  private readonly items: Map<string, ItemView[]>;
  private readonly topics: TopicRec[];
  private readonly stars: StarRec[];
  private screen?: ScreenArchive;
  private readonly check: () => void;

  constructor(ctx: common.Context, selection: LinkSelection, now: number, check: () => void) {
    this.ctx = ctx;
    this.selection = selection;
    this.now = now;
    this.today = linkDay(now);
    this.enabled = scopeOf(selection).enabled;
    this.check = check;
    this.check();
    this.items = linkItems(ctx);
    this.items.forEach((_items: ItemView[], day: string) => { this.days.add(day); });
    this.topics = Topic.load(ctx).filter((t: TopicRec): boolean => t.status === ST_DONE && t.createdAt <= now);
    for (const topic of this.topics) this.days.add(linkDay(topic.createdAt));
    this.stars = Stars.load(ctx);
    for (const day of MemoryStore.allDays(ctx)) this.days.add(day);
    readDates(ctx.filesDir + '/diary', '', this.days);
    for (const card of Skills.allCards(ctx)) {
      if (card.deletedAt || !validDay(card.date)) continue;
      this.days.add(card.date);
      if (!this.cards.has(card.date)) this.cards.set(card.date, []);
      this.cards.get(card.date)!.push(card);
    }
    if (this.enabled.sleep) {
      for (const night of NightTrend.load(ctx)) {
        this.days.add(night.day);
        this.nights.set(night.day, night);
      }
    }
    if (this.enabled.places) readDates(ctx.filesDir + '/location', 'points-', this.days);
  }

  /** 只返回当天可见的整理结果。转写仅用于换算事件时间，不导出逐字稿或附件。 */
  dailyMemory(day: string): string {
    this.check();
    if (!validDay(day) || day > this.today) throw new Error('link_scope');
    if (!this.days.has(day)) return '';
    const doc = dailyDoc({ date: day, events: MemoryStore.loadDay(this.ctx, day, true).events,
      rows: SegmentStore.loadTranscripts(this.ctx, day, true), items: this.items.get(day) ?? [],
      cards: this.cards.get(day) ?? [], stars: this.stars, review: Diary.load(this.ctx, day, true) }, false, this.now);
    if (!(doc.reviews.length + doc.events.length + doc.items.length + doc.media.length + doc.cards.length)) return '';
    return dailyMarkdown(doc);
  }

  async specs(): Promise<PackSpec[]> {
    this.check();
    if (this.enabled.screen && !this.screen) {
      const archive = new ScreenArchive(this.ctx.filesDir);
      await archive.open();
      this.check();
      this.screen = archive;
      if (archive.first > 0) {
        const max = Math.min(archive.last, this.now);
        for (let day = linkDay(archive.first); day <= linkDay(max); day = nextDay(day)) this.days.add(day);
      }
    }
    return packSpecs(this.today, this.selection, Array.from(this.days));
  }

  private library(spec: PackSpec, texts: string[]): void {
    const latest = spec.to < this.today ? spec.to : this.today;
    const todos: string[] = ['# 未完成待办与约定'];
    const weekly: string[] = ['# 每周回顾'];
    const topics: string[] = ['# 专题'];
    const dates = Array.from(this.days).filter((day: string): boolean =>
      validDay(day) && day >= spec.from && day <= latest).sort();
    for (const day of dates) {
      for (const row of this.items.get(day) ?? []) {
        if (row.status !== 'Done' && activity(row.item.kind, row.item.category)) todos.push(itemMarkdown(row.item));
      }
      for (const card of this.cards.get(day) ?? []) {
        if (card.skillId === 'weekly') weekly.push(cardMarkdown(cardDoc(card, 0)));
      }
    }
    for (const topic of this.topics) {
      const day = linkDay(topic.createdAt);
      if (day >= spec.from && day <= latest) topics.push(topicMarkdown(topic));
    }
    texts.push(todos.join('\n') + '\n', topics.join('\n') + '\n', weekly.join('\n') + '\n');
  }

  private async stats(day: string, events: SceneRange[], minimum: string): Promise<DayStats> {
    const from = new Date(day + 'T00:00:00').getTime();
    const to = Math.min(new Date(nextDay(day) + 'T00:00:00').getTime(), this.now);
    // 只用前一天跨午夜的区间补时长，指定日期之前的事件和文字不向前追溯。
    if (day > minimum) {
      for (const prev of MemoryStore.loadDay(this.ctx, nextDay(day, -1), true).events) {
        if (prev.startMs && prev.endMs && prev.startMs < from && prev.endMs > from) {
          events.push({ start: prev.startMs, end: prev.endMs, scene: prev.scene });
        }
      }
    }
    const result: DayStats = { date: day, scenes: sceneStats(events, from, to) };
    const night = this.nights.get(day);
    if (night && night.onsetMs > 0 && night.wakeMs > night.onsetMs && night.wakeMs <= this.now) {
      result.sleep = { onset: new Date(night.onsetMs).toISOString(), wake: new Date(night.wakeMs).toISOString(),
        sleepMillis: night.sleepMs };
    }
    if (this.enabled.places) {
      const data = FootprintBuilder.build(this.ctx, day, this.now);
      const stops: Stop[] = [];
      if (data) {
        for (const s of (JSON.parse(data.json) as Stops).stays) {
          const name = /^-?\d+(\.\d+)?,\s*-?\d+(\.\d+)?$/.test(s.name) ? '' : s.name;
          stops.push({ start: s.start, end: s.end, minutes: s.minutes, name: name });
        }
      }
      result.places = stops;
    }
    if (this.screen && from >= this.screen.first && from <= this.screen.last) {
      const report = await this.screen.report(from, false);
      this.check();
      const apps: AppTime[] = [];
      for (const app of report.apps) apps.push({ package: app.pkg, name: app.name, minutes: app.minutes });
      if (report.minutes > 0) result.screenTime = { totalMinutes: report.minutes, apps: apps };
    }
    return result;
  }

  async archive(link: string, spec: PackSpec, minimum: string): Promise<Uint8Array> {
    this.check();
    if (!validLink(link) || !validDay(minimum) || !validDay(spec.from) || !validDay(spec.to) ||
      spec.from < minimum || spec.from > spec.to || spec.from > this.today ||
      (spec.kind !== 'library' && spec.to > nextDay(spec.from, 6)) ||
      !['digest', 'transcript', 'library'].includes(spec.kind) ||
      (spec.kind === 'transcript' && !this.enabled.transcript)) throw new Error('link_scope');
    const manifest: Manifest = { kind: spec.kind, from: spec.from, to: spec.to, label: spec.label, v: 1, link: link };
    const names: string[] = [];
    const texts: string[] = [];
    const stats: WeekStats = { days: [] };
    if (spec.kind !== 'library') {
      for (let date = spec.from; date <= spec.to && date <= this.today; date = nextDay(date)) {
        await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 1); });
        this.check();
        const rows = SegmentStore.loadTranscripts(this.ctx, date, true);
        if (spec.kind === 'transcript') {
          names.push('transcript/' + date + '.md');
          texts.push(transcriptMarkdown(rows, date, this.now));
          continue;
        }
        const events = MemoryStore.loadDay(this.ctx, date, true).events;
        const doc = dailyDoc({ date: date, events: events, rows: rows, items: this.items.get(date) ?? [],
          cards: this.cards.get(date) ?? [], stars: this.stars, review: Diary.load(this.ctx, date, true) },
          this.enabled.places, this.now);
        names.push('days/' + date + '.json', 'days/' + date + '.md');
        texts.push(JSON.stringify(doc), dailyMarkdown(doc));
        const start = new Date(date + 'T00:00:00').getTime();
        stats.days.push(await this.stats(date, events.map(e => eventRange(e, rows, start)), minimum));
      }
    }
    names.push('manifest.json');
    texts.push(JSON.stringify(manifest));
    if (spec.kind === 'digest') {
      names.push('stats.json');
      texts.push(JSON.stringify(stats));
    } else if (spec.kind === 'library') {
      names.push('todos.md', 'topics.md', 'weekly.md');
      this.library(spec, texts);
    }
    this.check();
    const data = new Uint8Array(await documentZip(names, texts));
    try {
      this.check();
      return data;
    } catch (e) {
      data.fill(0);
      throw e as Error;
    }
  }
}
