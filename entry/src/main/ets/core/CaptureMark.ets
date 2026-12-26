/**
 * 采集生命周期标记（对齐原版 CaptureWatchdog 的 unclean 语义）。
 *
 * 原版做法：采集服务启动时把 unclean 写成 true；只有用户明确“停止录音”才写回 false。
 * 手动划掉 App / 强杀进程时来不及清理，unclean 仍为 true；下次启动一看便知
 * “上次不是正常停的”，立刻记一条 Killed + Recovered（不依赖心跳缺口是否超过 3 分钟）。
 *
 * 鸿蒙版落到 files/capture_unclean.json：
 *  - markActive：录音 / 夜间 / 常驻采集任一路启动成功时写入当前进程 runId；
 *  - recoverIfNeeded：App 冷启动时发现上一进程留下 active=true 的标记 → 写守护事件；
 *  - markClean：用户明确在录音管理停录时清除。
 * 划掉任务卡片即使触发 UIAbility.onDestroy 也不会清标记，因此能正确记成“被关掉”。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { SleepStore } from './SleepStore';
import { CaptureStats } from './CaptureStats';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

interface CaptureMarkState {
  active: boolean;
  runId: string;
  session: string;
  at: number;
}

interface HeartbeatTail {
  at?: number;
}

export class CaptureMark {
  /** 进程级运行标识：同一进程内的夜/日切换不算重启，换了进程才是被关掉后重来。 */
  private static readonly runId: string =
    `${Date.now().toString(36)}-${Math.floor(Math.random() * 1000000).toString(36)}`;
  private static checked: boolean = false;

  private static path(ctx: common.Context): string {
    return `${ctx.filesDir}/capture_unclean.json`;
  }

  private static read(ctx: common.Context): CaptureMarkState | undefined {
    const p: string = CaptureMark.path(ctx);
    try {
      if (!fileIo.accessSync(p)) {
        return undefined;
      }
      const text: string = fileIo.readTextSync(p);
      const st: CaptureMarkState = JSON.parse(text) as CaptureMarkState;
      if (st === null || st === undefined || typeof st.active !== 'boolean') {
        return undefined;
      }
      return st;
    } catch (e) {
      log('capture_mark_read_error', `${e}`);
      return undefined;
    }
  }

  private static write(ctx: common.Context, st: CaptureMarkState): void {
    try {
      const p: string = CaptureMark.path(ctx);
      const f: fileIo.File = fileIo.openSync(p,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(st));
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      const err = e as BusinessError;
      log('capture_mark_write_error', `${err.code}:${err.message}`);
    }
  }

  /** 当前是否处于“采集中、尚未正常停止”的状态（对齐原版 prefs unclean）。 */
  static isActive(ctx: common.Context): boolean {
    const st: CaptureMarkState | undefined = CaptureMark.read(ctx);
    if (st === undefined || !st.active) {
      return false;
    }
    return st.runId === CaptureMark.runId;
  }

  /** 读取 heartbeats.jsonl 最后一条 running 心跳时间；无则 0。 */
  private static lastHeartbeatAt(ctx: common.Context): number {
    const p: string = `${ctx.filesDir}/heartbeats.jsonl`;
    try {
      if (!fileIo.accessSync(p)) {
        return 0;
      }
      const st: fileIo.Stat = fileIo.statSync(p);
      if (st.size <= 0) {
        return 0;
      }
      const take: number = Math.min(st.size, 65536);
      const buf: ArrayBuffer = new ArrayBuffer(take);
      const f: fileIo.File = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      try {
        fileIo.readSync(f.fd, buf, { offset: st.size - take });
      } finally {
        fileIo.closeSync(f);
      }
      const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      const lines: string[] = text.split('\n');
      for (let i = lines.length - 1; i >= 0; i--) {
        const line: string = lines[i].trim();
        if (line === '' || line.charAt(0) !== '{') {
          continue;
        }
        try {
          const row: HeartbeatTail = JSON.parse(line) as HeartbeatTail;
          const at: number = row.at !== undefined ? Number(row.at) : 0;
          if (at > 0) {
            return at;
          }
        } catch (e) {
          // 尾部可能是半行，继续往上看
        }
      }
    } catch (e) {
      log('capture_mark_hb_error', `${e}`);
    }
    return 0;
  }

  /**
   * 冷启动检查：上一进程留了 active=true 标记 → 记 Killed/Recovered。
   * 必须只跑一次；记录后把标记改成 active=false，避免无录音启动时重复记。
   */
  static recoverIfNeeded(ctx: common.Context): void {
    if (CaptureMark.checked) {
      return;
    }
    CaptureMark.checked = true;
    const prev: CaptureMarkState | undefined = CaptureMark.read(ctx);
    if (prev === undefined || !prev.active) {
      return;
    }
    if (prev.runId === CaptureMark.runId) {
      return;
    }
    const now: number = Date.now();
    let last: number = prev.at > 0 ? prev.at : now;
    const hb: number = CaptureMark.lastHeartbeatAt(ctx);
    if (hb > last && hb <= now + 5000) {
      last = Math.min(hb, now);
    }
    const gap: number = Math.max(0, now - last);
    CaptureMark.write(ctx, { active: false, runId: CaptureMark.runId, session: '', at: now });
    SleepStore.autoDebug(ctx, 'watchdog_killed', `上次未正常停止；缺口约 ${gap}ms（上界估计）`);
    SleepStore.autoDebug(ctx, 'watchdog_recovered', '鸿蒙版重新拉起');
    CaptureStats.invalidate();
    log('capture_killed_recovered', `${gap}ms`);
  }

  /** 采集任一路启动成功时调用：首次写 active=true；同进程内的暂停/切夜只刷新最后活跃时间。 */
  static markActive(ctx: common.Context, session: string): void {
    CaptureMark.recoverIfNeeded(ctx);
    const prev: CaptureMarkState | undefined = CaptureMark.read(ctx);
    const now: number = Date.now();
    const firstAt: number = prev !== undefined && prev.runId === CaptureMark.runId && prev.active && prev.at > 0
      ? prev.at : now;
    CaptureMark.write(ctx, { active: true, runId: CaptureMark.runId, session: session, at: firstAt });
  }

  /** 用户明确停录：正常停止，下次启动不算“被关掉”。 */
  static markClean(ctx: common.Context): void {
    const prev: CaptureMarkState | undefined = CaptureMark.read(ctx);
    if (prev === undefined) {
      return;
    }
    CaptureMark.write(ctx, { active: false, runId: CaptureMark.runId, session: '', at: Date.now() });
  }
}