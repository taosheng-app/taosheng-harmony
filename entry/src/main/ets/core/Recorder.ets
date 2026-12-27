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
    if (PlaybackStore.localPlaying()) {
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
}
