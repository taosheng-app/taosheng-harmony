/**
 * 本机外放监测：录音时如果手机本身正在放语音助手/音乐/视频，
 * 麦克风收到的不是「屋里的人」，不能拿去判声纹，更不能入库。
 *
 * 做法：每秒读一次系统当前活跃 AudioRenderer 的 streamUsage，
 * 记录时间跨度到 files/playback/<day>.jsonl；转写落盘时按时间重叠改标「外放」。
 */
import { CaptureSwitch } from './playback/CaptureSwitch';
import { SoundInterval, PlaybackPause, coveredMillis } from './playback/PlaybackRules';
import { PlaybackReading, probeOutput } from './playback/OutputProbe';
import { AppFlags } from './Settings';
import { audio } from '@kit.AudioKit';
import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';
const POLL_MS: number = 1000;
/** 检测到活跃后，前后各留 1.2s 余量，覆盖轮询延迟和播放起止。 */
const PAD_MS: number = 1200;
/** 本机播放标记的最长有效期；超过视为 stop 事件丢失，自动解除，避免永久静音。 */
const LOCAL_MAX_MS: number = 180000;

export interface PlaybackSpan {
  start: number;
  end: number;
  kind: string;
  audible?: boolean;
  // Restored playback metadata is historical only. Never resume a foreign session.
  sessionKey?: string;
  pkg?: string;
  name?: string;
  title?: string;
  subtitle?: string;
  lastSeenAt?: number;
}

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function dayKey(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

export class PlaybackStore {
  private static gate: PlaybackPause = new PlaybackPause();
  private static failures: Set<CaptureSwitch> = new Set<CaptureSwitch>();
  private static consumers: Set<CaptureSwitch> = new Set<CaptureSwitch>();
  private static previousDay: string = '';
  private static previous: PlaybackSpan[] = [];
  private static streamChange: (info: audio.AudioRendererChangeInfoArray) => void = () => {
    if (PlaybackStore.timer !== -1) PlaybackStore.poll();
  };
  static paused: boolean = false;
  static reading: PlaybackReading = { kind: '', count: 0, route: 'unknown', active: false, muted: false };
  static spans: PlaybackSpan[] = [];
  static loadedDay: string = '';
  static timer: number = -1;
  static ctx: common.UIAbilityContext | undefined = undefined;
  static activeStart: number = 0;
  static activeKind: string = '';
  /** 本机 AVPlayer 正在播放的起点；用于识别“涛声自己放出来的声音又被录进去”。 */
  static localStart: number = 0;
  static probeN: number = 0;
  static emptyN: number = 0;
  static lastProbeLog: number = 0;

  static start(ctx: common.UIAbilityContext): void {
    if (PlaybackStore.timer !== -1) {
      return;
    }
    PlaybackStore.ctx = ctx;
    PlaybackStore.load(ctx, dayKey(Date.now()));
    PlaybackStore.timer = setInterval(() => {
      PlaybackStore.poll();
    }, POLL_MS);
    try {
      audio.getAudioManager().getStreamManager().on('audioRendererChange', PlaybackStore.streamChange);
    } catch (_) {}
    PlaybackStore.poll();
    log('playback_monitor_start', 1);
  }

  static stop(): void {
    if (PlaybackStore.timer !== -1) {
      clearInterval(PlaybackStore.timer);
      PlaybackStore.timer = -1;
    }
    try {
      audio.getAudioManager().getStreamManager().off('audioRendererChange', PlaybackStore.streamChange);
    } catch (_) {}
    PlaybackStore.closeActive(Date.now());
    PlaybackStore.noteLocalStop();
    PlaybackStore.persist();
    log('playback_monitor_stop', PlaybackStore.spans.length);
  }

  /**
   * 本机是否正在外放。采集层用它做半双工：自己在放的时候，麦克风那一路按静音处理。
   * 带 180 秒上限兜底——页面异常退出丢了 stop 事件时，不能把采集永久静音。
   */
  static localPlaying(): boolean {
    if (PlaybackStore.localStart <= 0) {
      return false;
    }
    if (Date.now() - PlaybackStore.localStart > LOCAL_MAX_MS) {
      log('playback_local_expired', Math.round((Date.now() - PlaybackStore.localStart) / 1000));
      PlaybackStore.localStart = 0;
      return false;
    }
    return true;
  }

  /** 本机 AVPlayer 开始播放；与系统 AudioRenderer 轮询互为兜底，避免轮询漏掉短试听。 */
  static noteLocalStart(): void {
    if (PlaybackStore.localStart <= 0) {
      PlaybackStore.localStart = Date.now();
      log('playback_local_start', 1);
    }
  }

  /**
   * 给本机任意 AVPlayer 挂上「我在放」标记。
   * 之前只有标注页的试听调了 noteLocalStart，会话回放、记忆页播报、整理试听、
   * 睡眠回放都没挂，于是同一类“自己播的被自己录下来”在别的页面继续复现。
   * 这里按播放器状态统一挂：playing 开始、completed/released/stopped/idle 结束，
   * 任何页面新建 AVPlayer 后调一次即可，不用各自记着。
   */
  static guard(p: media.AVPlayer): void {
    try {
      p.on('stateChange', (state: media.AVPlayerState) => {
        if (state === 'playing') {
          PlaybackStore.noteLocalStart();
        } else if (state === 'completed' || state === 'released' ||
          state === 'stopped' || state === 'idle') {
          PlaybackStore.noteLocalStop();
        }
      });
    } catch (e) {
      const err = e as BusinessError;
      log('playback_guard_error', `${err.code}:${err.message}`);
    }
  }

  static noteLocalStop(): void {
    if (PlaybackStore.localStart <= 0) {
      return;
    }
    const a: number = PlaybackStore.localStart - PAD_MS;
    const b: number = Date.now() + PAD_MS;
    PlaybackStore.localStart = 0;
    if (b > a) {
      PlaybackStore.spans.push({ start: a, end: b, kind: 'local' });
      PlaybackStore.persist();
      log('playback_local_span', `${Math.round((b - a) / 1000)}s`);
    }
  }

  static async attach(capture: CaptureSwitch): Promise<void> {
    PlaybackStore.refresh();
    PlaybackStore.consumers.add(capture);
    try {
      await capture.setPaused(PlaybackStore.paused);
    } catch (e) {
      PlaybackStore.consumers.delete(capture);
      throw e as Error;
    }
  }

  static detach(capture: CaptureSwitch): void {
    PlaybackStore.consumers.delete(capture);
    if (PlaybackStore.failures.delete(capture)) AppStorage.setOrCreate('playbackSwitchFailed', PlaybackStore.failures.size > 0);
  }

  static refresh(): void {
    if (PlaybackStore.timer !== -1) PlaybackStore.poll();
  }

  private static currentKind(): string {
    try {
      PlaybackStore.reading = probeOutput();
      PlaybackStore.probeN++;
      if (!PlaybackStore.reading.count) PlaybackStore.emptyN++;
      return PlaybackStore.reading.kind;
    } catch (_) {
      PlaybackStore.reading = { kind: '', count: 0, route: 'unknown', active: false, muted: false };
      return '';
    }
  }

  private static poll(): void {
    const now: number = Date.now();
    const day: string = dayKey(now);
    if (day !== PlaybackStore.loadedDay && PlaybackStore.ctx) {
      PlaybackStore.closeActive(now);
      PlaybackStore.persist();
      PlaybackStore.spans = [];
      PlaybackStore.previousDay = '';
      PlaybackStore.loadedDay = day;
    }
    const kind: string = PlaybackStore.currentKind();
    const paused = PlaybackStore.gate.update(AppFlags.playback, !!kind, now);
    if (paused !== PlaybackStore.paused) {
      PlaybackStore.paused = paused;
      AppStorage.setOrCreate('playbackPaused', paused);
    }
    PlaybackStore.consumers.forEach((c: CaptureSwitch): void => {
      c.setPaused(paused).then(() => {
        if (PlaybackStore.failures.delete(c)) AppStorage.setOrCreate('playbackSwitchFailed', PlaybackStore.failures.size > 0);
      }).catch(() => {
        if (!PlaybackStore.consumers.has(c) || PlaybackStore.failures.has(c)) return;
        PlaybackStore.failures.add(c);
        AppStorage.setOrCreate('playbackSwitchFailed', true);
        log('playback_switch_failed', paused ? 1 : 0);
      });
    });
    if (kind !== '') {
      if (PlaybackStore.activeStart === 0) {
        PlaybackStore.activeStart = now;
        PlaybackStore.activeKind = kind;
        log('playback_active', `${kind}:${day}`);
      } else if (kind !== PlaybackStore.activeKind) {
        // 助手播报切到音乐等，仍算连续外放，只更新类型。
        PlaybackStore.activeKind = kind;
      }
    } else if (PlaybackStore.activeStart > 0) {
      PlaybackStore.closeActive(now);
    }
    // 每 60s 留一次探针计数，便于确认系统接口是否真的能看见活跃流。
    if (now - PlaybackStore.lastProbeLog >= 60000) {
      PlaybackStore.lastProbeLog = now;
      log('playback_probe', `n${PlaybackStore.probeN}:empty${PlaybackStore.emptyN}:spans${PlaybackStore.spans.length}`);
    }
  }

  private static closeActive(now: number): void {
    if (PlaybackStore.activeStart <= 0) {
      return;
    }
    const a: number = PlaybackStore.activeStart - PAD_MS;
    const b: number = now + PAD_MS;
    if (b > a) {
      PlaybackStore.spans.push({ start: a, end: b, kind: PlaybackStore.activeKind, audible: true });
      log('playback_span', `${PlaybackStore.activeKind}:${Math.round((b - a) / 1000)}s`);
    }
    PlaybackStore.activeStart = 0;
    PlaybackStore.activeKind = '';
    PlaybackStore.persist();
  }

  /** 返回与转写段落重叠的外放类型；本机播放返回 local，系统外放返回 assistant/media 等。 */
  static kindAt(startMs: number, durMs: number): string {
    const spans = PlaybackStore.atDay(dayKey(startMs));
    const a: number = startMs - PAD_MS;
    const b: number = startMs + Math.max(0, durMs) + PAD_MS;
    // 正在播放的本机试听还没落 span，先按 [localStart, now+PAD] 算重叠。
    if (PlaybackStore.localStart > 0 && a < Date.now() + PAD_MS && b > PlaybackStore.localStart - PAD_MS) {
      return 'local';
    }
    let kind = PlaybackStore.activeStart > 0 && a < Date.now() + PAD_MS && b > PlaybackStore.activeStart - PAD_MS ?
      PlaybackStore.activeKind : '';
    for (const s of spans) {
      if (a < s.end && b > s.start) {
        if (s.kind === 'local') return 'local';
        if (!kind) kind = s.kind;
      }
    }
    return kind;
  }

  static isLocalAt(startMs: number, durMs: number): boolean {
    return PlaybackStore.kindAt(startMs, durMs) === 'local';
  }

  /** 转写段落是否落在手机外放区间内。 */
  static isPlaybackAt(startMs: number, durMs: number): boolean {
    return PlaybackStore.kindAt(startMs, durMs) !== '';
  }

  /** 已确认扬声器输出按实际时间计算，不把轮询保护时间计入是否跳过转写的判断。 */
  static overlap(start: number, duration: number, verifiedOnly: boolean = false): number {
    if (duration <= 0) return 0;
    const spans: SoundInterval[] = [];
    const now = Date.now();
    if (PlaybackStore.activeStart > 0) spans.push({ start: PlaybackStore.activeStart, end: now });
    if (!verifiedOnly && PlaybackStore.localStart > 0) {
      spans.push({ start: PlaybackStore.localStart - PAD_MS, end: now + PAD_MS });
    }
    const days = new Set<string>([dayKey(start), dayKey(start + duration)]);
    days.forEach((date: string) => {
      for (const s of PlaybackStore.atDay(date)) {
        if (verifiedOnly && !s.audible) continue;
        if (s.start >= start + duration || s.end <= start) continue;
        const pad = verifiedOnly ? PAD_MS : 0;
        spans.push({ start: s.start + pad, end: s.end - pad });
      }
    });
    return coveredMillis(start, duration, spans);
  }

  static mostlyPlaybackAt(startMs: number, durMs: number): boolean {
    return durMs > 0 && PlaybackStore.overlap(startMs, durMs) * 2 > durMs;
  }

  private static atDay(day: string): PlaybackSpan[] {
    if (day === PlaybackStore.loadedDay || !PlaybackStore.ctx) return PlaybackStore.spans;
    if (PlaybackStore.previousDay !== day) {
      PlaybackStore.previous = PlaybackStore.readDay(PlaybackStore.ctx, day);
      PlaybackStore.previousDay = day;
    }
    return PlaybackStore.previous;
  }

  private static path(ctx: common.Context, day: string): string {
    return `${ctx.filesDir}/playback/${day}.jsonl`;
  }

  static load(ctx: common.Context, day: string): void {
    PlaybackStore.ctx = ctx as common.UIAbilityContext;
    PlaybackStore.loadedDay = day;
    PlaybackStore.previousDay = '';
    PlaybackStore.spans = PlaybackStore.readDay(ctx, day);
  }

  private static readDay(ctx: common.Context, day: string): PlaybackSpan[] {
    const list: PlaybackSpan[] = [];
    const p: string = PlaybackStore.path(ctx, day);
    if (!fileIo.accessSync(p)) {
      return list;
    }
    try {
      const f: fileIo.File = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY);
      const st = fileIo.statSync(p);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      fileIo.readSync(f.fd, buf);
      fileIo.closeSync(f);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      const lines: string[] = text.split('\n');
      for (let i = 0; i < lines.length; i++) {
        const s: string = lines[i].trim();
        if (s === '') {
          continue;
        }
        try {
          const o: PlaybackSpan = JSON.parse(s) as PlaybackSpan;
          if (o.end > o.start) {
            list.push(o);
          }
        } catch (e) {
          // 单行坏了不影响其它跨度
        }
      }
      log('playback_loaded', `${day}:${list.length}`);
    } catch (e) {
      log('playback_load_error', `${e}`);
    }
    return list;
  }

  private static persist(): void {
    if (!PlaybackStore.ctx || PlaybackStore.spans.length === 0) {
      return;
    }
    const day: string = PlaybackStore.loadedDay;
    const dir: string = `${PlaybackStore.ctx.filesDir}/playback`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
      const f: fileIo.File = fileIo.openSync(PlaybackStore.path(PlaybackStore.ctx, day),
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      let out: string = '';
      for (let i = 0; i < PlaybackStore.spans.length; i++) {
        out += `${JSON.stringify(PlaybackStore.spans[i])}\n`;
      }
      fileIo.writeSync(f.fd, out);
      fileIo.closeSync(f);
    } catch (e) {
      log('playback_save_error', `${e}`);
    }
  }
}
