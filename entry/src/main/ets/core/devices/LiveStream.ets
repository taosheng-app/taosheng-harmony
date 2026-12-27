import { newRecorderDecoder, RecorderDecode } from 'libtaoaac.so';
import { BEAN, SONI, SavedRecorder } from './Discovery';
import { RecorderDriver } from './RecorderDriver';
import { SoniDriver, SoniEvents } from './SoniDriver';
import { SoniFrame, scStart, scText } from './SoniProtocol';
import { BeanDriver, BeanListener } from './BeanDriver';
import { bounded } from './Transport';
import { liveKey } from './LiveLedger';
import { LiveOrigin } from './LiveOrigin';

export interface CardInput {
  cardSamples(samples: Float32Array, origin: LiveOrigin): boolean;
  cardEnded(): void;
}

export interface LiveHooks {
  state: (state: string) => void;
  hold: (value: boolean) => void;
}

let nextStream = 0;

/** Owns one subscription and one decoder. A different stream never shares decoder prediction or sample offsets. */
export class LiveStream implements SoniEvents, BeanListener {
  stopped: boolean = false;
  private item: SavedRecorder;
  private driver: RecorderDriver;
  private input: CardInput;
  private hooks: LiveHooks;
  private decoder?: RecorderDecode;
  private task?: Promise<void>;
  private timer: number = -1;
  private stream: number = ++nextStream;
  private lastPacket: number = 0;
  private heard: boolean = false;
  private silent: number = 0;
  private state: string = '';
  private waitingName: boolean = false;
  private requested: boolean = false;
  private held: boolean = false;
  private owned: string = '';
  private file: string = '';
  private key: string = '';
  private index: number = 0;
  private listenOnly: boolean = false;
  private closing: boolean = false;
  private detached: boolean = false;
  private sentStop: boolean = false;

  constructor(item: SavedRecorder, driver: RecorderDriver, input: CardInput, hooks: LiveHooks) {
    this.item = item;
    this.driver = driver;
    this.input = input;
    this.hooks = hooks;
    this.held = !!item.held;
  }

  private show(state: string): void {
    if (state === this.state) return;
    if (this.state === 'active') this.input.cardEnded();
    this.state = state;
    this.hooks.state(state);
  }

  detach(): void {
    this.detached = true;
    this.show('');
  }

  canResume(): boolean { return this.sentStop && !this.held && !this.detached; }

  async start(allowStart: () => boolean): Promise<void> {
    if (this.stopped || this.timer !== -1) throw new Error('card_busy');
    this.show('waiting');
    this.timer = setInterval(() => this.tick(Date.now()), 500);
    if (this.item.kind === BEAN) {
      this.pollBean();
      return;
    }
    if (this.item.kind !== SONI) throw new Error('card_type');
    const soni = this.driver as SoniDriver;
    soni.events = this;
    const state = await soni.readState();
    if (this.stopped) return;
    if (state === 'paused' || this.held) {
      this.show('held');
    }
    if (state === 'recording') this.changed('recording');
    if (allowStart() && state === 'stopped' && !this.held && !this.listenOnly) {
      this.waitingName = true;
      this.requested = true;
      await soni.audioCommand(0);
    }
  }

  private pollBean(): void {
    if (this.stopped || this.task || !this.driver.link.connected) return;
    const driver = this.driver as BeanDriver;
    this.task = driver.stream(this).then(() => {
      if (!this.stopped) this.show('waiting');
    }).catch(() => {
      if (!this.stopped) this.show('lost');
    }).finally(() => {
      this.task = undefined;
      this.resetDecoder();
      this.lastPacket = Date.now();
    });
  }

  tick(now: number): void {
    if (this.stopped) return;
    if (!this.driver.link.connected) {
      this.disconnected();
      return;
    }
    const elapsed = now - this.lastPacket;
    if (this.state === 'active' && (elapsed >= 1500 || elapsed < 0)) {
      this.show('lost');
      this.discontinuity();
      this.heard = false;
    }
    if (this.item.kind === BEAN && !this.task && (elapsed >= 6000 || elapsed < 0)) this.pollBean();
  }

  private resetDecoder(): void {
    const decoder = this.decoder;
    this.decoder = undefined;
    if (decoder) {
      try { decoder(); } catch (_) {}
    }
    this.stream = ++nextStream;
    this.heard = false;
    this.silent = 0;
  }

  private pcm(packet: Uint8Array, from: number): void {
    if (this.stopped || this.closing || this.detached) return;
    this.lastPacket = Date.now();
    if (!this.decoder) this.decoder = newRecorderDecoder();
    const samples = this.decoder(packet.slice().buffer as ArrayBuffer);
    if (!samples || samples.length !== 320) throw new Error('card_decode');
    let voice = false;
    for (let i = 0; i < samples.length; i++) {
      if (!Number.isFinite(samples[i])) throw new Error('card_decode');
      if (Math.abs(samples[i]) >= 1 / 32768) voice = true;
    }
    this.silent = voice ? 0 : this.silent + samples.length;
    if (this.silent >= 6 * 16000) throw new Error('card_decode');
    if (voice) this.heard = true;
    if (!this.heard) return;
    const origin: LiveOrigin = { kind: this.item.kind, key: this.key, from: from, stream: this.stream };
    if (this.input.cardSamples(samples, origin)) this.show('active');
    else this.show('waiting');
  }

