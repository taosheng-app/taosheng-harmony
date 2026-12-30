import { fileIo } from '@kit.CoreFileKit';

const RATE: number = 16000;
const BLOCK_BYTES: number = 65536;
const CACHE_FRAMES: number = RATE * 48;
const SHARE_FRAMES: number = RATE * 30;

/** 仅供同一次本地识别在工作线程之间转移，不写入队列或识别结果。 */
export interface DecodedClip {
  path: string;
  stamp: string;
  pcm: ArrayBuffer;
}

function fileStamp(st: fileIo.Stat): string {
  return `${st.ino}:${st.mtimeNs ?? st.mtime}:${st.size}`;
}

/** 一个任务只开一次文件。所有偏移都是相对于原始采样时钟，重叠与 CPU 回退不重置相位。 */
export class WavWindow {
  length: number = 0;
  durMs: number = 0;
  private file?: fileIo.File;
  private stamp: string = '';
  private size: number = 0;
  private raw: ArrayBuffer = new ArrayBuffer(0);
  private view: DataView = new DataView(this.raw);
  private base: number = -1;
  private valid: number = 0;
  private channels: number = 1;
  private rate: number = RATE;
  private data: number = 0;
  private frames: number = 0;
  private cached?: Float32Array;
  private scratch: Float32Array = new Float32Array(0);

  /** 只在普通短录音上尝试。其它格式仍由原来的环境音解码器处理。 */
  static shortClip(path: string): DecodedClip | undefined {
    if (fileIo.statSync(path).size > 44 + SHARE_FRAMES * 2) return undefined;
    const wav = new WavWindow(path);
    try {
      const pcm = wav.speakerBuffer();
      if (pcm) return { path: path, stamp: wav.stamp, pcm: pcm };
      return undefined;
    } finally {
      wav.close();
    }
  }

  constructor(path: string, clip?: DecodedClip) {
    if (clip && clip.path === path && clip.pcm.byteLength > 0 && clip.pcm.byteLength % 4 === 0 &&
      clip.pcm.byteLength <= SHARE_FRAMES * 4 && clip.stamp === fileStamp(fileIo.statSync(path))) {
      this.cached = new Float32Array(clip.pcm);
      this.length = this.cached.length;
      this.durMs = Math.round(this.length * 1000 / RATE);
      return;
    }
    this.file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const st = fileIo.statSync(this.file.fd);
      this.size = st.size;
      this.stamp = fileStamp(st);
      if (this.size < 44) throw new Error('WAV 文件过短');
      this.raw = new ArrayBuffer(Math.min(BLOCK_BYTES, this.size));
      this.view = new DataView(this.raw);
      this.header();
      if (this.length <= CACHE_FRAMES) this.cached = this.read(0, this.length, true);
    } catch (e) {
      fileIo.closeSync(this.file);
      throw e as Error;
    }
  }

  close(): void {
    if (this.file) fileIo.closeSync(this.file);
    this.file = undefined;
  }

  private at(offset: number, length: number): number {
    if (this.base >= 0 && offset >= this.base && offset + length <= this.base + this.valid) return offset - this.base;
    if (!this.file || offset < 0 || offset + length > this.size) throw new Error('WAV 数据越界');
    const count = Math.min(this.raw.byteLength, this.size - offset);
    if (fileIo.lseek(this.file.fd, offset, fileIo.WhenceType.SEEK_SET) !== offset ||
      fileIo.readSync(this.file.fd, this.raw, { length: count }) !== count) {
      throw new Error('WAV 文件读取不完整');
    }
    this.base = offset;
    this.valid = count;
    return 0;
  }

  private header(): void {
    this.at(0, 12);
    const v = this.view;
    if (v.getUint32(0) !== 0x52494646 || v.getUint32(8) !== 0x57415645) throw new Error('不是标准 WAV 文件');
    let fmt = false;
    for (let offset = 12; offset + 8 <= this.size;) {
      const h = this.at(offset, 8);
      const id = v.getUint32(h);
      const size = v.getUint32(h + 4, true);
      if (id === 0x666d7420) {
        if (size < 16) throw new Error('WAV 格式块过短');
        const f = this.at(offset + 8, 16);
        if (v.getUint16(f, true) !== 1 || v.getUint16(f + 14, true) !== 16) throw new Error('仅支持 16bit PCM WAV');
        this.channels = v.getUint16(f + 2, true);
        this.rate = v.getUint32(f + 4, true);
        if (this.channels < 1 || this.channels > 2 || this.rate < 8000 || this.rate > 96000) {
          throw new Error('不支持的 WAV 声道数或采样率');
        }
        fmt = true;
      } else if (id === 0x64617461) {
        this.data = offset + 8;
        if (!fmt || this.data + size > this.size || size % (2 * this.channels) !== 0) {
          throw new Error('WAV 数据不完整');
        }
        this.frames = size / (2 * this.channels);
        break;
      }
      offset += 8 + size + size % 2;
    }
    if (this.frames <= 0) throw new Error('WAV 缺少音频数据');
    this.length = Math.max(1, Math.floor(this.frames / (this.rate / RATE)));
    this.durMs = Math.round(this.frames * 1000 / this.rate);
  }

  /** 已经解码的本机短录音。调用方仅在完成所有分块与回退后转移所有权。 */
  speakerBuffer(): ArrayBuffer | undefined {
    if (this.rate !== RATE || this.channels !== 1 || this.length > SHARE_FRAMES) return undefined;
    return this.cached?.buffer as ArrayBuffer | undefined;
  }

  private mono(frame: number): number {
    const at = this.at(this.data + frame * 2 * this.channels, 2 * this.channels);
    const left = this.view.getInt16(at, true);
    if (this.channels === 1) return left / 32768;
    return (left + this.view.getInt16(at + 2, true)) / 65536;
  }

  /** 默认视图只借给同步计算。第三方 CPU 绑定需要独占且从零起始的完整数组。 */
  read(start: number, end: number, owned: boolean = false): Float32Array {
    if (start < 0 || start >= end || end > this.length) throw new Error('WAV 取样范围无效');
    if (this.cached !== undefined) {
      if (start === 0 && end === this.length) return this.cached;
      return owned ? this.cached.slice(start, end) : this.cached.subarray(start, end);
    }
    const n = end - start;
    if (!owned && this.scratch.length < n) this.scratch = new Float32Array(n);
    const out = owned ? new Float32Array(n) : this.scratch.subarray(0, n);
    if (this.rate === RATE && this.channels === 1) {
      let written = 0;
      while (written < n) {
        const at = this.at(this.data + (start + written) * 2, 2);
        const count = Math.min(n - written, Math.floor((this.valid - at) / 2));
        for (let i = 0; i < count; i++) out[written + i] = this.view.getInt16(at + i * 2, true) / 32768;
        written += count;
      }
    } else {
      const ratio = this.rate / RATE;
      for (let i = 0; i < n; i++) {
        const pos = (start + i) * ratio;
        const frame = Math.floor(pos);
        const left = this.mono(frame);
        const right = frame + 1 < this.frames ? this.mono(frame + 1) : left;
        out[i] = left + (right - left) * (pos - frame);
      }
    }
    return out;
  }
}
