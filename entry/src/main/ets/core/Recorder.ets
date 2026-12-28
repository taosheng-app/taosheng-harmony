/**
 * 录音采集：16kHz / mono / S16LE / RAW。
 * 读到的 PCM 转 Float32（/32768）后按包交给上层（页面→worker）。
 */
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CaptureSwitch } from './playback/CaptureSwitch';
import { PlaybackStore } from './PlaybackStore';
import { CardInput } from './devices/LiveStream';
import { LiveOrigin } from './devices/LiveOrigin';
import { AudioInputs } from '../platform/AudioInputs';

const SAMPLE_RATE: number = 16000;

export const SAMPLE_RATE_HZ: number = SAMPLE_RATE;

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface PcmSink {
  /** atMs：这一块 PCM 到达 readData 回调时的墙钟毫秒（用于校准时间轴，避免样本速率偏差累积）。 */
  onPcm(samples: Float32Array, seq: number, atMs?: number, card?: LiveOrigin): void;
}

/**
 * 全局麦克风旁听总线。
 *
 * 这台机器上永远只有一路采集真正占着麦克风（常驻采集 keeper 或录音那条），
 * 别的页面想要「现场听一句」（例如待办页按住说话），不能再 new 一个 Recorder 去抢——
 * 抢输的一路会报 illegal state，整条睡眠/录音链都会断。
 * 所以这里把已经在跑的那一路 PCM 复制给临时旁听者：谁都不用抢设备。
 */
export class MicBus {
  static taps: PcmSink[] = [];
  private static joined: Map<PcmSink, number> = new Map();
  static ticket: number = 0;
  /** 当前有几路采集在跑（>0 表示麦克风已被占用，旁听即可）。 */
  static producers: number = 0;

  static add(tap: PcmSink): void {
    if (MicBus.taps.indexOf(tap) < 0) {
      MicBus.taps.push(tap);
      MicBus.joined.set(tap, ++MicBus.ticket);
    }
  }

  static remove(tap: PcmSink): void {
    const i: number = MicBus.taps.indexOf(tap);
    if (i >= 0) {
      MicBus.taps.splice(i, 1);
      MicBus.joined.delete(tap);
    }
  }

  static push(samples: Float32Array, seq: number, atMs: number, ticket: number): void {
    if (MicBus.taps.length === 0) {
      return;
    }
    const copy: PcmSink[] = MicBus.taps.slice();
    for (let i = 0; i < copy.length; i++) {
      try {
        const joined = MicBus.joined.get(copy[i]);
        if (joined !== undefined && joined <= ticket) {
          copy[i].onPcm(samples, seq, atMs);
        }
      } catch (e) {
        console.error(`mic tap failed: ${e}`);
      }
    }
  }
}

interface PcmBlock {
  card?: LiveOrigin;
  ticket: number;
  data: Float32Array;
  seq: number;
  /** readData 回调到达墙钟毫秒。 */
  atMs: number;
}

export class Recorder implements CardInput {
  private usingCard: boolean = false;
  private capturer: audio.AudioCapturer | undefined = undefined;
  private gate?: CaptureSwitch;
  private running: boolean = false;
  private seq: number = 0;
  private samples: number = 0;
  private mutedForPlayback: number = 0;
  // 通话/其他应用抢占麦克风时的“静音打断 + 结束后自动恢复”状态。
  // 静音模式下 readData 仍持续回调（系统给静音帧），时间轴不中断；真正的语音区分为零。
  private systemMuted: boolean = false;
  private mutedSince: number = 0;
  private muteReason: string = '';
  // 同一静音区间可能连续收到多次打断，恢复只对最新一次有效。
  private muteRevision: number = 0;
  private resumingRevision: number = -1;
  private muteCount: number = 0;
  private muteTotalMs: number = 0;
  private mutedBySystemSamples: number = 0;
  private interruptEvents: number = 0;
  private muteMode: string = 'none';
  /** 系统打断进入静音 / 恢复有声时回调（只报状态变化），供上层写缺口日志和看门狗联动。 */
  onMicGap: (muted: boolean, atMs: number, gapMs: number, reason: string) => void =
    (_muted: boolean, _atMs: number, _gapMs: number, _reason: string): void => {};
  private sinks: PcmSink[] = [];
  private firstSeq: Map<PcmSink, number> = new Map();
  // 采集回调必须零阻塞：readData 只把一块 20ms PCM 入队，真正的分发（落盘、VAD、统计）在
  // 后面的任务里做。主线程被 ASR/声纹/落盘卡住 300ms 时，数据留在队列里而不是被音频设备丢弃。
  private pending: PcmBlock[] = [];
  private pendingSamples: number = 0;
  private draining: boolean = false;
  private overrunSamples: number = 0;
  private maxPendingSamples: number = SAMPLE_RATE * 12;

