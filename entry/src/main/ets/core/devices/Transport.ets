export interface RecorderTransport {
  limit: number;
  connected: boolean;
  notify(uuid: string, receive: (packet: Uint8Array) => void): Promise<void>;
  write(uuid: string, bytes: Uint8Array, response: boolean): Promise<void>;
  onClose(handler: () => void): void;
  close(): void;
}

export function bounded<T>(work: Promise<T>, ms: number, code: string = 'card_timeout'): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(code)), ms);
    work.then((value: T) => {
      clearTimeout(timer);
      resolve(value);
    }).catch((e: Error) => {
      clearTimeout(timer);
      reject(e);
    });
  });
}

/** 每个通知通道一个消费者。未读完的数据到达上限时整次传输失败，绝不交付缺包的录音。 */
export class Mailbox<T> {
  private items: T[] = [];
  private error: string = '';
  private finish?: (item: T) => void;
  private fail?: (e: Error) => void;
  private timer: number = -1;
  private capacity: number;

  constructor(capacity: number = 512) {
    this.capacity = capacity;
  }

  push(item: T): void {
    if (this.error) return;
    const finish = this.finish;
    if (finish) {
      this.settle();
      finish(item);
    } else if (this.items.length >= this.capacity) this.close('card_overflow');
    else this.items.push(item);
  }

  private settle(): void {
    if (this.timer !== -1) clearTimeout(this.timer);
    this.timer = -1;
    this.finish = undefined;
    this.fail = undefined;
  }

  close(code: string = 'card_disconnected'): void {
    if (this.error) return;
    this.error = code;
    this.items = [];
    const fail = this.fail;
    this.settle();
    if (fail) fail(new Error(code));
  }

  clear(): void { this.items = []; }

  async receive(ms: number): Promise<T> {
    if (this.error) throw new Error(this.error);
    if (this.finish) throw new Error('card_busy');
    if (this.items.length) return this.items.shift() as T;
    if (ms <= 0) throw new Error('card_timeout');
    return new Promise<T>((resolve, reject) => {
      this.finish = resolve;
      this.fail = reject;
      this.timer = setTimeout(() => {
        this.settle();
        reject(new Error('card_timeout'));
      }, ms);
    });
  }

  async until(ms: number, matches: (item: T) => boolean): Promise<T> {
    const due = Date.now() + ms;
    while (true) {
      const result = await this.receive(due - Date.now());
      if (matches(result)) return result;
      if (Date.now() >= due) throw new Error('card_timeout');
    }
  }
}

export function bytesJoin(a: Uint8Array, b: Uint8Array): Uint8Array {
  const joined = new Uint8Array(a.length + b.length);
  joined.set(a);
  joined.set(b, a.length);
  return joined;
}

export function little(b: Uint8Array, start: number, count: number): number {
  if (start < 0 || count < 1 || count > 6 || start + count > b.length) throw new Error('card_frame');
  let value = 0;
  for (let i = start + count - 1; i >= start; i--) value = value * 256 + b[i];
  return value;
}

export function leBytes(value: number, count: number): Uint8Array {
  if (value < 0 || !Number.isSafeInteger(value) || count > 6 || count < 1 || value >= Math.pow(256, count)) {
    throw new Error('card_frame');
  }
  const bytes = new Uint8Array(count);
  for (let i = 0; i < count; i++) {
    bytes[i] = value & 255;
    value = Math.floor(value / 256);
  }
  return bytes;
}
