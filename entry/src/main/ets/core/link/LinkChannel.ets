import { LinkKeys } from './LinkCrypto';
import { LinkPacks, LinkIndex } from './LinkPacks';
import { LinkSelection } from './LinkRules';
import { LinkFailure, LinkMessage, LinkTicket, RemoteLink } from './LinkWire';
import { LinkRelay, LinkTransfer } from './LinkRelay';

export interface LinkOwner {
  ticket: (force: boolean) => Promise<LinkTicket>;
  opened: () => boolean;
  announce: () => Promise<void>;
  waiting: () => string;
  keys: (id: string) => LinkKeys;
  permitted: (id: string, selection: LinkSelection) => boolean;
  selection: () => LinkSelection;
  connected: (online: boolean) => void;
  paired: (id: string, name: string, at: number) => void;
  progress: (index: LinkIndex, pack: string, fraction: number, done: boolean) => boolean;
  problem: (message: string) => void;
}

async function promptIndex(task: Promise<LinkIndex>): Promise<LinkIndex | undefined> {
  let timer: number = -1;
  try {
    const timeout = new Promise<LinkIndex | undefined>((resolve: (result?: LinkIndex) => void) => {
      timer = setTimeout(() => { resolve(undefined); }, 14000);
    });
    return await Promise.race([task, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

function reason(error: Error): string {
  if (error.message === 'link_storage') return 'storage';
  if (error.message === 'link_changed') return 'changed';
  if (error.message === 'link_network') return 'reset';
  if (error.message === 'link_gone' || error.message === 'link_range') return 'gone';
  return 'pack';
}

/** 通道只在用户这一次允许的窗口内存活，断线可以重连，窗口关闭后任何旧回调都无效。 */
export class LinkChannel {
  private readonly owner: LinkOwner;
  private readonly packs: LinkPacks;
  private readonly relay: LinkRelay;
  private readonly active = new Map<string, LinkTransfer>();
  private stream?: LinkTransfer;
  private reconnectTimer: number = -1;
  private renewTimer: number = -1;
  private checkTimer: number = -1;
  private reconnectMs: number = 1000;
  private stopped: boolean = false;

  constructor(owner: LinkOwner, relay: LinkRelay, packs: LinkPacks) {
    this.owner = owner;
    this.packs = packs;
    this.relay = relay;
  }

  private alive(): boolean {
    return !this.stopped && this.owner.opened();
  }

  private interrupt(): void {
    if (this.reconnectTimer >= 0) clearTimeout(this.reconnectTimer);
    if (this.renewTimer >= 0) clearTimeout(this.renewTimer);
    if (this.checkTimer >= 0) clearTimeout(this.checkTimer);
    this.checkTimer = -1;
    this.reconnectTimer = -1;
    this.renewTimer = -1;
    this.stream?.cancel();
    this.stream = undefined;
    this.active.forEach((job: LinkTransfer) => { job.cancel(); });
    this.active.clear();
  }

  stop(): void {
    this.stopped = true;
    this.interrupt();
    this.packs.clear();
  }

  start(reconnect: boolean = false): void {
    if (!this.alive()) return;
    this.interrupt();
    const stream = new LinkTransfer();
    this.stream = stream;
    this.connect(stream, reconnect).catch(() => {});
  }

  private async connect(stream: LinkTransfer, reconnect: boolean): Promise<void> {
    try {
      const t = await this.owner.ticket(reconnect);
      if (stream.cancelled || !this.alive()) return;
      if (reconnect) await this.owner.announce();
      if (stream.cancelled || !this.alive()) return;
      await this.relay.listen(t, stream, () => {
        if (!this.alive() || stream.cancelled) return;
        this.reconnectMs = 1000;
        this.owner.connected(true);
        this.checkLater(stream, t);
        this.recoverPair(t, stream).catch(() => {});
      }, (type: string, msg: LinkMessage) => {
        if (this.alive() && !stream.cancelled) this.handle(type, msg);
      });
    } catch (e) {
      if (!this.alive() || stream.cancelled) return;
      if (e instanceof LinkFailure && e.status === 401) {
        try { await this.owner.ticket(true); } catch (_) {}
      }
    }
    if (!this.alive() || stream.cancelled) return;
    this.interrupt();
    this.owner.connected(false);
    this.reconnectTimer = setTimeout(() => { this.start(true); }, this.reconnectMs);
    this.reconnectMs = Math.min(60000, this.reconnectMs * 2);
  }

  // 空闲时也刷新凭证。只更新连接清单，重新宣布开放会中断正在传输的分片。
  private checkLater(stream: LinkTransfer, synced: LinkTicket): void {
    if (!this.alive() || stream.cancelled) return;
    if (this.checkTimer >= 0) clearTimeout(this.checkTimer);
    this.checkTimer = setTimeout(() => {
      this.checkTimer = -1;
      if (!this.alive() || stream.cancelled) return;
      this.owner.ticket(false).then(async (fresh: LinkTicket) => {
        if (!this.alive() || stream.cancelled) return;
        if (fresh.ticket !== synced.ticket) await this.relay.links(fresh);
        this.checkLater(stream, fresh);
      }).catch(() => { this.checkLater(stream, synced); });
    }, 30000);
  }

  private async recoverPair(t: LinkTicket, stream: LinkTransfer): Promise<void> {
    const id = this.owner.waiting();
    if (!id) return;
    const row = (await this.relay.links(t)).find((r: RemoteLink): boolean => r.id === id && r.pairedAt > 0);
    if (row && !stream.cancelled && this.alive() && this.owner.waiting() === id) {
      this.owner.paired(id, row.name, row.pairedAt);
    }
  }

  private handle(type: string, msg: LinkMessage): void {
    if (type === 'paired') {
      this.owner.paired(msg.link, msg.name, Date.now());
      return;
    }
    if (type === 'cancel') {
      this.active.get(msg.job)?.cancel();
      this.active.delete(msg.job);
      return;
    }
    if (type !== 'job' || this.active.has(msg.job)) return;
    if (this.active.size >= 8) {
      this.fail(msg.job, 'slow').catch(() => {});
      return;
    }
    const job = new LinkTransfer();
    this.active.set(msg.job, job);
    this.run(msg, job).catch(() => {});
  }

  private async fail(id: string, why: string): Promise<void> {
    const ticket = await this.owner.ticket(false);
    if (this.alive()) await this.relay.fail(ticket, id, why);
  }

  private async run(msg: LinkMessage, job: LinkTransfer): Promise<void> {
    try {
      const selection = this.owner.selection();
      const permitted = (): boolean => this.alive() && this.owner.permitted(msg.link, selection);
      if (!permitted()) throw new Error('link_gone');
      const keys = this.owner.keys(msg.link);
      let index = msg.kind === 'updates' ? undefined : this.packs.current(msg.link, selection);
      if (!index) index = await promptIndex(this.packs.prepare(msg.link, keys, selection, permitted));
      if (!index) {
        if (!job.cancelled && permitted()) await this.fail(msg.job, 'slow');
        return;
      }
      job.check();
      if (!permitted()) throw new Error('link_changed');
      const latest: LinkIndex = index;
      const payload = this.packs.payload(latest, msg.pack, keys);
      const ticket = await this.owner.ticket(false);
      let last = -1;
      await this.relay.upload(ticket, msg.job, payload, msg.offset, job, (sent: number, size: number) => {
        if (!permitted()) throw new Error('link_changed');
        const fraction = sent / size;
        if (fraction - last >= 0.01 && sent < size) {
          this.owner.progress(latest, msg.pack, fraction, false);
          last = fraction;
        }
      });
      if (permitted() && !job.cancelled && this.owner.progress(latest, msg.pack, 1, true)) this.renewWhenIdle();
    } catch (e) {
      if (job.cancelled || !this.alive()) return;
      const why = reason(e as Error);
      if (why === 'storage' || (e as Error).message === 'link_size') this.owner.problem((e as Error).message);
      if (e instanceof LinkFailure && e.status === 401) {
        try { await this.owner.ticket(true); } catch (_) {}
      }
      if (!job.cancelled && this.alive()) await this.fail(msg.job, why);
    } finally {
      if (this.active.get(msg.job) === job) this.active.delete(msg.job);
    }
  }

  private renewWhenIdle(): void {
    if (this.renewTimer >= 0) clearTimeout(this.renewTimer);
    this.renewTimer = setTimeout(() => {
      if (!this.alive()) return;
      if (this.active.size) this.renewWhenIdle();
      else this.owner.announce().catch(() => { if (this.alive()) this.start(true); });
    }, 1500);
  }
}
