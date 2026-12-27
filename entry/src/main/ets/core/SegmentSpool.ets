/**
 * 录音片段暂存（对齐原版 SegmentFiles / SpeechSegmenter 的持久化优化）。
 *
 * 原版做法：
 *  - 检测到人声就创建 `<startMs>_<uuid>.recording`，逐帧把 PCM16 追加落盘（带 1 秒前滚）；
 *  - 当前片段累计到 1 秒人声时 flush + fsync，再写 `<...>.recording.confirmed` 确认标记；
 *  - 正常断句且要保留：`flush + fsync + close` 后原子改名 `.recording → .pcm` 交给保存/编码；
 *  - 进程被杀/闪退：下次启动扫描 `.recording`，只有「带 confirmed 且字节数 ≥ confirmed*2」的
 *    才改名 `.pcm` 回收，其余（还没确认的短噪声）删除；
 *  - `.pcm` 在页面保存 WAV / 待上传任务成功后收到 `spool_ack` 才删；失败则留着下次启动重试。
 *
 * 这样 App 在说话中途被杀，最多只丢最后几 KB 的写缓冲，不会再丢掉整段（最长 5 分钟）人声。
 */
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtomicFile } from './AtomicFile';

export const SPOOL_SAMPLE_RATE = 16000;
export const SPOOL_BYTES_PER_SAMPLE = 2;
export const SPOOL_CONFIRM_SAMPLES = 16000; // 1 秒人声确认
const FLUSH_SAMPLES = 4096; // 8KB 一批，崩溃最多丢最后 8KB（约 0.25 秒）
const LOG_DOMAIN = 0x1234;
const LOG_TAG = 'SegmentSpool';

export interface SpoolFileInfo {
  id: string;
  startMs: number;
  samples: number;
}

function clampSample(v: number): number {
  if (v > 1) {
    return 1;
  }
  if (v < -1) {
    return -1;
  }
  return v;
}

/** 每个 worker 一份；init 之后反复 begin/writeFrame/finish。 */
export class SegmentSpoolWriter {
  private dir: string = '';
  private id: string = '';
  private recPath: string = '';
  private confPath: string = '';
  private fp: fileIo.File | undefined = undefined;
  private active: boolean = false;
  private confirmed: boolean = false;
  private startMs: number = 0;
  private voicedSamples: number = 0;
  private totalSamples: number = 0;
  private buf: ArrayBuffer = new ArrayBuffer(FLUSH_SAMPLES * SPOOL_BYTES_PER_SAMPLE);
  private dv: DataView = new DataView(this.buf);
  private bufSamples: number = 0;

