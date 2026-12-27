export const MINUTE_MS = 60000;

export interface LinkRange {
  span: string;
  since: string;
}

export interface LinkShares {
  transcript: boolean;
  places: boolean;
  sleep: boolean;
  screen: boolean;
}

export interface LinkSelection {
  requested: LinkShares;
  available: LinkShares;
  range: LinkRange;
}

export interface LinkScope {
  enabled: LinkShares;
  closed: string[];
  disabled: string[];
}

export interface Opening {
  since: number;
  until: number;
  latest: number;
  link: string;
}

export interface PackSpec {
  kind: string;
  from: string;
  to: string;
  label: string;
}

export interface PackInfo extends PackSpec {
  id: string;
  bytes: number;
}

export interface LinkDay {
  day: string;
  digest: number;
  transcript: number;
}

export interface LinkSize {
  digest: number;
  transcript: number;
}

export function defaultRange(): LinkRange { return { span: 'quarter', since: '' }; }
export function defaultShares(): LinkShares { return { transcript: false, places: true, sleep: true, screen: true }; }

export function validLink(id: string): boolean {
  return typeof id === 'string' && /^[a-z2-7]{26}$/.test(id);
}

export function validPack(id: string): boolean {
  return typeof id === 'string' && /^[a-f0-9]{32}$/.test(id);
}

export function validJob(id: string): boolean {
  return typeof id === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(id);
}

export function validDay(day: string): boolean {
  if (typeof day !== 'string' || !/^(?:19|20|21)[0-9]{2}-[0-9]{2}-[0-9]{2}$/.test(day)) return false;
  const ms = Date.parse(day + 'T00:00:00Z');
  return Number.isFinite(ms) && new Date(ms).toISOString().substring(0, 10) === day;
}

export function linkDay(at: number): string {
  const date = new Date(at);
  return date.getFullYear() + '-' + String(date.getMonth() + 1).padStart(2, '0') + '-' +
    String(date.getDate()).padStart(2, '0');
}

export function nextDay(day: string, n: number = 1): string {
  const at = Date.parse(day + 'T00:00:00Z');
  return new Date(at + n * 86400000).toISOString().slice(0, 10);
}

function monday(day: string): string {
  return nextDay(day, -((new Date(day + 'T00:00:00Z').getUTCDay() + 6) % 7));
}

export function validRange(value: LinkRange): boolean {
  return !!value && (value.span === 'since' ? validDay(value.since) :
    (['month', 'quarter', 'half', 'all'].includes(value.span) && value.since === ''));
}

export function validShares(value: LinkShares): boolean {
  return !!value && typeof value.transcript === 'boolean' && typeof value.places === 'boolean' &&
    typeof value.screen === 'boolean' && typeof value.sleep === 'boolean';
}

export function scopeOf(selection: LinkSelection): LinkScope {
  const requested = selection.requested;
  const possible = selection.available;
  if (!validShares(requested) || !validShares(possible) || !validRange(selection.range)) throw new Error('link_scope');
  const closed: string[] = [];
  const disabled: string[] = [];
  const permit = (name: string, on: boolean, available: boolean): boolean => {
    if (!on) closed.push(name);
    else if (!available) disabled.push(name);
    return on && available;
  };
  // v1 wire labels are independent of the app's display language.
  const enabled: LinkShares = {
    transcript: permit('原话', requested.transcript, possible.transcript),
    places: permit('位置足迹', requested.places, possible.places),
    sleep: permit('睡眠', requested.sleep, possible.sleep),
    screen: permit('屏幕时间', requested.screen, possible.screen)
  };
  return { enabled: enabled, closed: closed, disabled: disabled };
}

export function startOf(range: LinkRange, today: string, earliest: string): string {
  if (!validRange(range) || !validDay(today)) throw new Error('link_scope');
  const first = earliest && validDay(earliest) && earliest <= today ? monday(earliest) : '';
  const weeks = range.span === 'month' ? 5 : range.span === 'half' ? 27 : 14;
  let asked = nextDay(monday(today), -7 * (weeks - 1));
  if (range.span === 'since') asked = range.since <= today ? range.since : today;
  if (range.span === 'all' && first) asked = first;
  return first > asked ? first : asked;
}

export function weekLabel(sunday: string): string {
  const thursday = nextDay(sunday, -3);
  const week = Math.ceil(Number(thursday.slice(8)) / 7);
  return thursday.slice(0, 4) + '年' + Number(thursday.slice(5, 7)) + '月第' + week + '周';
}

export function packSpecs(today: string, selection: LinkSelection, recorded: string[]): PackSpec[] {
  const scope = scopeOf(selection);
  const days = recorded.filter((s: string): boolean => validDay(s) && s <= today).sort();
  const first = startOf(selection.range, today, days[0] ?? '');
  const present = new Set<string>();
  for (const date of days) present.add(monday(date));
  const current = monday(today);
  const result: PackSpec[] = [];
  for (let week = current, i = 0; nextDay(week, 6) >= first; week = nextDay(week, -7), i++) {
    if (i >= 14 && !present.has(week)) continue;
    const sunday = nextDay(week, 6);
    result.push({ kind: 'digest', from: week < first ? first : week, to: sunday, label: weekLabel(sunday) });
  }
  const count = result.length;
  result.push({ kind: 'library', from: first, to: nextDay(current, 6), label: '专题、每周回顾与待办' });
  if (scope.enabled.transcript) {
    for (let i = 0; i < count; i++) {
      const row = result[i];
      result.push({ kind: 'transcript', from: row.from, to: row.to, label: row.label });
    }
  }
  return result;
}

export function measureLink(days: LinkDay[], range: LinkRange, today: string): LinkSize {
  const from = startOf(range, today, '');
  let digest = 0;
  let transcript = 0;
  for (const row of days) {
    if ((range.span === 'all' || row.day >= from) && row.day <= today) {
      digest += row.digest;
      transcript += row.transcript;
    }
  }
  return { digest: digest, transcript: transcript };
}

export function opening(now: number, id: string = '', previous?: Opening): Opening {
  if (id && !validLink(id)) throw new Error('link_invalid');
  if (previous && within(previous, now)) {
    return { since: previous.since, until: previous.until, latest: previous.latest, link: id };
  }
  return { since: now, until: now + 30 * MINUTE_MS, latest: now + 120 * MINUTE_MS, link: id };
}

export function within(gate: Opening, now: number): boolean {
  return Number.isSafeInteger(gate.since) && Number.isSafeInteger(gate.until) && Number.isSafeInteger(gate.latest) &&
    gate.since > 0 && now >= gate.since && now < gate.until && gate.until <= gate.latest &&
    gate.latest - gate.since <= 120 * MINUTE_MS && (gate.link === '' || validLink(gate.link));
}

export function renew(gate: Opening, now: number): boolean {
  if (!within(gate, now)) return false;
  const until = Math.min(gate.latest, now + 30 * MINUTE_MS);
  if (until <= gate.until) return false;
  gate.until = until;
  return true;
}
