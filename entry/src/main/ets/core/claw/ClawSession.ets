import { common } from '@kit.AbilityKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { OfficialAccount } from '../official/OfficialAccount';
import { Opening, opening, renew, within } from '../link/LinkRules';
import { ClawAccess, elapsed } from './ClawAccess';
import { ClawBinding, ClawVault, remember } from './ClawVault';
import { ClawReply, ClawRequests } from './ClawRequests';
import { clawGuide } from './ClawLanguage';
import { MemoryReader } from './MemoryReader';
import { pairingCode } from './WeChatAttachment';
import { WeChatTransport } from './WeChatClient';
import { Incoming, WeChatFailure } from './WeChatWire';

export interface ClawView {
  phase: string;
  bound: boolean;
  message: string;
  until: number;
  latest: number;
  qr: string;
  code: string;
}

export function clawView(phase: string = 'idle', bound: boolean = false, message: string = ''): ClawView {
  return { phase: phase, bound: bound, message: message, until: 0, latest: 0, qr: '', code: '' };
}

export function failedReason(e: Error): string {
  return e instanceof WeChatFailure ? (e as WeChatFailure).reason : 'network';
}

function fatal(e: Error): boolean {
  return ['closed', 'expired', 'blocked', 'switch', 'locked', 'storage', 'timeout_pair',
    'window', 'host', 'verification'].includes(failedReason(e));
}

/** 每次主动打开都会新建一个会话。延迟返回的网络请求无法进入下一次会话。 */
export class ClawSession {
  private ctx: common.Context;
  private readonly vault: ClawVault;
  private readonly client: WeChatTransport;
  private readonly access: ClawAccess;
  private update: (state: ClawView) => void;
  private ended: (reason: string) => void;
  private stopped: boolean = false;
  private gate?: Opening;
  private timeout: number = 0;
  private timer: number = -1;
  private retryTimer: number = -1;
  private cancelWait?: () => void;
  private abortQuery?: () => void;
  private router: ClawRequests;
  private since: number = 0;
  private requestId: number = 0;

  constructor(ctx: common.Context, vault: ClawVault, client: WeChatTransport, a: OfficialAccount,
    binding: ClawBinding | undefined, update: (state: ClawView) => void, ended: (reason: string) => void) {
    this.ctx = ctx;
    this.vault = vault;
    this.client = client;
    this.access = new ClawAccess(a, binding?.account ?? '', binding?.supportId ?? a.wallet.supportId, () => this.checkWindow());
    this.update = update;
    this.ended = ended;
    this.router = this.newRouter();
  }

  private newRouter(): ClawRequests {
    const id = ++this.requestId;
    const reader = new MemoryReader(this.ctx, () => {
      this.access.check();
      if (id !== this.requestId) throw new WeChatFailure('closed');
    });
    return new ClawRequests(reader, () => Date.now(), () => elapsed());
  }

  close(): void {
    this.stopped = true;
    clearTimeout(this.timer);
    clearTimeout(this.retryTimer);
    this.cancelWait?.();
    this.abortQuery?.();
    this.router.cancelPending();
    this.client.cancel();
  }

  check(): void { this.access.check(); }

  private checkWindow(): void {
    if (this.stopped) throw new WeChatFailure('closed');
    if (this.gate && !within(this.gate, elapsed())) throw new WeChatFailure('window');
    if (!this.gate && this.timeout && this.timeout <= elapsed()) throw new WeChatFailure('timeout_pair');
  }

  private schedule(until: number): void {
    clearTimeout(this.timer);
    this.timeout = until;
    this.timer = setTimeout(() => {
      if (this.stopped) return;
      if (this.timeout > elapsed()) this.schedule(this.timeout);
      else this.ended(this.gate ? 'window' : 'timeout_pair');
    }, Math.max(1, until - elapsed()));
  }

  private async wait(ms: number): Promise<void> {
    await new Promise<void>((resolve: () => void) => {
      this.cancelWait = resolve;
      this.retryTimer = setTimeout(resolve, ms);
    });
    this.cancelWait = undefined;
    this.access.check();
  }

  private report(phase: string, qr: string = '', code: string = ''): void {
    this.access.check();
    const state = clawView(phase, this.vault.bound(), phase === 'retry' ? UiLanguage.text($r('app.string.ui_wx_again')) : '');
    state.qr = qr;
    state.code = code;
    state.until = this.timeout;
    state.latest = this.gate?.latest ?? 0;
    this.update(state);
  }

