import { Context } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { tinyOpen, tinyInfer, tinyClose } from 'libtaoaac.so';
import { TinyScene } from './EnvSoundRules';

const MODEL_SHA: string = '258d37ee3e371110a624babffc1daceaba40a8f79dc923b18eac52331e42dea1';
const WINDOW: number = 48000;
const BLOCK: number = WINDOW * 6;
const HEADER: number = 18;
const WIDTH: number = 63;
const PROTECTED: number = 1 | (1 << 9) | (1 << 11) | (1 << 12);
const HUMAN: number = PROTECTED | (1 << 10) | (1 << 7);

export interface TinyHit {
  key: string;
  score: number;
  start: number;
  end: number;
}

export interface TinyResult {
  hits: TinyHit[];
  scores: Record<string, number>;
  scene: TinyScene;
}

function bytesToHex(data: Uint8Array): string {
  let s: string = '';
  for (let i = 0; i < data.length; i++) {
    const h: string = data[i].toString(16);
    s += h.length === 1 ? `0${h}` : h;
  }
  return s;
}

export function sha256OfBytes(data: Uint8Array): string {
  const md = cryptoFramework.createMd('SHA256');
  // 1MB 分块，避免复制整份 27MB 再进摘要。
  const chunk: number = 1024 * 1024;
  let off: number = 0;
  while (off < data.length) {
    const end: number = Math.min(data.length, off + chunk);
    const part: Uint8Array = data.subarray(off, end);
    md.updateSync({ data: part });
    off = end;
  }
  const out: cryptoFramework.DataBlob = md.digestSync();
  return bytesToHex(new Uint8Array(out.data));
}

function add(scores: Record<string, number>, key: string, value: number): void {
  scores[key] = Math.max(scores[key] ?? 0, value);
}

// 原声和间隙各自保留窗口位置，候选不参与整段媒体过滤。
function collectHits(hits: TinyHit[], v: Float32Array, k: number, mask: number, start: number, end: number): void {
  const candidate = (key: string, score: number): void => {
    if (score >= 0.80) hits.push({ key: key, score: score, start: start, end: end });
  };
  if (mask & 1) candidate('Baby cry, infant cry', v[k + 36]);
  if (mask & 2) candidate('Dog', v[k + 1]);
  if (mask & 4) candidate('Cat', v[k + 2]);
  if (mask & 8) candidate('Water', v[k + 3]);
  if (mask & 16) candidate('Train', v[k + 56]);
  if (mask & 32) candidate('Vehicle', Math.max(v[k + 57], v[k + 61]));
  if (mask & 64) candidate('Typing', v[k + 58]);
  if (mask & (1 << 13)) candidate('Traffic noise, roadway noise', Math.max(v[k + 56], v[k + 57], v[k + 60]));
  candidate('Music', v[k + 13]);
}

/** 每个 Worker 独占一个单线程会话。加载或推理失败后本次会话走旧模型。 */
export class TinySound {
  private session: object | undefined = undefined;
  private failed: boolean = false;

  open(ctx: Context): boolean {
    if (this.session) return true;
    if (this.failed) return false;
    try {
      const data = ctx.resourceManager.getRawFileContentSync('taosheng-tiny/taosheng-scene.onnx');
      if (sha256OfBytes(data) === MODEL_SHA) this.session = tinyOpen(data);
    } catch (_) {}
    this.failed = !this.session;
    return !this.failed;
  }

  close(): void {
    if (this.session) tinyClose(this.session);
    this.session = undefined;
  }

  // 原生引擎已校验分数、掩码及复核标志。此处再确认跨语言传递的视图长度和 ABI。
  private run(pcm: Float32Array, whole: boolean): Float32Array | undefined {
    if (!this.session) return undefined;
    try {
      const v = tinyInfer(this.session, pcm, whole);
      const rows = Math.ceil(pcm.length / WINDOW);
      if (v && v.length === HEADER + rows * WIDTH && v[0] === 1 && v[1] === pcm.length && v[2] === rows) {
        return v;
      }
    } catch (_) {}
    this.failed = true;
    this.close();
    return undefined;
  }

  night(pcm: Float32Array): Float32Array | undefined {
    return this.run(pcm, false);
  }

  analyze(pcm: Float32Array, whole: boolean): TinyResult | undefined {
    if (pcm.length === 0) return undefined;
    const scores: Record<string, number> = {};
    const hits: TinyHit[] = [];
    const scene: TinyScene = { version: 2, media: false, confirmed: whole, musicOnly: whole };
    let offset: number = 0;
    while (offset < pcm.length) {
      // 只有仍可能拦截的长录音才回看完整末块；其余尾窗按真实长度计算。
      if (scene.confirmed && offset > 0 && pcm.length - offset < BLOCK) offset = pcm.length - BLOCK;
      const count = Math.min(BLOCK, pcm.length - offset);
      const v = this.run(pcm.subarray(offset, offset + count), whole);
      if (!v) return undefined;
      let protect = v[4] === 1 || v[7] === 1 || v[17] >= 0;
      let strongMusic = !protect && count >= 2 * WINDOW;
      let firstHalf = false;
      let secondHalf = false;
      for (let i = 0; i < v[2]; i++) {
        const mask = v[9 + i];
        const k = HEADER + i * WIDTH;
        const start = offset + i * WINDOW;
        collectHits(hits, v, k, mask, start, Math.min(start + WINDOW, offset + count));
        if (!whole) continue;
        const music = v[k + 13];
        add(scores, 'Speech', v[k + 11]);
        add(scores, 'Music', music);
        add(scores, 'Baby cry, infant cry', v[k + 36]);
        if (v[6] === 1 && v[16] === 1 && !protect) {
          const fx = Math.max(v[k + 1], v[k + 2], v[k + 7], v[k + 9]);
          const programme = v[k + 14];
          const bareSpeech = (mask & (1 << 10)) !== 0 && music < 0.08 && programme < 0.25 && fx < 0.25;
          protect = (mask & PROTECTED) !== 0 || bareSpeech;
          if (music >= 0.15 || programme >= 0.38 || fx >= 0.38) {
            if (i < 3) firstHalf = true;
            else secondHalf = true;
          }
        }
        strongMusic = strongMusic && (mask & HUMAN) === 0 && music >= 0.90 && v[k + 11] < 0.05;
      }
      if (whole) {
        const hint = v[6] === 1;
        scene.media = scene.media || hint;
        scene.confirmed = scene.confirmed && count === BLOCK && hint && v[16] === 1 && v[7] === 0 &&
          !protect && firstHalf && secondHalf;
        scene.musicOnly = scene.musicOnly && !hint && strongMusic;
      }
      offset += count;
    }
    return { scores: scores, scene: scene, hits: hits };
  }
}