  init(ctx: common.Context): void {
    this.dir = `${ctx.filesDir}/segment-spool`;
    try {
      if (!fileIo.accessSync(this.dir)) {
        fileIo.mkdirSync(this.dir, true);
      }
    } catch (e) {
      SegmentSpoolWriter.failures += 1;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'mkdir_error %{public}s', `${e}`);
    }
  }

  getDir(): string {
    return this.dir;
  }

  isActive(): boolean {
    return this.active;
  }

  isConfirmed(): boolean {
    return this.confirmed;
  }

  currentId(): string {
    return this.id;
  }

  /** 开始暂存当前片段：把 1 秒前滚 + 后续帧写入 `.recording`。失败不抛异常（退回原来的段尾保存）。 */
  begin(startMs: number, preRoll: Float32Array, card: string = ''): boolean {
    this.resetMemory();
    if (this.dir.length === 0) {
      return false;
    }
    try {
      if (!fileIo.accessSync(this.dir)) {
        fileIo.mkdirSync(this.dir, true);
      }
      let id: string = '';
      let rec: string = '';
      let available: boolean = false;
      for (let tries = 0; tries < 1000; tries++) {
        id = `${startMs}_${SegmentSpoolWriter.nextSeq()}`;
        if (card === 'sonicloud' || card === 'd3200') id += '_' + card;
        rec = `${this.dir}/${id}.recording`;
        if (!fileIo.accessSync(rec) && !fileIo.accessSync(`${this.dir}/${id}.pcm`) &&
          !fileIo.accessSync(`${rec}.confirmed`)) {
          available = true;
          break;
        }
      }
      if (!available) {
        throw new Error('spool_name_conflict');
      }
      this.id = id;
      this.recPath = rec;
      this.confPath = `${rec}.confirmed`;
      this.startMs = startMs;
      this.fp = fileIo.openSync(rec, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      this.active = true;
      this.confirmed = false;
      this.voicedSamples = 0;
      this.totalSamples = 0;
      this.bufSamples = 0;
      if (preRoll.length > 0) {
        this.pushSamples(preRoll);
      }
      return true;
    } catch (e) {
      SegmentSpoolWriter.failures += 1;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'begin_error %{public}s', `${e}`);
      this.closeQuiet();
      this.active = false;
      return false;
    }
  }

  /**
   * 写当前帧的原始 PCM16（不做降噪/AGC，保持原版“先落盘、后编码”的口径）。
   * speech=true 表示 VAD 检出人声；累计到 1 秒人声即写 confirmed 标记，进程随后被杀可从盘上回收。
   */
  writeFrame(frame: Float32Array, speech: boolean): void {
    if (!this.active || this.fp === undefined) {
      return;
    }
    try {
      if (frame.length > 0) {
        this.pushSamples(frame);
      }
      if (speech) {
        this.voicedSamples += frame.length;
      }
      if (!this.confirmed && this.voicedSamples >= SPOOL_CONFIRM_SAMPLES) {
        this.flushBuffer(true);
        const info: string = `${SPOOL_CONFIRM_SAMPLES}`;
        AtomicFile.writeText(this.confPath, info);
        this.confirmed = true;
      }
    } catch (e) {
      SegmentSpoolWriter.failures += 1;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'write_error %{public}s', `${e}`);
      // 保留已经写出的内容；已 confirmed 的部分可由恢复逻辑回收
      this.closeQuiet();
      this.active = false;
    }
  }

  /**
   * 正常断句收尾：flush+fsync+close，`.recording` 改名 `.pcm`，再删确认标记。
   * 返回 `.pcm` 的 id 给页面 ack；失败返回 undefined（.recording/.confirmed 留着下次启动回收）。
   */
  finish(): SpoolFileInfo | undefined {
    if (!this.active) {
      return undefined;
    }
    const id: string = this.id;
    const startMs: number = this.startMs;
    const samples: number = this.totalSamples;
    try {
      this.flushBuffer(true);
      this.closeQuiet();
      this.active = false;
      // 先改名再删确认标记：万一在两步之间被杀，.recording.confirmed 还在，下次启动仍能回收。
      const pcmPath: string = `${this.dir}/${id}.pcm`;
      fileIo.moveFileSync(this.recPath, pcmPath, 1);
      try {
        if (fileIo.accessSync(this.confPath)) {
          fileIo.unlinkSync(this.confPath);
        }
      } catch (e0) {
        // ignore marker cleanup
      }
      return { id: id, startMs: startMs, samples: samples };
    } catch (e) {
      SegmentSpoolWriter.failures += 1;
      this.closeQuiet();
      this.active = false;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'finish_error %{public}s', `${e}`);
      return undefined;
    }
  }

  /** 自测/异常模拟：像进程被突然杀掉一样只释放句柄，不 flush、不删文件、不写/删确认标记。 */
  abandon(): void {
    this.closeQuiet();
    this.active = false;
  }

  /** 丢弃当前片段（VAD 短噪声、低带宽剔除、非 vadOnly 已自带 WAV 等）。 */
  discard(): void {
    if (!this.active) {
      return;
    }
    const recPath: string = this.recPath;
    const confPath: string = this.confPath;
    this.closeQuiet();
    this.active = false;
    this.confirmed = false;
    try {
      if (fileIo.accessSync(recPath)) {
        fileIo.unlinkSync(recPath);
      }
    } catch (e) {
      // ignore
    }
    try {
      if (fileIo.accessSync(confPath)) {
        fileIo.unlinkSync(confPath);
      }
    } catch (e2) {
      // ignore
    }
    try {
      if (fileIo.accessSync(`${confPath}.tmp`)) {
        fileIo.unlinkSync(`${confPath}.tmp`);
      }
    } catch (e3) {
      // ignore
    }
  }

  private resetMemory(): void {
    this.id = '';
    this.recPath = '';
    this.confPath = '';
    this.active = false;
    this.confirmed = false;
    this.voicedSamples = 0;
    this.totalSamples = 0;
    this.bufSamples = 0;
  }

  private pushSamples(samples: Float32Array): void {
    let off: number = 0;
    while (off < samples.length) {
      const n: number = Math.min(samples.length - off, FLUSH_SAMPLES - this.bufSamples);
      for (let i = 0; i < n; i++) {
        const v: number = clampSample(samples[off + i]);
        this.dv.setInt16((this.bufSamples + i) * 2, Math.round(v * 32767), true);
      }
      this.bufSamples += n;
      this.totalSamples += n;
      off += n;
      if (this.bufSamples >= FLUSH_SAMPLES) {
        this.flushBuffer(false);
      }
    }
  }

  private flushBuffer(sync: boolean): void {
    if (this.fp === undefined) {
      return;
    }
    if (this.bufSamples > 0) {
      const chunk: ArrayBuffer = this.buf.slice(0, this.bufSamples * SPOOL_BYTES_PER_SAMPLE);
      const written: number = fileIo.writeSync(this.fp.fd, chunk);
      if (written !== chunk.byteLength) {
        throw new Error('spool_short_write');
      }
      this.bufSamples = 0;
    }
    // 人声确认恰好落在整批边界时，缓冲虽已清空，上一批仍需同步到磁盘。
    if (sync) {
      fileIo.fsyncSync(this.fp.fd);
    }
  }

  private closeQuiet(): void {
    if (this.fp !== undefined) {
      try {
        fileIo.closeSync(this.fp);
      } catch (e) {
        // ignore
      }
      this.fp = undefined;
    }
  }

  /** 页面保存 WAV + 待上传任务成功后 ack：删除对应的 `.pcm` 暂存。 */
  static removePcm(dir: string, id: string): boolean {
    if (dir.length === 0 || id.length === 0) {
      return false;
    }
    let removed: boolean = false;
    const pcm: string = `${dir}/${id}.pcm`;
    try {
      if (fileIo.accessSync(pcm)) {
        fileIo.unlinkSync(pcm);
        removed = true;
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'remove_pcm_error %{public}s', `${e}`);
    }
    // ACK 只对应已交付的 PCM，不能删除同名、可能仍在写入的录音。
    return removed;
  }

  static getFailures(): number {
    return SegmentSpoolWriter.failures;
  }

  private static failures: number = 0;
  private static seq: number = 0;

  private static nextSeq(): number {
    SegmentSpoolWriter.seq += 1;
    return SegmentSpoolWriter.seq;
  }
}