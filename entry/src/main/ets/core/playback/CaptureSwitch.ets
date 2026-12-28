/**
 * 同一只采集器的 start/stop 严格串行。手动结束后，即使恢复回调迟到也不会重新占用麦克风。
 * 外放暂停仅切换系统音频采集，不改变原有 VAD、常驻会话和订阅关系。
 */
export class CaptureSwitch {
  private start: () => Promise<void>;
  private stop: () => Promise<void>;
  private closed: boolean = false;
  private wanted: boolean = false;
  private open: boolean = false;
  private changing?: Promise<void>;

  constructor(start: () => Promise<void>, stop: () => Promise<void>) {
    this.start = start;
    this.stop = stop;
  }

  get accepting(): boolean { return this.open && this.wanted && !this.closed; }

  setPaused(paused: boolean): Promise<void> {
    this.wanted = !paused && !this.closed;
    if (this.changing) return this.changing;
    if (this.wanted === this.open) return Promise.resolve();
    const task = Promise.resolve().then(async (): Promise<void> => {
      try {
        while (this.wanted !== this.open) {
          const next = this.wanted;
          if (next) await this.start();
          else await this.stop();
          this.open = next;
        }
      } finally {
        this.changing = undefined;
      }
    });
    this.changing = task;
    return task;
  }

  /** 系统暂停了采集器，复用原有串行队列；外放暂停或用户已停止时不再启动。 */
  async resumeInterrupted(current: () => boolean): Promise<void> {
    while (this.changing) await this.changing;
    if (!current() || !this.accepting) return;
    this.open = false;
    await this.setPaused(false);
  }

  close(): Promise<void> {
    this.closed = true;
    return this.setPaused(true);
  }
}
