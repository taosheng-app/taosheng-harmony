import { common } from '@kit.AbilityKit';
import { AtomicFile } from '../../core/AtomicFile';
import { Pause } from '../../core/Pause';
import { Quiet } from '../../core/Quiet';

interface CapSetupPrefs {
  lockDone: boolean;
}

export function captureLockDone(ctx: common.Context): boolean {
  try {
    const text: string = AtomicFile.readText(`${ctx.filesDir}/capture_setup.json`);
    if (text.trim() !== '') {
      const prefs: CapSetupPrefs = JSON.parse(text) as CapSetupPrefs;
      return prefs.lockDone === true;
    }
  } catch (e) {
    // 读取失败时保持原文件，只在用户明确勾选后写入。
  }
  return false;
}

export function markCaptureLockDone(ctx: common.Context): boolean {
  try {
    const prefs: CapSetupPrefs = { lockDone: true };
    AtomicFile.writeText(`${ctx.filesDir}/capture_setup.json`, JSON.stringify(prefs));
    return true;
  } catch (e) {
    return false;
  }
}

/** 对齐原版 VerifyScreen.formatDuration。 */
function capFmtDuration(ms: number, seconds: boolean = false): string {
  const totalSec: number = Math.max(0, Math.floor(ms / 1000));
  const h: number = Math.floor(totalSec / 3600);
  const m: number = Math.floor((totalSec % 3600) / 60);
  const s: number = totalSec % 60;
  if (h > 0) {
    return `${h}小时${m}分`;
  }
  if (m > 0) {
    return seconds ? `${m}分${s}秒` : `${m}分钟`;
  }
  return seconds ? `${s}秒` : '0分钟';
}

/** 对齐原版 formatUpcoming：今天只写 HH:mm，明天写“明天 HH:mm”，更远写“M月d日 HH:mm”。 */
function capFmtUpcoming(ms: number, now: number): string {
  const d: Date = new Date(ms);
  const n: Date = new Date(now);
  const dayMs: number = 24 * 3600 * 1000;
  const today: number = new Date(n.getFullYear(), n.getMonth(), n.getDate()).getTime();
  const that: number = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const diff: number = Math.round((that - today) / dayMs);
  const hm: string = `${d.getHours().toString().padStart(2, '0')}:${d.getMinutes().toString().padStart(2, '0')}`;
  if (diff === 0) {
    return hm;
  }
  if (diff === 1) {
    return `明天 ${hm}`;
  }
  return `${d.getMonth() + 1}月${d.getDate()}日 ${hm}`;
}

export interface CaptureStatus {
  kind: string;
  title: string;
  detail: string;
}

export interface CaptureSnapshot {
  micGranted: boolean;
  running: boolean;
  speaking: boolean;
  sleeping: boolean;
  since: number;
  now: number;
}

/** 每次刷新只取一次停录计划，标题、时间、声波和按钮共用同一状态。 */
export function captureStatus(input: CaptureSnapshot): CaptureStatus {
  if (!input.micGranted) {
    return { kind: 'noperm', title: '缺少权限', detail: '需要麦克风和通知权限' };
  }
  const now: number = input.now > 0 ? input.now : Date.now();
  const q = Quiet.active(now);
  const plan = Pause.plan(now, Pause.until(), q !== null ? q.endsAt : 0, q !== null ? q.rule.name : '');
  if (plan !== null) {
    return {
      kind: 'paused', title: plan.quietName !== '' ? `${plan.quietName}中` : '已暂停',
      detail: `将在 ${capFmtUpcoming(plan.until, now)} 自动恢复`
    };
  }
  if (input.running) {
    const elapsed: number = input.since > 0 ? Math.max(0, now - input.since) : 0;
    if (input.speaking) {
      return {
        kind: 'recording', title: '正在录音',
        detail: input.since > 0 ? `检测到人声 · 本段 ${capFmtDuration(elapsed, true)}` : '检测到人声'
      };
    }
    return {
      kind: 'listening', title: '正在聆听',
      detail: input.since > 0 ? `安静中 · 已持续 ${capFmtDuration(elapsed)}` : '安静中'
    };
  }
  if (input.sleeping) {
    return { kind: 'sleeping', title: '夜间监测中', detail: '正在记录睡眠声音，停止后回普通录音' };
  }
  return { kind: 'stopped', title: '未开启', detail: '点“开始聆听”后，有人说话才会录' };
}
