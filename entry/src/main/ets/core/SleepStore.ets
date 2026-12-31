/**
 * 夜间睡眠录音的落盘索引：files/sleep/<yyyyMMdd-HHmmss>/meta.json。
 * 每 5 分钟一个 m4a chunk，整夜不依赖内存；App 被杀后已完成的 chunk 仍可播、可转写。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtomicFile } from './AtomicFile';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface SleepChunk {
  index: number;
  /** 相对 session 目录，如 chunks/000.m4a。 */
  path: string;
  startMs: number;
  endMs: number;
  bytes: number;
}

/** 夜间事件：鼾声/咳嗽/梦话（夜间人声）。clip 为相对 session 目录的 wav。 */
export interface SleepEvent {
  kind: string;
  startMs: number;
  endMs: number;
  score: number;
  aboveDb: number;
  clip: string;
  bytes: number;
  text: string;
  mine: boolean;
  /** 声纹识别到的名字（我/老婆）；未识别为空。 */
  speaker?: string;
  /** 判定这段 talk 时，2 秒窗里的最高鼾声分；旧事件没有。 */
  snoreScore?: number;
  /** 2 秒窗里的最高语音分。 */
  speechScore?: number;
  /** 包络周期性 0..1：鼾声/呼吸通常更高，成句说话更低；旧事件没有。 */
  periodicity?: number;
  /** 报告侧标签：talk=确认真人声、pending=待用户确认、media=疑似媒体、snore=已判鼾声。 */
  label?: string;
  /** 声学密度上像外放、但尚未经 ASR 文字确认的候选；确认后才转 media。 */
  mediaHint?: boolean;
  /** 用户确认结果：snore / talk / media；空=未确认。 */
  feedback?: string;
  /** 自动转写尝试过的时间；有值就不再重复送云端（失败也算，避免无限重试烧额度）。 */
  asrAt?: number;
}

/** 一条记梦（对齐原版 NightDream；文本记梦先落地，语音记梦后续接语音输入）。 */
export interface SleepDream {
  id: string;
  at: number;
  text: string;
}

export interface SleepSummary {
  snoreMs: number;
  coughCount: number;
  talkCount: number;
  loudCount: number;
  windows: number;
  /** 待用户确认的夜间声音段数：不直接算作梦话。 */
  pendingCount?: number;
  /** 疑似另一台手机/电视外放的段数；不计入梦话。 */
  mediaCount?: number;
  /** 夜间亮屏/用机段，自动睡眠的“醒来”统计。 */
  awakeCount?: number;
  awakeMillis?: number;
  /** 疑似鼾声中断（安静 10–60 秒后被爆响打断、30 秒内回到鼾声）。原版 DoctorPdf 的主指标之一。 */
  snoreBreaks?: number;
  /** 翻身次数：加速度计只在内存累计，随 tick 落一次，不产生事件。 */
  turnCount?: number;
}

