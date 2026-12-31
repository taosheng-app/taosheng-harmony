/**
 * #190 自动睡眠窗口运行时：把原版 NightStore.automaticWindow 的取样链路接到 Harmony。
 *
 * 取最近 14 天（含今天，按起床日）的可信完整夜：
 *  - 已结束的会话（排除正在 recording/ending 的当前夜）；
 *  - 自动暂定未确认（auto=true 且 confirmed!=true）的夜不算样本；
 *  - NightTrend 判定有效（pcm 事件、连续 ≥1 小时、实际睡 ≥1 小时、用户没标“没睡”）；
 *  - 排除 wake 只是推算出来的夜（wakeEstimated=true）；
 *  - 排除 Rough 级大缺口（同夜缺口 ≥30 分钟）；
 *  - 套用用户手动改过的入睡/起床（night_times.json），与报告口径一致。
 * 取本地分钟交给纯函数 SleepWindows.automatic（跨午夜中位数 + 前后余量 + 30 分取整 + 480–1080 钳制）。
 *
 * 原版数据来自 Room Flow，新夜 Ready 后自动重算；Harmony 用文件存储，在进入录音页、
 * 回前台、设置页刷新以及睡眠收口后显式 refresh，凌晨换日由 tick 里的 refreshIfNeeded 兜住。
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppFlags } from './Settings';
import { taskpool } from '@kit.ArkTS';
import { NightHistory, NightSnapshot } from './NightHistory';
import { Resume, fileVersion } from './Resume';
import { SleepStore } from './SleepStore';
import { NightWindow, SleepWindow, SleepWindows } from './NightWindow';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';
@Concurrent
function nightJob(root: string, day: string, now: number): string {
  return JSON.stringify(NightHistory.read(root, day, now));
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export class NightAuto {
  private static autoWin: SleepWindow = SleepWindows.fallback();
  private static loadedDay: string = '';
  private static samples: number = 0;

  private static dayKey(nowMs: number): string {
    const d: Date = new Date(nowMs);
    return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
  }

  private static key: string = '';
  private static snapshot: NightSnapshot | undefined = undefined;
  private static pending: Promise<NightSnapshot | undefined> | undefined = undefined;

  private static version(root: string, day: string): string {
    const dir = fileVersion(root);
    const times = fileVersion(root + '/night_times.json');
    return dir && times ? root + day + ':' + SleepStore.revision + ':' + dir + ':' + times : '';
  }

  static async refresh(ctx: common.Context): Promise<NightSnapshot | undefined> {
    if (NightAuto.pending) return NightAuto.pending;
    const root = ctx.filesDir + '/sleep';
    const now = Date.now();
    const day = NightAuto.dayKey(now);
    const key = NightAuto.version(root, day);
    if (key && key === NightAuto.key) return NightAuto.snapshot;
    NightAuto.pending = NightAuto.read(root, day, now, key, true);
    try {
      return await NightAuto.pending;
    } finally {
      NightAuto.pending = undefined;
    }
  }

  private static async read(root: string, day: string, now: number, key: string, retry: boolean): Promise<NightSnapshot | undefined> {
    try {
      const task = new taskpool.Task(nightJob, root, day, now);
      const result = await taskpool.execute(task, taskpool.Priority.LOW);
      const current = Date.now();
      const today = NightAuto.dayKey(current);
      const latest = NightAuto.version(root, today);
      if (day !== today || latest !== key) {
        // 读取时用户刚修改了时段或结束了一晚，合并的请求共享一次重试。
        if (retry) return NightAuto.read(root, today, current, latest, false);
        return undefined;
      }
      const data = JSON.parse(String(result)) as NightSnapshot;
      NightAuto.autoWin = SleepWindows.automatic(data.samples);
      NightAuto.samples = data.samples.length;
      NightAuto.loadedDay = day;
      NightAuto.key = key;
      NightAuto.snapshot = data;
      Resume.mark('后台睡眠统计', Date.now() - now);
      return data;
    } catch (_) {
      hilog.warn(DOMAIN, TAG, 'night_history_unavailable');
      return undefined;
    }
  }

  static async refreshIfNeeded(ctx: common.Context, now: number): Promise<void> {
    if (NightAuto.loadedDay !== NightAuto.dayKey(now)) await NightAuto.refresh(ctx);
  }

  static autoWindow(): SleepWindow {
    return NightAuto.autoWin;
  }

  static sampleCount(): number {
    return NightAuto.samples;
  }

  static learned(): boolean {
    return NightAuto.samples >= SleepWindows.AUTO_MIN_NIGHTS;
  }

  /** 当前生效窗：自动档用学习值，自己设档用手动档（AppFlags 由 Settings.load 写入）。 */
  static currentWindow(): SleepWindow {
    return SleepWindows.resolve(AppFlags.nightAuto, NightAuto.autoWin,
      AppFlags.nightStartMin, AppFlags.nightEndMin);
  }

  static currentLabel(): string {
    const w: SleepWindow = NightAuto.currentWindow();
    return NightWindow.label(w.startMinute, w.endMinute);
  }

  static autoLabel(): string {
    return NightWindow.label(NightAuto.autoWin.startMinute, NightAuto.autoWin.endMinute);
  }
}
