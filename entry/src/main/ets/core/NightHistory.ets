import { fileIo } from '@kit.CoreFileKit';
import { NightPoint, NightOverride, NightTrend, NightHomeHour } from './NightTrend';
import { SleepSession, SleepStore } from './SleepStore';
import { NightSample, SleepWindows } from './NightWindow';

const ROUGH_GAP_MS: number = 30 * 60 * 1000;

export interface NightSnapshot {
  samples: NightSample[];
  point: NightPoint | null;
  hours: NightHomeHour[];
}

export class NightHistory {
  // 只读快照。工作线程不清理临时文件，也不把扫描到的旧会话写回。
  static read(root: string, day: string, now: number): NightSnapshot {
    const sessions: SleepSession[] = [];
    const names = fileIo.accessSync(root) ? fileIo.listFileSync(root) : [];
    for (const name of names) {
      if (!/^\d{8}-\d{6}$/.test(name)) continue;
      const path = root + '/' + name + '/meta.json';
      if (!fileIo.accessSync(path) && !fileIo.accessSync(path + '.bak')) continue;
      const source = fileIo.accessSync(path) ? path : path + '.bak';
      const text = fileIo.readTextSync(source);
      try {
        const session = JSON.parse(text) as SleepSession;
        SleepStore.trimAfterEnd(session);
        SleepStore.fillBreaks(session);
        if (session.chunks?.length || session.events?.length || session.source === 'pcm-events') sessions.push(session);
      } catch (_) {
        // 与会话列表一致，单条损坏不影响其余夜晚。
        continue;
      }
    }
    sessions.sort((a: SleepSession, b: SleepSession) => b.startMs - a.startMs);
    const overrides = NightTrend.readOverrides(root + '/night_times.json', true);
    const points = NightTrend.build(sessions);
    NightTrend.applyOverrides(points, overrides);
    const samples = NightHistory.collectSamples(sessions, overrides, now, points);
    const point = NightTrend.homePoint(points, day);
    return { samples: samples, point: point ?? null, hours: point ? NightTrend.homeHours(point) : [] };
  }

  private static minuteOfDay(ms: number): number {
    const d: Date = new Date(ms);
    return d.getHours() * 60 + d.getMinutes();
  }

  /** 从会话/修正文件采集作息样本，口径见 NightAuto。 */
  private static collectSamples(all: SleepSession[], overrides: Record<string, NightOverride>,
    now: number, complete: NightPoint[]): NightSample[] {
    const usable: SleepSession[] = [];
    for (let i: number = 0; i < all.length; i++) {
      const s: SleepSession = all[i];
      // 当前正在录的夜还没收口，不能当历史作息。
      if (s.state === 'recording' || s.state === 'ending') {
        continue;
      }
      // 自动进入但还没确认（暂定期被中断）的夜不算可信样本；手动开的夜没有 auto 标记，照常看 valid。
      if (s.auto === true && s.confirmed !== true) {
        continue;
      }
      usable.push(s);
    }
    let points = complete;
    if (usable.length !== all.length) {
      points = NightTrend.build(usable);
      NightTrend.applyOverrides(points, overrides);
    }
    const recent: NightPoint[] = NightTrend.window(points, SleepWindows.AUTO_DAYS, now);
    const out: NightSample[] = [];
    for (let i: number = 0; i < recent.length; i++) {
      const p: NightPoint = recent[i];
      if (!p.valid || p.onsetMs <= 0 || p.wakeMs <= 0) {
        continue;
      }
      if (p.wakeEstimated) {
        continue;
      }
      if (p.gapMs >= ROUGH_GAP_MS) {
        continue;
      }
      out.push({ onset: NightHistory.minuteOfDay(p.onsetMs), wake: NightHistory.minuteOfDay(p.wakeMs) });
    }
    return out;
  }
}
