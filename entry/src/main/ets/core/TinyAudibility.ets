import { EnvGapResult } from './EnvSoundRules';
import { TinyHit } from './TinySound';

const FRAME: number = 1600; // 16 kHz，100 毫秒
const CRY: string = 'Baby cry, infant cry';
const MIN_SCORE: number = Math.fround(0.90);

function power(pcm: Float32Array, at: number): number {
  // 输入为归一化的 PCM16，逐帧换回平方幅值，避免逐采样取整。
  let sum = 0;
  for (let i = at; i < at + FRAME; i++) {
    const x = pcm[i];
    sum += x * x;
  }
  return Math.floor(sum * (32768 * 32768) / FRAME);
}

// 避开拼接边界，用安静的 20% 分位估计底噪。持续响亮的声音可能占满间隙。
function powerThreshold(audio: EnvGapResult): number {
  const powers: number[] = [];
  for (const slice of audio.slices) {
    for (let at = slice.offset; at + FRAME <= slice.offset + slice.size; at += FRAME) {
      powers.push(power(audio.pcm, at));
    }
  }
  powers.sort((a: number, b: number) => a - b);
  return Math.min(1024 * 1024, Math.max(256 * 256, 4 * powers[Math.floor(powers.length / 5)]));
}

function clearRun(pcm: Float32Array, from: number, to: number, frames: number, threshold: number): number {
  // 持续声的一秒内允许一次短暂衰减，哭声和猫狗声要求连续半秒。
  let lastDip = from - FRAME;
  let start = from;
  for (let at = from; at + FRAME <= to; at += FRAME) {
    if (power(pcm, at) < threshold) {
      start = (frames === 10 ? lastDip : at) + FRAME;
      lastDip = at;
    }
    if (at + FRAME - start >= frames * FRAME) return start;
  }
  return -1;
}

/** 对齐原声和说话间隙，只保留最可靠的一处。位置为原录音采样点，右端不含。 */
export function selectAudible(whole: TinyHit[], gap: TinyHit[], audio: EnvGapResult): TinyHit | undefined {
  if (!whole.length || !gap.length) return undefined;
  const byName = new Map<string, TinyHit[]>();
  for (const hit of whole) {
    const group = byName.get(hit.key);
    if (group) group.push(hit);
    else byName.set(hit.key, [hit]);
  }
  let threshold = 0;
  let best: TinyHit | undefined = undefined;
  for (const g of gap) {
    if (g.score < MIN_SCORE) continue;
    const candidates = byName.get(g.key);
    if (!candidates) continue;
    const sustained = g.key !== CRY && g.key !== 'Dog' && g.key !== 'Cat';
    const frames = sustained ? 10 : 5;
    for (const raw of candidates) {
      if (raw.score < (g.key === CRY ? Math.fround(0.95) : MIN_SCORE)) continue;
      const score = Math.min(g.score, raw.score);
      if (best && score <= best.score) continue;
      for (const slice of audio.slices) {
        const delta = slice.source - slice.offset;
        const from = Math.max(slice.offset, g.start, raw.start - delta);
        const to = Math.min(slice.offset + slice.size, g.end, raw.end - delta);
        if (to - from < frames * FRAME) continue;
        // 长录音可能重复分析末块，重叠的窗口不能互相佐证。
        if (sustained && !candidates.some((other: TinyHit) =>
          (other.end === raw.start || raw.end === other.start) &&
          other.end - other.start >= 16000 && other.score >= 0.80)) continue;
        if (!threshold) threshold = powerThreshold(audio);
        const at = clearRun(audio.pcm, from, to, frames, threshold);
        if (at < 0) continue;
        const start = at + delta;
        best = { key: g.key, score: score, start: start, end: start + frames * FRAME };
        break;
      }
    }
  }
  return best;
}
