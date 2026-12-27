import { fileIo } from '@kit.CoreFileKit';
import { ScreenBounds, screenShard } from '../backup/ScreenHistory';
import { RecordStream } from '../backup/RecordStream';
import { PlaybackSpan } from '../PlaybackStore';
import { AppMinutes, AppSession, CoverageGap, ScreenEvent, UsageRow, usageAverage, usageByApp,
  usageMillis, usageMinutes, usageSessions, usageTimeline } from './ScreenRules';

const DAY = 86400000;

export function usageDate(time: number, offset: number = 0, hour: number = 0): number {
  const date = new Date(time);
  return new Date(date.getFullYear(), date.getMonth(), date.getDate() + offset, hour).getTime();
}

export function usageDayLabel(time: number): string {
  const d = new Date(time);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

interface AppName {
  pkg: string;
  name: string;
}

export interface ScreenReport {
  from: number;
  until: number;
  minutes: number;
  average: number;
  previous: number;
  bars: number[];
  apps: AppMinutes[];
  timeline: UsageRow[];
  playback: PlaybackSpan[];
  gaps: boolean;
}

export function emptyReport(): ScreenReport {
  return { from: 0, until: 0, minutes: 0, average: -1, previous: -1, bars: [],
    apps: [], timeline: [], playback: [], gaps: false };
}

function clean(value: string): string {
  return Array.from(value.replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').trim()).slice(0, 40).join('');
}

function weekStart(at: number): number {
  return usageDate(at, -((new Date(at).getDay() + 6) % 7));
}

// A page-owned reader. It never polls the system or hands the imported history to a model.
export class ScreenArchive {
  private dir: string;
  private root: string;
  private names = new Map<string, string>();
  private gaps: CoverageGap[] = [];
  private buckets = new Map<string, ScreenEvent[]>();
  private legacy: ScreenEvent[] = [];
  private through: number = 0;
  first: number = 0;
  last: number = 0;

  constructor(files: string) {
    this.root = files;
    this.dir = files + '/screen-time/';
  }

  static available(files: string): boolean {
    const dir = files + '/screen-time/';
    try {
      return fileIo.accessSync(dir + 'bounds.json') || (fileIo.accessSync(dir + 'events.jsonl') &&
        fileIo.statSync(dir + 'events.jsonl').size > 0);
    } catch (_) { return false; }
  }

  async open(): Promise<void> {
    if (!ScreenArchive.available(this.root)) return;
    await RecordStream.visit<AppName>(this.dir + 'apps.jsonl', (row: AppName) => {
      this.names.set(row.pkg, clean(row.name));
    });
    await RecordStream.visit<CoverageGap>(this.dir + 'gaps.jsonl', (row: CoverageGap) => {
      if (row.untilAt > row.fromAt) this.gaps.push(row);
    });
    const path = this.dir + 'bounds.json';
    if (fileIo.accessSync(path)) {
      const bounds = JSON.parse(fileIo.readTextSync(path)) as ScreenBounds;
      if (!(Number.isSafeInteger(bounds.first) && bounds.first > 0 && Number.isSafeInteger(bounds.last) &&
        bounds.last >= bounds.first && Number.isSafeInteger(bounds.through) && bounds.through >= bounds.last &&
        bounds.through - bounds.last <= DAY)) throw new Error('invalid_screen_history');
      this.first = usageDate(bounds.first);
      this.last = usageDate(bounds.last);
      this.through = bounds.through;
    } else {
      await RecordStream.visit<ScreenEvent>(this.dir + 'events.jsonl', (row: ScreenEvent) => {
        if (!this.first || row.at < this.first) this.first = usageDate(row.at);
        if (row.at > this.through) this.through = row.at;
        this.legacy.push(row);
      });
      this.last = this.through ? usageDate(this.through) : 0;
    }
  }

  private async bucket(key: string): Promise<ScreenEvent[]> {
    const cached = this.buckets.get(key);
    if (cached) return cached;
    const rows: ScreenEvent[] = [];
    await RecordStream.visit<ScreenEvent>(this.dir + 'events/' + key, (row: ScreenEvent) => {
      if (screenShard(row.at) !== key) throw new Error('invalid_screen_date');
      rows.push(row);
    });
    if (this.buckets.size >= 5) {
      const oldest = Array.from(this.buckets.keys())[0];
      this.buckets.delete(oldest);
    }
    this.buckets.set(key, rows);
    return rows;
  }

  async sessions(from: number, until: number): Promise<AppSession[]> {
    if (!this.first || until <= this.first || from > this.through) return [];
    const start = from - DAY;
    const events: ScreenEvent[] = [];
    if (this.legacy.length) {
      for (const row of this.legacy) {
        if (row.at >= start && row.at < until) events.push(row);
      }
    } else {
      for (let at = Math.floor(start / DAY) * DAY; at < until; at += DAY) {
        const bucket = await this.bucket(screenShard(at));
        for (const row of bucket) {
          if (row.at >= start && row.at < until) events.push(row);
        }
      }
    }
    return usageSessions(events, this.gaps, from, until, this.through);
  }

  async appsInHour(day: number, hour: number): Promise<AppMinutes[]> {
    const from = usageDate(day, 0, hour);
    const end = usageDate(day, 0, hour + 1);
    return usageByApp(await this.sessions(usageDate(day), usageDate(day, 1)), this.names, from, end);
  }

  private async playback(from: number, until: number): Promise<PlaybackSpan[]> {
    const result: PlaybackSpan[] = [];
    for (let d = usageDate(from, -1); d < until; d = usageDate(d, 1)) {
      const path = this.root + '/playback/' + usageDayLabel(d) + '.jsonl';
      await RecordStream.visit<PlaybackSpan>(path, (row: PlaybackSpan) => {
        if (row.start < until && row.end > from && row.end > row.start) result.push(row);
      });
    }
    return result.sort((a: PlaybackSpan, b: PlaybackSpan) => b.start - a.start);
  }

  async report(at: number, weekly: boolean): Promise<ScreenReport> {
    const from = weekly ? weekStart(at) : usageDate(at);
    const until = usageDate(from, weekly ? 7 : 1);
    const report = emptyReport();
    report.from = from;
    report.until = until;
    const previous: number[] = [];
    for (let d = -7; d < 0; ++d) {
      const start = usageDate(from, d);
      const stop = usageDate(from, d + 1);
      const history = await this.sessions(start, stop);
      previous.push(usageMinutes(usageMillis(history, start, stop)));
    }
    report.previous = usageAverage(previous);
    const rows = await this.sessions(from, until);
    for (let i = 0; i < (weekly ? 7 : 24); ++i) {
      const begin = weekly ? usageDate(from, i) : usageDate(from, 0, i);
      const end = weekly ? usageDate(from, i + 1) : usageDate(from, 0, i + 1);
      const minutes = usageMinutes(usageMillis(rows, begin, end));
      report.bars.push(weekly ? minutes : Math.min(60, minutes));
    }
    report.minutes = usageMinutes(usageMillis(rows, from, until));
    report.average = weekly ? usageAverage(report.bars) : report.minutes;
    report.apps = usageByApp(rows, this.names, from, until);
    report.timeline = weekly ? [] : usageTimeline(rows, this.names);
    report.playback = weekly ? [] : await this.playback(from, until);
    report.gaps = this.gaps.some((gap: CoverageGap) => gap.fromAt < until && gap.untilAt > from);
    return report;
  }
}