  private begin(): void {
    this.since = Date.now();
    this.gate = opening(elapsed());
    this.schedule(this.gate.until);
  }

  private save(b: ClawBinding): void {
    this.access.check();
    try { this.vault.save(b); } catch (_) { throw new WeChatFailure('storage'); }
  }

  private async send(b: ClawBinding, context: string, reply: ClawReply): Promise<void> {
    try {
      this.access.check();
      await this.client.send(b.login, context, reply, async () => { await this.access.verify(); this.access.check(); });
      this.access.check();
    } finally { reply.body?.fill(0); }
  }

  private async pair(): Promise<ClawBinding> {
    await this.access.verify();
    this.access.check();
    this.schedule(elapsed() + 180000);
    const login = await this.client.login((qr: string) => this.report('scan', qr));
    const account = await this.access.verify();
    this.access.check();
    const start = Date.now();
    const code = pairingCode();
    this.schedule(elapsed() + 300000);
    this.report('code', '', code);
    const b: ClawBinding = { login: login, account: account, supportId: this.access.supportId, cursor: '', handled: [] };
    let attempts = 0;
    while (!this.stopped) {
      await this.access.verify(false);
      this.access.check();
      const batch = await this.client.poll(login, b.cursor, start);
      this.access.check();
      b.cursor = batch.cursor;
      for (const m of batch.messages) {
        if (!remember(b, m.id)) continue;
        if (m.text === code) {
          await this.access.verify();
          this.save(b);
          this.begin();
          this.report('online');
          await this.send(b, m.context, { text: UiLanguage.text($r('app.string.ui_wx_done')) + '\n' + clawGuide() });
          return b;
        }
        if (++attempts >= 5) throw new WeChatFailure('expired');
      }
      await this.wait(500);
    }
    throw new WeChatFailure('closed');
  }

  private async respond(b: ClawBinding, message: Incoming): Promise<void> {
    this.report('working');
    let handled = false;
    let timer = -1;
    let reply: ClawReply;
    try {
      const timeout = new Promise<ClawReply>((resolve, reject) => {
        this.abortQuery = () => { reject(new WeChatFailure('closed')); };
        timer = setTimeout(() => reject(new WeChatFailure('query_timeout')), 180000);
      });
      reply = await Promise.race([this.router.handle(message.text, message.time), timeout]);
      handled = true;
    } catch (e) {
      if (fatal(e as Error)) throw e as Error;
      this.router = this.newRouter();
      reply = { text: failedReason(e as Error) === 'query_timeout' ? UiLanguage.text($r('app.string.ui_wx_slow')) : UiLanguage.text($r('app.string.ui_wx_failed')) };
    } finally {
      clearTimeout(timer);
      this.abortQuery = undefined;
    }
    this.access.check();
    if (reply.disconnect) {
      await this.access.verify();
      this.access.check();
      this.ended('unpair');
      return;
    }
    try {
      await this.send(b, message.context, reply);
      this.router.delivered();
      if (handled && this.gate && renew(this.gate, elapsed())) this.schedule(this.gate.until);
      this.report('online');
    } catch (e) {
      this.router.cancelPending();
      throw e as Error;
    }
  }

  private async listen(b: ClawBinding): Promise<void> {
    let backoff = 2000;
    while (!this.stopped) {
      try {
        await this.access.verify(false);
        this.report('online');
        const batch = await this.client.poll(b.login, b.cursor, this.since);
        this.access.check();
        let first = true;
        for (const m of batch.messages) {
          this.access.check();
          if (m.time < this.since || b.handled.includes(m.id)) continue;
          await this.access.verify();
          this.access.check();
          if (!remember(b, m.id)) continue;
          // 后一条在前一条的确认提示发出前已经到达，不能作为确认。
          if (!first) this.router.cancelPending();
          first = false;
          this.save(b);
          await this.respond(b, m);
          this.access.check();
        }
        if (b.cursor !== batch.cursor) {
          b.cursor = batch.cursor;
          this.save(b);
        }
        backoff = 2000;
        await this.wait(500);
      } catch (e) {
        if (fatal(e as Error)) throw e as Error;
        this.router.cancelPending();
        this.report('retry');
        await this.wait(backoff);
        backoff = Math.min(60000, backoff * 2);
      }
    }
  }

  async run(binding?: ClawBinding): Promise<void> {
    try {
      this.report('checking');
      if (binding) this.begin();
      const b = binding ?? await this.pair();
      this.access.check();
      await this.listen(b);
    } catch (e) {
      if (!this.stopped) this.ended(failedReason(e as Error));
    }
  }
}
