/** 启动、暂停、定时恢复串行执行，防止上一轮 stopped 关闭新会话。 */
export class CaptureTransitions {
  private tail: Promise<void> = Promise.resolve();
  private ack?: (stopped: boolean) => void;
  private timer: number = -1;

  run(work: () => Promise<void>): Promise<void> {
    const next = this.tail.then(work);
    this.tail = next.catch((): void => {});
    return next;
  }

  waitForStop(ms: number = 5000): Promise<boolean> {
    this.finish(false);
    return new Promise<boolean>((resolve: (ok: boolean) => void) => {
      this.ack = resolve;
      this.timer = setTimeout(() => { this.finish(false); }, ms);
    });
  }

  finish(stopped: boolean): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    const done = this.ack;
    this.ack = undefined;
    if (done) {
      done(stopped);
    }
  }
}
