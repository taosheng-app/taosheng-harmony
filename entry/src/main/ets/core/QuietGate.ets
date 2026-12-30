/** 实时睡眠监测不延迟梦话判断。只在连续近静音时减频，有变化立即恢复。 */
export class QuietGate {
  private previous: number = -1;
  private quiet: number = 0;
  skipped: number = 0;

  reset(): void {
    this.previous = -1;
    this.quiet = 0;
    this.skipped = 0;
  }

  needsInference(at: number, db: number, above: number, peakSquare: number, protect: boolean): boolean {
    // 2 秒窗。间断、明显尖峰、连续事件及高于背景的声音都走原推理。
    if (this.previous < 0 || Math.abs(at - this.previous - 2000) > 250) this.quiet = 0;
    this.previous = at;
    if (protect || !(db <= -66 && above <= 0 && peakSquare <= 0.000001)) {
      this.quiet = 0;
      return true;
    }
    this.quiet++;
    if (this.quiet <= 2 || this.quiet % 3 === 2) return true;
    this.skipped++;
    return false;
  }
}