  async init(): Promise<void> {
    if (this.capturer) {
      return;
    }
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW,
    };
    // 2026-12-11 实机回归：鸿蒙的 SOURCE_TYPE_VOICE_RECOGNITION 在这台 HarmonyOS 真机 上
    // 虽然能创建、心跳也增长，但 VAD 完全收不到人声（切过去后 0 段转写）。
    // 原版安卓的 VOICE_RECOGNITION 不能直接等价照搬；这里回到已验证可用的 MIC。
    const capturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_MIC,
      capturerFlags: 0,
    };
    const options: audio.AudioCapturerOptions = {
      streamInfo: streamInfo,
      capturerInfo: capturerInfo,
    };
    this.capturer = await audio.createAudioCapturer(options);
    log('mic_source', 'mic');
    const info: audio.AudioStreamInfo = this.capturer.getStreamInfoSync();
    log('mic_stream_sr', info.samplingRate);
    log('mic_stream_channels', info.channels);
    log('mic_stream_format', info.sampleFormat);
    this.capturer.on('readData', (buffer: ArrayBuffer) => {
      this.handle(buffer);
    });
    const source = this.capturer;
    source.on('audioInterrupt', (event: audio.InterruptEvent) => {
      if (this.capturer === source && this.gate) this.onAudioInterrupt(event);
    });
    await this.configureInterruptMute();
  }

  /**
   * 优先用 API 24+ 的独立音频会话策略：被打断时强制静音而不是停止，结束后系统恢复有声。
   * 失败时回退 API 20+ 的 setWillMuteWhenInterrupted；两者都失败才保持旧行为（由看门狗兜底）。
   * 必须在 start() 前调用，否则运行中修改策略不会立即生效。
   */
  private async configureInterruptMute(): Promise<void> {
    const cap: audio.AudioCapturer | undefined = this.capturer;
    if (!cap) {
      return;
    }
    this.muteMode = 'none';
    try {
      const strategy: audio.AudioSessionStrategy = {
        concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_DEFAULT,
      };
      cap.setIndependentAudioSessionStrategy(strategy, audio.AudioSessionBehaviorFlags.MUTE_WHEN_INTERRUPTED);
      this.muteMode = 'session_mute';
      log('mic_mute_mode', this.muteMode);
      return;
    } catch (e) {
      const err = e as BusinessError;
      log('mic_mute_session_error', `${err.code}:${err.message}`);
    }
    try {
      await cap.setWillMuteWhenInterrupted(true);
      this.muteMode = 'will_mute';
      log('mic_mute_mode', this.muteMode);
    } catch (e) {
      const err = e as BusinessError;
      log('mic_mute_mode_error', `${err.code}:${err.message}`);
    }
  }

  private onAudioInterrupt(event: audio.InterruptEvent): void {
    const now: number = Date.now();
    this.interruptEvents += 1;
    log('mic_interrupt', `${this.interruptHintName(event.hintType)}:hint=${event.hintType}:` +
      `force=${event.forceType}:event=${event.eventType}:mode=${this.muteMode}`);
    if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_MUTE) {
      this.beginSystemMute(now, 'mute');
    } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_UNMUTE) {
      if (this.muteReason === 'mute') this.endSystemMute(now, 'unmute');
    } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE) {
      this.beginSystemMute(now, 'pause');
    } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
      this.resumeFromPause(now);
    } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
      // STOP 是永久失去焦点（旧策略可能收到 STOP）。静音策略正常不应走到这里；
      // 万一路由回退/失效收到 STOP，退出静音占位，让录音看门狗按真正的采集停顿处理。
      if (this.systemMuted) {
        this.endSystemMute(now, 'stop');
      }
      log('mic_interrupt_stop', this.muteMode);
    }
  }

  private interruptHintName(hint: audio.InterruptHint): string {
    if (hint === audio.InterruptHint.INTERRUPT_HINT_MUTE) {
      return 'MUTE';
    }
    if (hint === audio.InterruptHint.INTERRUPT_HINT_UNMUTE) {
      return 'UNMUTE';
    }
    if (hint === audio.InterruptHint.INTERRUPT_HINT_PAUSE) {
      return 'PAUSE';
    }
    if (hint === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
      return 'RESUME';
    }
    if (hint === audio.InterruptHint.INTERRUPT_HINT_STOP) {
      return 'STOP';
    }
    if (hint === audio.InterruptHint.INTERRUPT_HINT_DUCK) {
      return 'DUCK';
    }
    if (hint === audio.InterruptHint.INTERRUPT_HINT_UNDUCK) {
      return 'UNDUCK';
    }
    return 'NONE';
  }

  private beginSystemMute(now: number, reason: string): void {
    this.muteRevision++;
    this.muteReason = reason;
    if (this.systemMuted) return;
    this.systemMuted = true;
    this.mutedSince = now;
    this.muteCount += 1;
    log('mic_muted', `${reason}:${this.muteCount}:${this.muteMode}`);
    this.onMicGap(true, now, 0, reason);
  }

  private endSystemMute(now: number, reason: string): void {
    if (!this.systemMuted) {
      return;
    }
    const gapMs: number = this.mutedSince > 0 ? Math.max(0, now - this.mutedSince) : 0;
    this.systemMuted = false;
    this.mutedSince = 0;
    this.muteReason = '';
    this.muteTotalMs += gapMs;
    log('mic_unmuted', `${reason}:${gapMs}:${this.muteCount}`);
    this.onMicGap(false, now, gapMs, reason);
  }

  /** PAUSE 模式下音频流会停在 STATE_PAUSED，收到 RESUME 后必须主动 start() 才会继续出帧。 */
  private resumeFromPause(now: number): void {
    const revision = this.muteRevision;
    if (!this.systemMuted || this.muteReason !== 'pause' || this.resumingRevision === revision) return;
    const gate = this.gate;
    if (!gate || !this.running) {
      this.endSystemMute(now, 'resume');
      return;
    }
    this.resumingRevision = revision;
    const current = (): boolean => this.gate === gate && this.muteRevision === revision && this.systemMuted;
    gate.resumeInterrupted(current).then(() => {
      if (current()) this.endSystemMute(Date.now(), 'resume');
    }).catch((e: BusinessError) => {
      log('mic_resume_error', `${e.code}:${e.message}`);
      if (current()) this.endSystemMute(Date.now(), 'resume_error');
    });
  }

  private handle(buffer: ArrayBuffer): void {
    if (this.usingCard || !this.running || !this.gate?.accepting || (this.sinks.length === 0 && MicBus.taps.length === 0)) {
      return;
    }
    const i16: Int16Array = new Int16Array(buffer);
    const f32: Float32Array = new Float32Array(i16.length);
    for (let i = 0; i < i16.length; i++) {
      f32[i] = i16[i] / 32768.0;
    }
    this.enqueue(f32);
  }

  cardSamples(samples: Float32Array, origin: LiveOrigin): boolean {
    if (!this.running || !this.gate?.accepting || !this.sinks.length || PlaybackStore.localPlaying()) return false;
    this.usingCard = true;
    this.enqueue(samples, origin);
    return true;
  }

  cardEnded(): void {
    this.usingCard = false;
  }

  private enqueue(f32: Float32Array, card?: LiveOrigin): void {
    // 半双工：手机自己在放（试听 / 会话回放）时，扬声器出来的声音本来就不是环境语音。
    // 这里直接把这一段替换成等长静音——时间轴不变，但 VAD、转写、声纹都看不到它，
    // 不会再有“自己的播放被重复记录”这种事后补救。
    // 通话占用时系统虽给静音流，应用侧再强制清零一次，确保回声/残留或异常帧都不会进 VAD 与转写。
    if (this.systemMuted && !card) {
      f32.fill(0);
      this.mutedBySystemSamples += f32.length;
    } else if (PlaybackStore.localPlaying()) {
      f32.fill(0);
      this.mutedForPlayback += f32.length;
    }
    this.samples += f32.length;
    this.seq += 1;
    // 回调到达时刻：睡眠检测用墙钟锚点换算事件时间，不能靠 samples/16000 一路累加
    // （实测样本速率曾只有标称 97.36%，整夜会把声音事件时间推早十几分钟）。
    const atMs: number = Date.now();
    if (this.pendingSamples + f32.length > this.maxPendingSamples) {
      // 队列都满了才说明真的跟不上：记下丢了多少样，交给心跳暴露，不再静默丢音频。
      this.overrunSamples += f32.length;
      if (this.overrunSamples % (SAMPLE_RATE * 5) < f32.length) {
        log('pcm_overrun', `${this.overrunSamples}:${this.pendingSamples}`);
      }
      return;
    }
    this.pending.push({ data: f32, seq: this.seq, atMs: atMs, ticket: MicBus.ticket, card: card });
    this.pendingSamples += f32.length;
    this.scheduleDrain();
  }

  /** 每轮只发一块：让音频回调、UI 事件和分发交替执行，绝不一口气把几百块灌进同一次调用。 */
  private drainPending(): void {
    this.draining = false;
    if (this.pending.length === 0) {
      return;
    }
    const block: PcmBlock[] = this.pending.splice(0, 1);
    this.pendingSamples -= block[0].data.length;
    const sinks: PcmSink[] = this.sinks.slice();
    for (let i = 0; i < sinks.length; i++) {
      try {
        const first: number | undefined = this.firstSeq.get(sinks[i]);
        if (first !== undefined && block[0].seq >= first) {
          sinks[i].onPcm(block[0].data, block[0].seq, block[0].atMs, block[0].card);
        }
      } catch (e) {
        console.error(`pcm sink failed: ${e}`);
      }
    }
    // 旁听者拿到的是同一条时间轴上的同一块 PCM，与正式消费者完全同步。
    MicBus.push(block[0].data, block[0].seq, block[0].atMs, block[0].ticket);
    if (this.pending.length > 0) {
      this.scheduleDrain();
    }
  }

  private scheduleDrain(): void {
    if (this.draining) {
      return;
    }
    this.draining = true;
    setTimeout(() => {
      this.drainPending();
    }, 0);
  }

  bufferedSamples(): number {
    return this.pendingSamples;
  }

  overrunCount(): number {
    return this.overrunSamples;
  }

  resetHealth(): void {
    this.overrunSamples = 0;
  }

  async start(sink?: PcmSink): Promise<void> {
    if (!this.capturer) {
      throw new Error('recorder not initialized');
    }
    this.removeSink();
    this.usingCard = false;
    this.seq = 0;
    if (sink) {
      this.addSink(sink);
    }
    this.samples = 0;
    this.pending = [];
    this.pendingSamples = 0;
    this.draining = false;
    this.overrunSamples = 0;
    this.systemMuted = false;
    this.mutedSince = 0;
    this.muteReason = '';
    this.muteCount = 0;
    this.muteTotalMs = 0;
    this.mutedBySystemSamples = 0;
    this.interruptEvents = 0;
    try {
      const device = this.capturer;
      const gate = new CaptureSwitch(() => AudioInputs.capture(device), async (): Promise<void> => {
        await device.stop();
        AudioInputs.release(device);
      });
      this.gate = gate;
      await PlaybackStore.attach(gate);
      if (this.gate !== gate) throw new Error('stopped');
      this.running = true;
      MicBus.producers += 1;
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`capturer start failed: ${err.code} ${err.message}`);
    }
  }

  /** 多消费者：普通录音和睡眠检测可以同时挂在这一路采集上，不互相顶掉。 */
  addSink(sink: PcmSink): void {
    if (this.sinks.indexOf(sink) < 0) {
      this.sinks.push(sink);
      this.firstSeq.set(sink, this.seq + 1);
    }
  }

  /** 停录前只把当前会话已经采集的尾块交还给它，不提前消费其他任务的队列。 */
  finishSink(sink?: PcmSink): void {
    if (!sink) {
      return;
    }
    const first: number | undefined = this.firstSeq.get(sink);
    this.removeSink(sink);
    if (first === undefined) {
      return;
    }
    for (const block of this.pending) {
      if (block.seq >= first) {
        try {
          sink.onPcm(block.data, block.seq, block.atMs, block.card);
        } catch (e) {
          log('pcm_finish_error', block.seq);
        }
      }
    }
  }

  removeSink(sink?: PcmSink): void {
    if (!sink) {
      this.sinks = [];
      this.firstSeq.clear();
      return;
    }
    this.firstSeq.delete(sink);
    const index: number = this.sinks.indexOf(sink);
    if (index >= 0) {
      this.sinks.splice(index, 1);
    }
  }

  sinkCount(): number {
    return this.sinks.length;
  }

  isRunning(): boolean {
    return this.running;
  }

  async stop(): Promise<void> {
    if (this.systemMuted) {
      this.endSystemMute(Date.now(), 'stop');
    }
    const wasRunning: boolean = this.running;
    this.running = false;
    const gate = this.gate;
    this.gate = undefined;
    if (gate) PlaybackStore.detach(gate);
    if (wasRunning && MicBus.producers > 0) {
      MicBus.producers -= 1;
    }
    // 停止前把队列发完，但最多占 300ms：宁可丢掉尾部极短一截，也不能让“停止”卡住界面。
    const t0: number = Date.now();
    while (this.pending.length > 0 && Date.now() - t0 < 300) {
      this.drainPending();
    }
    if (this.pending.length > 0) {
      log('pcm_stop_drop', `${this.pendingSamples}`);
      this.pending = [];
      this.pendingSamples = 0;
    }
    if (gate) {
      try {
        await gate.close();
      } catch (e) {
        const err = e as BusinessError;
        console.error(`capturer stop failed: ${err.code} ${err.message}`);
      }
    }
    this.removeSink();
  }

  async release(): Promise<void> {
    await this.stop();
    if (this.capturer) {
      try {
        AudioInputs.release(this.capturer);
        await this.capturer.release();
      } catch (e) {
        const err = e as BusinessError;
        console.error(`capturer release failed: ${err.code} ${err.message}`);
      }
      this.capturer = undefined;
    }
  }

  totalSamples(): number {
    return this.samples;
  }

  readCalls(): number {
    return this.seq;
  }

  inputMuted(): boolean {
    return this.systemMuted && !this.usingCard;
  }

  isSystemMuted(): boolean {
    return this.systemMuted;
  }

  muteInterruptMode(): string {
    return this.muteMode;
  }

  muteInterruptCount(): number {
    return this.muteCount;
  }

  mutedDurationMs(nowMs: number): number {
    let total: number = this.muteTotalMs;
    if (this.systemMuted && this.mutedSince > 0) {
      total += Math.max(0, nowMs - this.mutedSince);
    }
    return total;
  }

  mutedSystemSamples(): number {
    return this.mutedBySystemSamples;
  }

  interruptEventCount(): number {
    return this.interruptEvents;
  }
}