  /** 录音豆的完整数据包自带文件和序号，不根据手机收到通知的时刻推算覆盖。 */
  packet(name: string, sequence: number, data: Uint8Array): void {
    if (this.stopped || this.item.kind !== BEAN) return;
    if (this.file !== name) {
      this.resetDecoder();
      this.file = name;
      this.key = liveKey(this.item, name);
      this.index = -1;
    }
    if (sequence <= this.index) return;
    this.index = sequence;
    this.pcm(data, sequence * 320);
  }

  private changed(state: string, button: boolean = false): void {
    if (this.stopped) return;
    this.driver.status.state = state;
    const hold = state !== 'recording';
    if (hold && this.sentStop && !button) return;
    if (this.held !== hold) {
      this.held = hold;
      this.hooks.hold(hold);
    }
    if (hold) {
      this.owned = '';
      this.requested = false;
      this.waitingName = false;
      this.discontinuity();
      this.resetDecoder();
      this.show('held');
    } else if (this.state === 'held') {
      this.show('waiting');
    }
  }

  button(key: number): void {
    if (this.stopped) return;
    if (key === 1 || key === 7) {
      this.listenOnly = true;
      this.owned = '';
      this.waitingName = false;
      this.discontinuity();
      this.changed('recording');
    } else if (key === 3 || key === 5) this.changed(key === 3 ? 'stopped' : 'paused', true);
  }

  discontinuity(): void { this.key = ''; }

  audio(frame: SoniFrame): void {
    if (this.stopped || this.item.kind !== SONI || (this.closing && frame.command === 1)) return;
    if (frame.command === 4) {
      const state = frame.body[0];
      if (state === 0) this.changed('recording');
      else if (state === 1 || state === 2) this.changed(state === 1 ? 'paused' : 'stopped');
      return;
    }
    if (this.held) return;
    if (frame.command === 0) {
      this.listenOnly = true;
      const name = scText(frame.body);
      const now = Date.now();
      const claimed = this.waitingName && name.length > 0 && name.length <= 128 && !/[\\/\x00-\x1f]/.test(name);
      this.owned = claimed ? name : '';
      this.file = this.owned;
      this.waitingName = false;
      this.key = claimed && !frame.discontinuous && Math.abs(scStart(name, now) - now) <= 5000 ?
        liveKey(this.item, name) : '';
      this.index = 0;
      this.resetDecoder();
      this.changed('recording');
    } else if (frame.command === 1) {
      const body = frame.body;
      this.listenOnly = true;
      if (frame.discontinuous || this.waitingName) this.discontinuity();
      this.waitingName = false;
      try {
        if (!body.length || body.length % 40 !== 0) throw new Error('card_frame');
        this.changed('recording');
        for (let i = 0; i < body.length; i += 40) {
          this.pcm(body.subarray(i, i + 40), this.index++ * 320);
        }
      } catch (_) {
        this.discontinuity();
        this.resetDecoder();
        this.show('lost');
      }
    }
  }

  disconnected(): void {
    if (this.stopped) return;
    this.owned = '';
    this.show(this.requested ? 'unconfirmed' : 'lost');
    this.finish();
  }

  private finish(): void {
    this.stopped = true;
    this.resetDecoder();
    if (this.timer !== -1) clearInterval(this.timer);
    this.timer = -1;
    if (this.item.kind === SONI) (this.driver as SoniDriver).events = undefined;
  }

  private async stopOwned(driver: SoniDriver, owned: string): Promise<boolean> {
    const state = await driver.readState();
    if (state !== 'recording') return state === 'stopped' || state === 'paused';
    const name = await driver.current(state);
    if (!name || this.stopped || this.owned !== owned || name !== owned || driver.status.state !== 'recording') {
      return false;
    }
    this.sentStop = true;
    try { await driver.audioCommand(2); }
    catch (e) {
      this.sentStop = false;
      throw e as Error;
    }
    return true;
  }

  async close(): Promise<void> {
    if (this.stopped || this.closing) return;
    this.closing = true;
    this.show('');
    if (this.item.kind === BEAN) {
      this.finish();
      if (this.task) {
        (this.driver as BeanDriver).interruptStream();
        try { await bounded(this.task, 2500); } catch (_) { this.driver.link.close(); }
      }
      return;
    }
    const driver = this.driver as SoniDriver;
    try {
      // Leave button notifications attached until the last ownership check.
      if (this.owned && driver.link.connected) {
        if (!await bounded(this.stopOwned(driver, this.owned), 2500)) this.show('unconfirmed');
      } else if (this.requested && !this.held) this.show('unconfirmed');
    } catch (_) {
      this.sentStop = false;
      this.show('unconfirmed');
      driver.link.close();
    } finally {
      this.finish();
    }
  }
}
