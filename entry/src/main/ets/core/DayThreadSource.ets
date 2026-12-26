/**
 * 每日记录的「今天概览 / 一天的线索」，对齐原版 DayThreads.build / markdown。
 * 段落顺序：地点停留 → 事件 → 录音空白；按时间排序。位置/手机两栏遵循推送订阅开关，
 * 手机应用统计鸿蒙侧尚未接入，开启时只如实显示 0 分、不编造应用记录。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { DigestEvent } from './Digest';
import { SegSpan, SegmentStore, TranscriptRow } from './SegmentStore';
import { LocDay, LocationStore, Stay, TimeSpan } from './LocationStore';

const MIN: number = 60000;
const GAP_MIN_MS: number = 30 * MIN;

const PLACE: number = 0;
const EVENT: number = 1;
const APP: number = 2;
const PLAYBACK: number = 3;
const GAP: number = 4;
const ZONE: number = 5;

interface ThreadRow {
  kind: number;
  start: number;
  end: number;
  text: string;
  hourly: boolean;
}

interface ThreadSub {
  footprint?: boolean;
  screenTime?: boolean;
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function clock(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

function dayBounds(day: string): number[] {
  const y: number = Number.parseInt(day.substring(0, 4), 10);
  const m: number = Number.parseInt(day.substring(5, 7), 10);
  const d: number = Number.parseInt(day.substring(8, 10), 10);
  const a: number = new Date(y, m - 1, d, 0, 0, 0, 0).getTime();
  const b: number = new Date(y, m - 1, d + 1, 0, 0, 0, 0).getTime();
  return [a, b];
}

function duration(ms: number): string {
  const m: number = Math.max(0, Math.floor(ms / MIN));
  if (m >= 60) {
    const h: number = Math.floor(m / 60);
    const rm: number = m % 60;
    return rm > 0 ? `${h} 小时 ${rm} 分` : `${h} 小时`;
  }
  return `${m} 分`;
}

function placeName(s: Stay): string {
  if (s.name !== undefined && s.name !== '') {
    return s.name;
  }
  return '未知地点';
}

function stayAt(stays: Stay[], at: number): Stay | undefined {
  for (let i = 0; i < stays.length; i++) {
    if (at >= stays[i].start && at <= stays[i].end) {
      return stays[i];
    }
  }
  return undefined;
}

function stayEndingBy(stays: Stay[], at: number): Stay | undefined {
  let best: Stay | undefined = undefined;
  for (let i = 0; i < stays.length; i++) {
    if (stays[i].end <= at && (best === undefined || stays[i].end > best.end)) {
      best = stays[i];
    }
  }
  return best;
}

function stayStartingFrom(stays: Stay[], at: number): Stay | undefined {
  let best: Stay | undefined = undefined;
  for (let i = 0; i < stays.length; i++) {
    if (stays[i].start >= at && (best === undefined || stays[i].start < best.start)) {
      best = stays[i];
    }
  }
  return best;
}

export class DayThreadSource {
  private static loadSub(ctx: common.Context): ThreadSub {
    const path: string = `${ctx.filesDir}/push_sub.json`;
    let fd: number = -1;
    try {
      if (!fileIo.accessSync(path)) {
        return { footprint: false, screenTime: false };
      }
      fd = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY).fd;
      const st = fileIo.statSync(path);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      const n: number = fileIo.readSync(fd, buf);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf.slice(0, n)));
      const sub: ThreadSub = JSON.parse(text) as ThreadSub;
      return {
        footprint: sub.footprint === true,
        screenTime: sub.screenTime === true,
      };
    } catch (e) {
      return { footprint: false, screenTime: false };
    } finally {
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd);
        } catch (e) {
        }
      }
    }
  }

  static build(ctx: common.Context, day: string, events: DigestEvent[], rows: TranscriptRow[],
    eventNos: number[]): string {
    const bounds: number[] = dayBounds(day);
    const start: number = bounds[0];
    const end: number = bounds[1];
    const sub: ThreadSub = DayThreadSource.loadSub(ctx);
    const showLocation: boolean = sub.footprint === true;
    const showScreen: boolean = sub.screenTime === true;
    const out: ThreadRow[] = [];
    const posRanges: number[][] = [];
    const gapRanges: number[][] = [];
    const add = (kind: number, a: number, b: number, text: string): void => {
      if (a < end && (b > start || (a === b && a >= start))) {
        out.push({
          kind: kind, start: Math.max(start, a), end: Math.min(end, b),
          text: text.replace(/\n/g, ' '), hourly: false,
        });
      }
    };
    const addPlace = (a: number, b: number, text: string): void => {
      const ca: number = Math.max(start, a);
      const cb: number = Math.min(end, b);
      if (cb > ca) {
        posRanges.push([ca, cb]);
        add(PLACE, ca, cb, text);
      }
    };
    const addGapRange = (a: number, b: number): void => {
      const ca: number = Math.max(start, a);
      const cb: number = Math.min(end, b);
      if (cb > ca) {
        gapRanges.push([ca, cb]);
      }
    };

    // 位置按足迹时间轴渲染：停留 → 📍 地点，真实移动 → 📍 A → B（路上），
    // 定位空档（spans 的 no_record/gap）→ 没有录音，不再把空档误画成路上。
    let stays: Stay[] = [];
    let outsideMs: number = 0;
    if (showLocation) {
      const d: LocDay = LocationStore.loadDay(ctx, day);
      outsideMs = d.outMs;
      for (let i = 0; i < d.stays.length; i++) {
        const s: Stay = d.stays[i];
        const a: number = Math.max(start, s.start);
        const b: number = Math.min(end, s.end);
        if (b > a) {
          stays.push({
            start: a, end: b, lat: s.lat, lng: s.lng, name: s.name, home: s.home, manual: s.manual,
          });
        }
      }
      stays.sort((a: Stay, b: Stay): number => a.start - b.start);
      const locSpans: TimeSpan[] = LocationStore.timeline(day, d, Date.now());
      for (let i = 0; i < locSpans.length; i++) {
        const sp: TimeSpan = locSpans[i];
        if (sp.end <= start || sp.start >= end) {
          continue;
        }
        if (sp.kind === 'stay') {
          const s: Stay | undefined = stayAt(d.stays, (sp.start + sp.end) / 2);
          if (s) {
            addPlace(sp.start, sp.end, `📍 ${placeName(s)}`);
          }
        } else if (sp.kind === 'gap') {
          addGapRange(sp.start, sp.end);
        } else if (sp.kind === 'move') {
          const prev: Stay | undefined = stayEndingBy(stays, sp.start);
          const next: Stay | undefined = stayStartingFrom(stays, sp.end);
          if (prev && next) {
            addPlace(sp.start, sp.end, `📍 ${placeName(prev)} → ${placeName(next)}（路上）`);
          }
        }
      }
    }

    // 事件（含地点与通话图标）；按结束时间倒挂的异常数据按起点收口
    let visibleEvents: number = 0;
    for (let i = 0; i < events.length; i++) {
      const e: DigestEvent = events[i];
      let es: number = e.startMs !== undefined && e.startMs > 0 ? e.startMs : 0;
      if (es <= 0 && e.from > 0 && e.from <= rows.length) {
        es = rows[e.from - 1].startMs;
      }
      let ee: number = e.endMs !== undefined && e.endMs > 0 ? e.endMs : 0;
      if (ee <= 0 && e.to > 0 && e.to <= rows.length) {
        const r: TranscriptRow = rows[e.to - 1];
        ee = r.startMs + (r.durMs > 0 ? r.durMs : 0);
      }
      if (ee < es) {
        ee = es;
      }
      if (!(es < end && (ee > start || (es === ee && es >= start)))) {
        continue;
      }
      visibleEvents++;
      let place: string = '';
      let bestOverlap: number = 0;
      if (showLocation) {
        for (let k = 0; k < stays.length; k++) {
          const ov: number = Math.min(stays[k].end, ee) - Math.max(stays[k].start, es);
          if (ov > bestOverlap) {
            bestOverlap = ov;
            place = placeName(stays[k]);
          }
        }
      }
      const call: boolean = e.scene === '通话' || e.scene === '电话' || e.scene === '通话中';
      const icon: string = call ? '📞' : '💬';
      const title: string = (e.title !== undefined ? e.title : '').replace(/\n/g, ' ');
      const eno: number = i < eventNos.length ? eventNos[i] : 0;
      let text: string = `${icon} ${title}（E${eno}）`;
      if (place !== '') {
        text += ` · ${place}`;
      }
      add(EVENT, es, ee, text);
    }

    // 录音空白：段覆盖取并集，缺失 ≥30 分钟才列
    const spans: SegSpan[] = SegmentStore.spansOfDay(ctx, day);
    const missing: number[][] = [];
    let cursor: number = start;
    for (let i = 0; i < spans.length; i++) {
      const a: number = spans[i].startMs;
      const b: number = spans[i].endMs;
      if (b <= start || a >= end) {
        continue;
      }
      if (a > cursor) {
        missing.push([cursor, Math.min(end, a)]);
      }
      cursor = Math.max(cursor, Math.min(end, b));
      if (cursor >= end) {
        break;
      }
    }
    if (cursor < end) {
      missing.push([cursor, end]);
    }
    for (let i = 0; i < missing.length; i++) {
      const a: number = missing[i][0];
      const b: number = missing[i][1];
      if (b - a >= GAP_MIN_MS) {
        addGapRange(a, b);
      }
    }

    // 位置 no_record 与录音空白先并集去重，再扣掉所有位置行（停留/路上），
    // 保证“没有录音”行不重复叠加、不与位置行重叠，也不再出现 00:00–00:00 的零长度行。
    gapRanges.sort((a: number[], b: number[]): number => a[0] - b[0]);
    const mergedGaps: number[][] = [];
    for (let i = 0; i < gapRanges.length; i++) {
      const g: number[] = gapRanges[i];
      if (g[1] <= g[0]) {
        continue;
      }
      if (mergedGaps.length === 0 || g[0] > mergedGaps[mergedGaps.length - 1][1]) {
        mergedGaps.push([g[0], g[1]]);
      } else if (g[1] > mergedGaps[mergedGaps.length - 1][1]) {
        mergedGaps[mergedGaps.length - 1][1] = g[1];
      }
    }
    let carved: number[][] = mergedGaps;
    for (let i = 0; i < posRanges.length; i++) {
      const p: number[] = posRanges[i];
      const next: number[][] = [];
      for (let k = 0; k < carved.length; k++) {
        const g: number[] = carved[k];
        if (p[1] <= g[0] || p[0] >= g[1]) {
          next.push(g);
        } else {
          if (p[0] > g[0]) {
            next.push([g[0], p[0]]);
          }
          if (p[1] < g[1]) {
            next.push([p[1], g[1]]);
          }
        }
      }
      carved = next;
    }
    for (let i = 0; i < carved.length; i++) {
      const a: number = carved[i][0];
      const b: number = carved[i][1];
      if (b <= a) {
        continue;
      }
      // 满日空档时钟同为 00:00–00:00，视为零长度冗余行不输出
      if (clock(a) === clock(b)) {
        continue;
      }
      add(GAP, a, b, '没有录音');
    }

    // 按开始时间排序，同一时刻按原版枚举顺序（地点→事件→应用→播放→空白）
    out.sort((a: ThreadRow, b: ThreadRow): number => {
      if (a.start !== b.start) {
        return a.start - b.start;
      }
      return a.kind - b.kind;
    });
    // 地点行紧邻同一事件时不重复地点后缀
    for (let i = 1; i < out.length; i++) {
      const cur: ThreadRow = out[i];
      const prev: ThreadRow = out[i - 1];
      if (cur.kind === EVENT && prev.kind === PLACE) {
        const pn: string = prev.text.startsWith('📍 ') ? prev.text.substring(2) : prev.text;
        const suffix: string = ` · ${pn}`;
        if (pn !== '' && cur.text.endsWith(suffix)) {
          cur.text = cur.text.substring(0, cur.text.length - suffix.length);
        }
      }
    }

    // 概览
    const parts: string[] = [];
    parts.push(`说话 ${duration(SegmentStore.speechMillisOfDay(ctx, day))}`);
    if (showScreen) {
      parts.push(`手机 ${duration(0)}`);
    }
    if (showLocation) {
      // 外出时长直接采用足迹的同口径统计（仅非家停留；移动与 no_record 空档都不算外出）。
      const names: string[] = [];
      for (let i = 0; i < stays.length; i++) {
        const nm: string = placeName(stays[i]);
        if (names.indexOf(nm) < 0) {
          names.push(nm);
        }
      }
      parts.push(`外出 ${duration(outsideMs)}`);
      parts.push(`去了 ${names.length} 个地方`);
    }
    parts.push(`${visibleEvents} 件事`);

    const md: string[] = [];
    md.push('## 今天概览');
    md.push(parts.join(' · '));
    md.push('');
    md.push('## 一天的线索');
    md.push('本节时间为 UTC+8');
    for (let i = 0; i < out.length; i++) {
      const r: ThreadRow = out[i];
      const tm: string = r.end > r.start ? `${clock(r.start)}–${clock(r.end)}` : clock(r.start);
      md.push(`- ${tm} ${r.text}`);
    }
    return md.join('\n');
  }
}