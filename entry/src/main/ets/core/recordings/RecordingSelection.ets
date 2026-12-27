import { TranscriptRow } from '../SegmentStore';
import { UiLanguage } from '../../i18n/UiLanguage';

export interface RecordingRange {
  from: number;
  to: number;
  wholeDays: boolean;
}

export interface RecordingOptions {
  withText: boolean;
  skipMedia: boolean;
  withNight: boolean;
}

export interface PackSource {
  id: string;
  day: string;
  at: number;
  duration: number;
  size: number;
  source: string;
  label: string;
  text: string;
  excluded: boolean;
  night: boolean;
}

export interface RecordingEstimate {
  days: number;
  segments: number;
  nights: number;
  bytes: number;
  millis: number;
}

export interface PackPreset {
  title: string;
  range: RecordingRange;
}

export interface RecordingEntries {
  names: string[];
  contents: string[];
}

export function packDay(at: number): string {
  const d = new Date(at);
  return String(d.getFullYear()) + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate());
}

function two(value: number): string {
  return String(value).padStart(2, '0');
}

export function packClock(at: number, sep: string = ':'): string {
  const d = new Date(at);
  return two(d.getHours()) + sep + two(d.getMinutes());
}

export function dayTime(day: string, minutes: number = 0): number {
  const parts = day.split('-');
  return new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]), 0, minutes).getTime();
}

// Keep the original local dates across DST transitions. The range includes both endpoints.
export function packPresets(days: string[], now: number): PackPreset[] {
  if (!days.length) return [];
  const today = dayTime(packDay(now));
  const yesterday = dayTime(packDay(now), -1440);
  const end = dayTime(packDay(now), 1440) - 1;
  const result: PackPreset[] = [];
  if (days.includes(packDay(today))) {
    result.push({ title: UiLanguage.text($r('app.string.ui_today')), range: { from: today, to: end, wholeDays: true } });
  }
  if (days.includes(packDay(yesterday))) {
    result.push({ title: UiLanguage.text($r('app.string.ui_yesterday')), range: { from: yesterday, to: today - 1, wholeDays: true } });
  }
  if (days.length > 1 && days.some((day: string) => day >= packDay(dayTime(packDay(today), -2880)))) {
    result.push({ title: UiLanguage.text($r('app.string.ui_rp_recent')), range: { from: dayTime(packDay(now), -2880), to: end, wholeDays: true } });
  }
  if (days.length > 3 || !result.length) {
    result.push({ title: UiLanguage.text($r('app.string.ui_rp_all'), [String(days.length)]),
      range: { from: dayTime(days[0]), to: end, wholeDays: true } });
  }
  return result;
}

export function packFileName(range: RecordingRange): string {
  const start = packDay(range.from);
  const same = start === packDay(range.to);
  let dates = start;
  if (range.wholeDays) {
    if (!same) dates += ' ' + UiLanguage.text($r('app.string.ui_rp_until')) + ' ' + packDay(range.to);
  } else {
    dates += ' ' + packClock(range.from, '.') + ' ' + UiLanguage.text($r('app.string.ui_rp_until')) + ' ' +
      (same ? '' : packDay(range.to) + ' ') + packClock(range.to, '.');
  }
  return UiLanguage.text($r('app.string.ui_rp_archive')) + ' ' + dates + '.zip';
}

export function clipName(title: string, lines: TranscriptRow[]): string {
  const first = lines.find((line: TranscriptRow): boolean => !!line.text.trim());
  const input = title.trim() || first?.text.trim() || '';
  const value = input.replace(/[\/\\:*?"<>|\x00-\x1f\x7f]/g, '').replace(/[\s，。！？、；：,.!?;]+$/, '')
    .replace(/\s+/g, ' ').trim();
  return Array.from(value).slice(0, title.trim() ? 16 : 12).join('').trim() || UiLanguage.text($r('app.string.ui_rp_raw'));
}

export function clipWords(lines: TranscriptRow[]): string {
  const words: string[] = [];
  for (const line of lines) {
    if (line.text.trim()) words.push((line.spkName || line.spkTag || UiLanguage.text($r('app.string.ui_rp_unknown'))) + '：' + line.text.trim());
  }
  return words.join('\n') || '（' + UiLanguage.text($r('app.string.ui_rp_raw')) + '）';
}

export function selectRecordings(rows: PackSource[], range: RecordingRange, options: RecordingOptions): PackSource[] {
  if (range.to < range.from) throw new Error('range');
  return rows.filter((r: PackSource): boolean => r.at >= range.from && r.at <= range.to &&
    (r.night ? options.withNight : !(options.skipMedia && r.excluded)))
    .sort((a: PackSource, b: PackSource): number => a.at - b.at || a.id.localeCompare(b.id));
}

export function estimateRecordings(rows: PackSource[], range: RecordingRange, options: RecordingOptions): RecordingEstimate {
  const days = new Set<string>();
  const result: RecordingEstimate = { days: 0, segments: 0, nights: 0, bytes: 0, millis: 0 };
  for (const r of rows) {
    if (r.at < range.from || r.at > range.to) continue;
    if (r.night) {
      result.nights++;
      if (!options.withNight) continue;
    } else {
      if (r.excluded && options.skipMedia) continue;
      result.segments++;
    }
    days.add(r.day);
    result.bytes += r.size;
    result.millis += r.duration;
  }
  result.days = days.size;
  return result;
}

export function packEntries(rows: PackSource[], withText: boolean): RecordingEntries {
  const used = new Set<string>();
  const result: RecordingEntries = { names: [], contents: [] };
  const table: string[] = [];
  for (const row of rows) {
    const time = packClock(row.at, '.') + (row.night ? '.' + two(new Date(row.at).getSeconds()) : '');
    const prefix = row.night ? UiLanguage.text($r('app.string.ui_rp_sleep')) + '/' : '';
    const stem = prefix + row.day + '/' + row.day + ' ' + time + ' ' + row.label;
    let name = stem;
    let count = 2;
    while (used.has(name.toLowerCase())) name = stem + ' ' + String(count++);
    used.add(name.toLowerCase());
    result.names.push(name + '.wav');
    result.contents.push(row.source);
    if (withText && !row.night) {
      result.names.push(name + '.txt');
      result.contents.push(row.text);
      const duration = UiLanguage.text($r('app.string.ui_rp_duration'), [String(Math.floor(row.duration / 60000)), String(Math.floor(row.duration / 1000) % 60)]);
      table.push([row.day + ' ' + packClock(row.at), duration, name + '.wav', row.text.replace(/[\r\n\t]+/g, ' ')].join('\t'));
    }
  }
  if (table.length) {
    result.names.push(UiLanguage.text($r('app.string.ui_imp_origin')) + '.txt');
    result.contents.push(table.join('\n') + '\n');
  }
  return result;
}
