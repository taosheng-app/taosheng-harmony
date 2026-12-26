/** 一个连续采集流的采样坐标和实际时间。只留时间与位置，不保存音频。 */
const CAPACITY: number = 8192;
const MIN_STEP_MS: number = 80;
const GAP_MS: number = 2000;

export class AudioClock {
  private rate: number;
  private points: Float64Array = new Float64Array(CAPACITY);
  private starts: Float64Array = new Float64Array(CAPACITY);
  private count: number = 0;
  private previousEnd: number = 0;

  constructor(rate: number) {
    this.rate = rate;
  }

  reset(): void {
    this.count = 0;
    this.previousEnd = 0;
  }

  discontinuity(samples: number, receivedAtMs: number): boolean {
    if (this.previousEnd <= 0 || receivedAtMs <= 0 || !Number.isFinite(receivedAtMs)) {
      return false;
    }
    const gap = receivedAtMs - this.previousEnd - samples * 1000 / this.rate;
    return Math.abs(gap) >= GAP_MS;
  }

  /** 时间戳来自 readData，描述当前 PCM 块的末尾。每 80 ms 采样一次即可覆盖超过 10 分钟。 */
  observe(endSample: number, size: number, receivedAtMs: number): void {
    if (!Number.isSafeInteger(endSample) || !Number.isSafeInteger(size) || endSample < size || size <= 0 ||
      !Number.isFinite(receivedAtMs) || receivedAtMs <= 0) {
      return;
    }
    const start = endSample - size;
    if (start === 0 && this.count > 0) {
      this.reset();
    }
    if (this.count > 0 && start - this.points[(this.count - 1) % CAPACITY] < MIN_STEP_MS * this.rate / 1000 &&
      !this.discontinuity(size, receivedAtMs)) {
      this.previousEnd = receivedAtMs;
      return;
    }
    const idx: number = this.count % CAPACITY;
    this.points[idx] = start;
    this.starts[idx] = receivedAtMs - size * 1000 / this.rate;
    this.previousEnd = receivedAtMs;
    this.count++;
  }

  /** 用起点所在块附近的时间，避免用会话累计采样数推算整夜时间。 */
  epoch(sample: number): number {
    if (!this.count || !Number.isSafeInteger(sample) || sample < 0) {
      return 0;
    }
    let low = Math.max(0, this.count - CAPACITY);
    let high = this.count - 1;
    if (sample < this.points[low % CAPACITY]) {
      return 0;
    }
    while (low < high) {
      const mid = Math.ceil((low + high) / 2);
      if (this.points[mid % CAPACITY] <= sample) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    const idx: number = low % CAPACITY;
    return Math.max(0, Math.round(this.starts[idx] + (sample - this.points[idx]) * 1000 / this.rate));
  }
}

export function segmentEpoch(captured: number | undefined, sessionStartMs: number, startSec: number): number {
  if (captured !== undefined && Number.isSafeInteger(captured) && captured > 0) {
    return captured;
  }
  return sessionStartMs + Math.round(startSec * 1000);
}