export interface SleepSession {
  id: string;
  startMs: number;
  endMs: number;
  chunks: SleepChunk[];
  bytes: number;
  state: string;
  /** 新链路（PCM 事件检测）才有；旧版 AAC 分片会话没有。 */
  events?: SleepEvent[];
  summary?: SleepSummary;
  source?: string;
  /** 自动进入的一夜；确认前为暂定，确认后 confirmed=true。 */
  auto?: boolean;
  confirmed?: boolean;
  /** 早上人工反馈：slept=睡了 / awake=没睡或只是躺着。 */
  feedback?: string;
  /** 报告后处理版本：2 起包含鼾声互斥、声纹和疑似媒体聚类。 */
  labelVersion?: number;
  /** #245 这一夜的记梦（可多条；删梦只删文字，不动录音）。 */
  dreams?: SleepDream[];
  /** #245 已发过“要记一下梦吗？”本机提醒的时间；空=未发。 */
  dreamPromptAt?: number;
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export function sleepDay(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

export class SleepStore {
  static revision: number = 0;
  static root(ctx: common.Context): string {
    const p: string = `${ctx.filesDir}/sleep`;
    if (!fileIo.accessSync(p)) {
      fileIo.mkdirSync(p, true);
    }
    return p;
  }

  static dir(ctx: common.Context, id: string): string {
    return `${SleepStore.root(ctx)}/${id}`;
  }

  static abs(ctx: common.Context, s: SleepSession, c: SleepChunk): string {
    return `${SleepStore.dir(ctx, s.id)}/${c.path}`;
  }

  static clipAbs(ctx: common.Context, s: SleepSession, clip: string): string {
    return `${SleepStore.dir(ctx, s.id)}/${clip}`;
  }

  static save(ctx: common.Context, s: SleepSession): void {
    try {
      // #313 原子写：先写 meta.json.tmp + fsync，再切换正式文件；闪退不会把整夜 meta 截成半截 JSON。
      const p: string = `${SleepStore.dir(ctx, s.id)}/meta.json`;
      AtomicFile.writeText(p, JSON.stringify(s));
      SleepStore.revision++;
    } catch (e) {
      const err = e as BusinessError;
      log('sleep_meta_save_error', `${err.code}:${err.message}`);
    }
  }

  /** 报告摘要重算：只有 label=talk 才算夜间人声；pending/media 单独计数。 */
  static recount(session: SleepSession): void {
    const list: SleepEvent[] = session.events ?? [];
    let snoreMs: number = 0;
    let coughCount: number = 0;
    let talkCount: number = 0;
    let pendingCount: number = 0;
    let mediaCount: number = 0;
    let awakeCount: number = 0;
    let awakeMillis: number = 0;
    let snoreBreaks: number = 0;
    for (let i = 0; i < list.length; i++) {
      const e: SleepEvent = list[i];
      if (e.kind === 'snore') {
        snoreMs += Math.max(0, e.endMs - e.startMs);
      } else if (e.kind === 'cough') {
        coughCount += 1;
      } else if (e.kind === 'snore_break') {
        snoreBreaks += 1;
      } else if (e.kind === 'awake') {
        awakeCount += 1;
        awakeMillis += Math.max(0, e.endMs - e.startMs);
      } else if (e.kind === 'talk') {
        if (e.label === 'talk' || (e.label === undefined && (e.mine || (e.speaker !== undefined && e.speaker !== '')))) {
          talkCount += 1;
        } else if (e.label === 'media' || e.speaker === '疑似媒体' || e.speaker === '疑似外放') {
          mediaCount += 1;
        } else if (e.label !== 'ignored' && e.label !== 'other') {
          pendingCount += 1;
        }
      }
    }
    const old: SleepSummary = session.summary ?? { snoreMs: 0, coughCount: 0, talkCount: 0, loudCount: 0, windows: 0 };
    session.summary = {
      snoreMs: snoreMs, coughCount: coughCount, talkCount: talkCount,
      loudCount: old.loudCount, windows: old.windows,
      pendingCount: pendingCount, mediaCount: mediaCount,
      awakeCount: awakeCount, awakeMillis: awakeMillis,
      snoreBreaks: snoreBreaks,
    };
    if (old.turnCount !== undefined) {
      session.summary.turnCount = old.turnCount;
    }
  }

  /**
   * 原版只统计入睡到起床之间的事件（NightInsightsStore 医生页注释：起床以后的声音不进报告）。
   * 鸿蒙并行录音下监测收尾晚于真实起床：剔除 startMs >= endMs 的醒来后事件，只从报告/摘要中拿掉，
   * 已录下的原始片段文件保留不删。
   */
  static trimAfterEnd(session: SleepSession): number {
    const end: number = session.endMs ?? 0;
    const start: number = session.startMs ?? 0;
    const list: SleepEvent[] = session.events ?? [];
    if (end <= start || list.length === 0) {
      return 0;
    }
    const kept: SleepEvent[] = [];
    let removed: number = 0;
    for (let i = 0; i < list.length; i++) {
      if (list[i].startMs >= end) {
        removed += 1;
      } else {
        kept.push(list[i]);
      }
    }
    if (removed > 0) {
      session.events = kept;
      SleepStore.recount(session);
    }
    return removed;
  }

  /** 追加一行持久化调试日志；锁屏/App 被杀后仍能从沙箱拉回。 */
  static appendLine(ctx: common.Context, path: string, key: string, value: string | number): void {
    try {
      const line: string = `${new Date().toISOString()} ${key}=${value}\n`;
      const f: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.APPEND);
      fileIo.writeSync(f.fd, line);
      fileIo.closeSync(f);
    } catch (e) {
      const err = e as BusinessError;
      log('sleep_debug_write_error', `${err.code}:${err.message}`);
    }
  }

  static debug(ctx: common.Context, id: string, key: string, value: string | number): void {
    SleepStore.appendLine(ctx, `${SleepStore.dir(ctx, id)}/debug.log`, key, value);
  }

  /** 自动睡眠状态机的全局日志，不绑定某一个会话。 */
  static autoDebug(ctx: common.Context, key: string, value: string | number): void {
    SleepStore.appendLine(ctx, `${SleepStore.root(ctx)}/auto.log`, key, value);
  }

  static fillBreaks(s: SleepSession): void {
    // 旧版 recount 在标注后重算 summary 时丢了 snoreBreaks（事件还在带片段），
    // 读盘时按事件回填，保证趋势/周报/医生页/中断提醒对旧夜也一致。
    if (s.summary !== undefined && s.summary.snoreBreaks === undefined && s.events !== undefined) {
      let breaks: number = 0;
      for (let i = 0; i < s.events.length; i++) {
        if (s.events[i].kind === 'snore_break') {
          breaks += 1;
        }
      }
      if (breaks > 0) {
        s.summary.snoreBreaks = breaks;
      }
    }
  }

  static load(ctx: common.Context, id: string): SleepSession | undefined {
    try {
      const p: string = `${SleepStore.dir(ctx, id)}/meta.json`;
      try {
        AtomicFile.recover(p);
      } catch (eRec) {
        // ignore
      }
      if (!fileIo.accessSync(p)) {
        return undefined;
      }
      const st = fileIo.statSync(p);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      const f: fileIo.File = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      fileIo.readSync(f.fd, buf);
      fileIo.closeSync(f);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      const s: SleepSession = JSON.parse(text) as SleepSession;
      // 兼容历史/刚升级后的旧会话：起床后仍在监测的事件不能算进昨晚报告，读盘时顺手清掉并回写。
      const dropped: number = SleepStore.trimAfterEnd(s);
      if (dropped > 0) {
        SleepStore.save(ctx, s);
        log('sleep_events_after_wake_trim', `${s.id}:${dropped}:${s.events?.length ?? 0}`);
      }
      SleepStore.fillBreaks(s);
      return s;
    } catch (e) {
      log('sleep_meta_load_error', `${e}`);
      return undefined;
    }
  }

  static list(ctx: common.Context): SleepSession[] {
    const out: SleepSession[] = [];
    try {
      const root: string = SleepStore.root(ctx);
      const names: string[] = fileIo.listFileSync(root);
      for (let i = 0; i < names.length; i++) {
        // 根目录下还有 auto.log 这类文件，会话目录名固定 yyyyMMdd-HHmmss；
        // 不筛掉的话每次启动都会在 auto.log/meta.json 上抛 ENOTDIR。
        if (!/^\d{8}-\d{6}$/.test(names[i])) {
          continue;
        }
        const s: SleepSession | undefined = SleepStore.load(ctx, names[i]);
        if (s !== undefined && (s.chunks.length > 0 || (s.events !== undefined && s.events.length > 0) ||
          s.source === 'pcm-events')) {
          out.push(s);
        }
      }
    } catch (e) {
      log('sleep_list_error', `${e}`);
    }
    out.sort((a: SleepSession, b: SleepSession) => b.startMs - a.startMs);
    log('sleep_sessions', out.length);
    return out;
  }

  /**
   * App 进程启动时调用：清掉上次进程没走完的收尾状态。
   * ending = 已经决定收尾（起床/手动停），只是 worker 冲刷没做完 → 算正常结束；
   * recording = 还在录就被杀 → 真中断，图上要标出来。
   */
  static repair(ctx: common.Context): void {
    const all: SleepSession[] = SleepStore.list(ctx);
    for (let i = 0; i < all.length; i++) {
      if (all[i].state === 'ending') {
        all[i].state = 'done';
        all[i].endMs = Math.max(all[i].startMs + 1000, all[i].endMs);
        SleepStore.save(ctx, all[i]);
        log('sleep_repair_ending', all[i].id);
      } else if (all[i].state === 'recording') {
        all[i].state = 'interrupted';
        all[i].endMs = Math.max(all[i].startMs + 1000, all[i].endMs);
        SleepStore.save(ctx, all[i]);
        log('sleep_repair', all[i].id);
      }
    }
  }

  static remove(ctx: common.Context, s: SleepSession): void {
    try {
      const dir: string = SleepStore.dir(ctx, s.id);
      const names: string[] = fileIo.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const p: string = `${dir}/${names[i]}`;
        if (fileIo.statSync(p).isDirectory()) {
          const sub: string[] = fileIo.listFileSync(p);
          for (let k = 0; k < sub.length; k++) {
            fileIo.unlinkSync(`${p}/${sub[k]}`);
          }
          fileIo.rmdirSync(p);
        } else {
          fileIo.unlinkSync(p);
        }
      }
      fileIo.rmdirSync(dir);
      SleepStore.revision++;
      log('sleep_removed', s.id);
    } catch (e) {
      log('sleep_remove_error', `${e}`);
    }
  }
}
