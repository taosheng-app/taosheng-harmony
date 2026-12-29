/** 主线程只协调可延后的后台工作。录音、落盘和正在运行的识别不等待预算。 */
export class MediaBudget {
  private static until: number = 0;
  private static severeUntil: number = 0;
  private static decoding: number = 0;

  static pressure(critical: boolean): void {
    const now = Date.now();
    MediaBudget.until = now + 90000;
    if (critical) MediaBudget.severeUntil = now + 30000;
  }

  static constrained(): boolean {
    const remaining = MediaBudget.until - Date.now();
    return remaining > 0 && remaining <= 90000;
  }

  static critical(): boolean {
    const remaining = MediaBudget.severeUntil - Date.now();
    return remaining > 0 && remaining <= 30000;
  }

  static beginDecode(): void { MediaBudget.decoding++; }
  static endDecode(): void { MediaBudget.decoding = Math.max(0, MediaBudget.decoding - 1); }

  static deferScan(): boolean {
    return MediaBudget.constrained() || MediaBudget.decoding > 0;
  }
}
