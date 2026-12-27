// Android ScreenTimeRules & ScreenTimeView. All intervals are [from, until).
export interface ScreenEvent {
  id: number;
  at: number;
  pkg: string;
  cls: string;
  type: number;
}

export interface CoverageGap {
  code: string;
  fromAt: number;
  untilAt: number;
}

export interface AppSession {
  pkg: string;
  from: number;
  until: number;
}

export interface AppMinutes {
  pkg: string;
  name: string;
  minutes: number;
}

export interface UsageRow extends AppMinutes {
  from: number;
  until: number;
}

const MERGE_MS = 5000;
const JOIN_MS = 120000;
const MINUTE = 60000;
const BLOCKING = new Set<string>(['pull_failed', 'disabled', 'privacy_deleted']);
// Home handlers are resolved dynamically on Android. A backup only provides
// package names, so exclude known launchers and leave unknown apps visible.
const EXCLUDED = new Set<string>([
  'com.android.systemui', 'com.miui.home', 'com.android.launcher3', 'com.android.launcher',
  'com.huawei.android.launcher', 'com.huawei.android.launcher.drawer', 'com.hihonor.android.launcher',
  'com.sec.android.app.launcher', 'com.oppo.launcher', 'com.bbk.launcher', 'com.google.android.apps.nexuslauncher'
]);

function matches(a: ScreenEvent | undefined, b: ScreenEvent): boolean {
  return a !== undefined && a.pkg === b.pkg && a.cls === b.cls;
}

function excludeGaps(rows: AppSession[], gaps: CoverageGap[]): AppSession[] {
  const cuts = gaps.filter((gap: CoverageGap) => BLOCKING.has(gap.code) && gap.untilAt > gap.fromAt)
    .sort((a: CoverageGap, b: CoverageGap) => a.fromAt - b.fromAt);
  if (!cuts.length) return rows;
  const result: AppSession[] = [];
  let first = 0;
  for (const row of rows) {
    let start = row.from;
    while (first < cuts.length && cuts[first].untilAt <= start) first++;
    for (let i = first; i < cuts.length && start < row.until && cuts[i].fromAt < row.until; i++) {
      const gap = cuts[i];
      if (gap.untilAt <= start) continue;
      if (start < gap.fromAt) result.push({ pkg: row.pkg, from: start, until: gap.fromAt });
      start = gap.untilAt;
    }
    if (start < row.until) result.push({ pkg: row.pkg, from: start, until: row.until });
  }
  return result;
}

export function usageSessions(events: ScreenEvent[], gaps: CoverageGap[], from: number, until: number,
  covered: number): AppSession[] {
  const visible: AppSession[] = [];
  let foreground: ScreenEvent | undefined = undefined;
  let lit = true;
  let locked = false;
  let active = -1;
  let mayJoin = false;
  const start = (at: number): void => {
    if (foreground && active < 0) active = at;
  };
  const end = (at: number, allowNext: boolean = false): void => {
    if (active < 0 || !foreground) return;
    const left = Math.max(active, from);
    const right = Math.min(at, until);
    const pkg = foreground.pkg;
    active = -1;
    if (left >= right || !pkg || EXCLUDED.has(pkg)) return;
    const last = visible[visible.length - 1];
    if (mayJoin && last && last.pkg === pkg && left - last.until <= MERGE_MS) last.until = right;
    else visible.push({ pkg: pkg, from: left, until: right });
    mayJoin = allowNext;
  };

  for (const event of events.slice().sort((a: ScreenEvent, b: ScreenEvent) => a.at - b.at || a.id - b.id)) {
    if (event.at >= until) break;
    // 只有应用事件要求包名。无包名的熄屏、锁屏和开关机仍会截断当前应用。
    if ((event.type === 1 || event.type === 2 || event.type === 23) && !event.pkg?.trim()) continue;
    switch (event.type) {
      case 1: // resumed
        locked = false;
        if (!matches(foreground, event)) end(event.at, true);
        foreground = event;
        if (lit) start(event.at);
        break;
      case 2: // paused
      case 23: // stopped
        if (matches(foreground, event)) {
          end(event.at, true);
          foreground = undefined;
        }
        break;
      case 16:
        end(event.at);
        lit = false;
        break;
      case 17:
        end(event.at);
        locked = true;
        break;
      case 26:
      case 27:
        end(event.at);
        foreground = undefined;
        lit = true;
        locked = false;
        break;
      case 15:
        lit = true;
        if (!locked) start(event.at);
        break;
      case 18:
        locked = false;
        start(event.at);
        break;
    }
  }
  end(Math.min(until, covered));
  return excludeGaps(visible, gaps);
}

export function usageMillis(sessions: AppSession[], from: number, until: number): number {
  let used = 0;
  for (const s of sessions) used += Math.max(0, Math.min(until, s.until) - Math.max(from, s.from));
  return used;
}

export function usageMinutes(ms: number): number {
  return Math.floor((ms + 30000) / MINUTE);
}

export function usageAverage(days: number[]): number {
  const data = days.filter((n: number) => n > 0);
  return data.length ? Math.round(data.reduce((sum: number, n: number) => sum + n, 0) / data.length) : -1;
}

export function usageByApp(rows: AppSession[], names: Map<string, string>, from: number, until: number): AppMinutes[] {
  const byApp = new Map<string, number>();
  for (const row of rows) {
    const length = Math.min(until, row.until) - Math.max(from, row.from);
    if (length > 0) byApp.set(row.pkg, (byApp.get(row.pkg) || 0) + length);
  }
  const totals: AppMinutes[] = [];
  byApp.forEach((value: number, pkg: string) => {
    const minutes = usageMinutes(value);
    if (minutes) totals.push({ pkg: pkg, name: names.get(pkg) || pkg, minutes: minutes });
  });
  return totals.sort((a: AppMinutes, b: AppMinutes) =>
    b.minutes - a.minutes || (a.pkg < b.pkg ? -1 : a.pkg > b.pkg ? 1 : 0));
}

export function usageTimeline(sessions: AppSession[], names: Map<string, string>): UsageRow[] {
  const result: UsageRow[] = [];
  let used = 0;
  for (const s of sessions) {
    const last = result[result.length - 1];
    if (last && last.pkg === s.pkg && s.from - last.until <= JOIN_MS) {
      used += s.until - s.from;
      last.until = Math.max(last.until, s.until);
      last.minutes = usageMinutes(used);
    } else {
      used = s.until - s.from;
      result.push({ pkg: s.pkg, name: names.get(s.pkg) || s.pkg, minutes: usageMinutes(used),
        from: s.from, until: s.until });
    }
  }
  return result.filter((row: UsageRow) => row.until - row.from >= MINUTE && row.minutes > 0).reverse();
}
