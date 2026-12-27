import { Modules, Part } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { OfficialAccount } from '../official/OfficialAccount';
import { LinkKeys, linkId, linkKeys, makeCode } from './LinkCrypto';
import { LinkSelection, LinkRange, LinkShares, Opening, MINUTE_MS, linkDay, opening, renew, validRange,
  validShares, within } from './LinkRules';
import { availableShares } from './LinkDocuments';
import { LinkVault } from './LinkVault';
import { LinkRelay } from './LinkRelay';
import { LinkChannel, LinkOwner } from './LinkChannel';
import { LinkPacks, LinkIndex } from './LinkPacks';
import { LinkTicket, readTicket } from './LinkWire';
import { AgentProgress, LinkState, emptyLinkState, listAgents, publishProgress } from './LinkState';

interface Pending {
  id: string;
  code: string;
  address: string;
  until: number;
}

export interface PairText {
  address: string;
  code: string;
  keys: LinkKeys;
}

/** 只有主动开放才启动数据通道。前台刷新只检查已有连接和待处理的读取请求。 */
export class AgentLink {
  private static shared?: AgentLink;
  private readonly ctx: common.Context;
  private readonly account: OfficialAccount;
  private readonly vault: LinkVault;
  private readonly relay: LinkRelay;
  private readonly packs: LinkPacks;
  private owner: string = '';
  private identity: number = -1;
  private revision: number = 0;
  private change: number = 0;
  private access: string = 'unknown';
  private limit: number = 5;
  private busy: boolean = false;
  private live: boolean = false;
  private lastCheck: number = 0;
  private timer: number = -1;
  private gate?: Opening;
  private pending?: Pending;
  private channel?: LinkChannel;
  private ticket?: LinkTicket;
  private issuance?: Promise<LinkTicket>;
  private queue: Promise<void> = Promise.resolve();
  private permittedScope: string = '';
  private problem: string = '';
  private readonly progress = new Map<string, AgentProgress>();

  static get(ctx: common.Context): AgentLink {
    if (!AgentLink.shared) AgentLink.shared = new AgentLink(ctx.getApplicationContext());
    return AgentLink.shared;
  }

  static shutdown(): void {
    try { AgentLink.shared?.close(); } finally { AgentLink.shared = undefined; }
  }

  static current(): AgentLink | undefined { return AgentLink.shared; }

  static async foreground(ctx: common.Context): Promise<void> {
    if (!Modules.has(Part.Agent)) return;
    const account = OfficialAccount.get(ctx);
    if (!AgentLink.shared && (!account.accepted || !account.wallet.features.includes('agentLink'))) return;
    const agent = AgentLink.get(ctx);
    agent.verifyOwner();
    if (agent.gate) {
      agent.tick();
      if (agent.gate && !agent.live) agent.channel?.start(true);
      else if (agent.gate && !agent.busy) await agent.refresh(false);
    }
    if (!agent.active() || agent.busy || agent.gate || !agent.owner) return;
    if (!agent.vault.rows(agent.owner).length && !agent.vault.pendingRemoval(agent.owner).length) return;
    const now = Date.now();
    if (now >= agent.lastCheck && now - agent.lastCheck < 30000) return;
    await agent.refresh(false);
  }

  constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.account = OfficialAccount.get(ctx);
    this.vault = new LinkVault(ctx);
    this.relay = new LinkRelay();
    this.packs = new LinkPacks(ctx);
    this.owner = this.account.wallet.supportId;
    this.identity = this.account.version;
  }

  private notify(): void {
    AppStorage.setOrCreate<number>('agentLinkRefresh', ++this.change);
  }

  private active(): boolean {
    return !!this.owner && this.account.accepted && this.account.version === this.identity &&
      this.account.wallet.supportId === this.owner && this.account.wallet.features.includes('agentLink') &&
      !this.account.removed && !this.account.moved;
  }

  private verifyOwner(): void {
    if (this.identity === this.account.version && this.owner === this.account.wallet.supportId && this.active()) return;
    if (this.channel || this.pending || this.gate || this.ticket || this.issuance ||
      this.identity !== this.account.version || this.owner !== this.account.wallet.supportId) {
      this.stop(false);
      this.ticket = undefined;
      this.issuance = undefined;
      this.progress.clear();
      this.owner = this.account.wallet.supportId;
      this.identity = this.account.version;
      this.access = 'unknown';
      this.lastCheck = 0;
      this.problem = '';
      this.notify();
    }
  }

  selection(): LinkSelection {
    return { requested: this.vault.requested(this.owner), range: this.vault.range(this.owner), available: availableShares(this.ctx) };
  }

  state(): LinkState {
    this.verifyOwner();
    const state = emptyLinkState();
    state.selection = this.selection();
    state.active = this.active();
    state.ready = this.account.accepted && !!this.owner;
    if (!state.active) return state;
    state.access = this.access;
    state.maxLinks = this.limit;
    state.online = this.live;
    state.problem = this.problem;
    const now = Date.now();
    if (this.gate && within(this.gate, now)) {
      state.opening = this.gate;
      state.remaining = Math.max(0, this.gate.until - now);
      if (this.pending) state.pending = { id: this.pending.id, expiresAt: this.pending.until };
    }
    listAgents(state, this.vault.rows(this.owner), this.progress, now);
    return state;
  }

  private async action(operation: () => Promise<void>): Promise<void> {
    if (this.busy) throw new Error('link_busy');
    this.busy = true;
    this.problem = '';
    try {
      this.verifyOwner();
      await operation();
    } finally {
      this.busy = false;
      this.notify();
    }
  }

  private guard(revision: number): void {
    if (revision !== this.revision || !this.active()) throw new Error('link_changed');
  }

  private async issue(version: number): Promise<LinkTicket> {
    this.guard(version);
    const raw = await this.account.api.request({ path: '/v1/link/ticket', body: '{}' });
    this.guard(version);
    const next = readTicket(raw);
    this.access = next.access;
    this.limit = next.maxLinks;
    if (next.access !== 'member' || next.expiresAt <= Date.now()) {
      this.ticket = undefined;
      if (this.gate) this.stop(false);
      this.notify();
      throw new Error('link_membership');
    }
    this.ticket = next;
    return next;
  }

  private async obtain(force: boolean = false): Promise<LinkTicket> {
    if (!this.active()) throw new Error('link_unavailable');
    if (!force && this.ticket && this.ticket.expiresAt > Date.now() + MINUTE_MS) return this.ticket;
    if (this.issuance) return this.issuance;
    const result = this.issue(this.revision);
    this.issuance = result;
    try { return await result; }
    finally { if (this.issuance === result) this.issuance = undefined; }
  }

  private async flush(ticket: LinkTicket, owner: string): Promise<void> {
    for (const id of this.vault.pendingRemoval(owner)) {
      if (this.owner !== owner || !this.active()) return;
      await this.relay.remove(ticket, id);
      this.vault.markRemoved(owner, id);
    }
  }

  async refresh(wallet: boolean = true): Promise<void> {
    if (!Modules.has(Part.Agent)) return;
    await this.action(async () => {
      if (wallet && this.account.consent) await this.account.reconcile();
      this.verifyOwner();
      if (!this.active()) return;
      const version = this.revision;
      this.lastCheck = Date.now();
      try {
        const t = await this.obtain(true);
        this.guard(version);
        await this.flush(t, this.owner);
        this.guard(version);
        const waiting = this.pending?.id ?? '';
        const rows = await this.relay.links(t);
        this.guard(version);
        this.vault.merge(this.owner, rows, waiting);
        if (waiting && this.vault.find(this.owner, waiting)?.pairedAt) this.pending = undefined;
        if (this.gate?.link && !this.vault.find(this.owner, this.gate.link)) this.close();
        await this.flush(t, this.owner);
      } catch (e) {
        if ((e as Error).message === 'link_membership') return;
        if (this.revision === version && !this.gate) this.access = 'unknown';
        throw e as Error;
      }
    });
  }

  private control(operation: () => Promise<void>): Promise<void> {
    const next = this.queue.then(operation);
    this.queue = next.catch(() => {});
    return next;
  }

  private canRead(version: number): boolean {
    return this.revision === version && !!this.gate && this.active() && this.access === 'member' &&
      !!this.ticket && this.ticket.memberUntil > Date.now() && within(this.gate, Date.now()) &&
      this.permittedScope === JSON.stringify(this.selection());
  }

  private announce(version: number): Promise<void> {
    return this.control(async () => {
      if (!this.canRead(version)) throw new Error('link_changed');
      const t = await this.obtain();
      if (!this.canRead(version)) throw new Error('link_changed');
      await this.relay.announce(t, this.gate);
    });
  }

  private tick(): void {
    if (!this.gate) return;
    if (!this.canRead(this.revision) || (this.pending && this.pending.until <= Date.now())) {
      try { this.close(); }
      catch (_) { this.problem = 'link_storage'; this.notify(); }
      return;
    }
    this.notify();
  }

  private callbacks(version: number): LinkOwner {
    return {
      ticket: (force: boolean): Promise<LinkTicket> => {
        this.guard(version);
        return this.obtain(force);
      },
      opened: (): boolean => this.canRead(version),
      announce: (): Promise<void> => this.announce(version),
      waiting: (): string => this.pending?.id ?? '',
      keys: (id: string): LinkKeys => {
        this.guard(version);
        return this.vault.keys(this.owner, id);
      },
      selection: (): LinkSelection => this.selection(),
      permitted: (id: string, scope: LinkSelection): boolean => this.canRead(version) &&
        (!this.gate?.link || this.gate.link === id) && !!this.vault.find(this.owner, id)?.pairedAt &&
        this.permittedScope === JSON.stringify(scope),
      paired: (id: string, name: string, at: number) => {
        if (!this.canRead(version) || this.pending?.id !== id) return;
        this.vault.paired(this.owner, id, name, at);
        this.pending = undefined;
        this.notify();
      },
      connected: (online: boolean) => {
        if (version !== this.revision) return;
        this.live = online;
        this.notify();
      },
      progress: (index: LinkIndex, pack: string, fraction: number, done: boolean): boolean => {
        if (!this.canRead(version) || !this.gate) return false;
        const row = this.vault.find(this.owner, index.link);
        if (!row?.pairedAt || (this.gate.link && this.gate.link !== row.id)) return false;
        const now = Date.now();
        const status = publishProgress(row, index, pack, fraction, done, now);
        if (status) this.progress.set(row.id, status);
        else this.progress.delete(row.id);
        if (done) this.vault.save();
        const extend = done && renew(this.gate, now);
        this.problem = '';
        this.notify();
        return extend;
      },
      problem: (code: string) => {
        if (version !== this.revision) return;
        this.problem = code;
        this.notify();
      }
    };
  }

  private async begin(gate: Opening): Promise<void> {
    const version = this.revision;
    this.gate = gate;
    this.permittedScope = JSON.stringify(this.selection());
    const channel = new LinkChannel(this.callbacks(version), this.relay, this.packs);
    this.channel = channel;
    try {
      await this.announce(version);
      this.guard(version);
      if (!this.canRead(version)) throw new Error('link_changed');
      this.timer = setInterval(() => { this.tick(); }, 2000);
      channel.start();
    } catch (e) {
      if (version === this.revision) this.stop(true);
      throw e as Error;
    }
  }

  // 对话框显示后，账号、范围或收件人有变化时不得沿用先前的确认。
  review(id: string = ''): string {
    const rows = this.vault.rows(this.owner).filter(row => row.pairedAt && (!id || row.id === id));
    const names = rows.map(row => row.id + '/' + row.name).sort();
    return JSON.stringify([this.owner, String(this.identity), JSON.stringify(this.selection()), JSON.stringify(names)]);
  }

  private checked(expected: string, id: string = ''): void {
    if (expected && expected !== this.review(id)) throw new Error('link_review');
  }

  async prepare(expected: string = ''): Promise<void> {
    await this.action(async () => {
      const version = this.revision;
      const owner = this.owner;
      const ticket = await this.obtain(true);
      this.guard(version);
      this.checked(expected);
      if (this.pending) throw new Error('link_busy');
      if (this.vault.rows(owner).length >= ticket.maxLinks) throw new Error('link_limit');
      const id = linkId();
      const code = makeCode();
      this.vault.create(owner, id, linkKeys());
      try {
        await this.relay.register(ticket, id, code);
        this.guard(version);
        this.checked(expected);
        const previous = this.gate;
        this.stop(false);
        const gate = opening(Date.now(), id);
        if (previous && within(previous, Date.now())) {
          gate.latest = previous.latest;
          gate.until = Math.min(gate.until, gate.latest);
        }
        this.pending = { id: id, address: ticket.public + '/' + id, code: code, until: gate.until };
        await this.begin(gate);
      } catch (e) {
        this.vault.forget(owner, id);
        this.flush(ticket, owner).catch(() => {});
        throw e as Error;
      }
    });
  }

  pairing(): PairText {
    if (!this.pending || !this.canRead(this.revision) || Date.now() >= this.pending.until) throw new Error('link_changed');
    const p = this.pending;
    return { address: p.address, code: p.code, keys: this.vault.keys(this.owner, p.id) };
  }

  async open(id: string = '', expected: string = ''): Promise<void> {
    await this.action(async () => {
      const version = this.revision;
      const t = await this.obtain(true);
      this.guard(version);
      const rows = await this.relay.links(t);
      this.guard(version);
      this.vault.merge(this.owner, rows, this.pending?.id ?? '');
      const allowed = this.vault.rows(this.owner).some(row => row.pairedAt > 0 && (!id || id === row.id));
      if (!allowed) throw new Error('link_gone');
      this.checked(expected, id);
      const gate = opening(Date.now(), id, this.gate);
      this.stop(false);
      await this.begin(gate);
      this.flush(t, this.owner).catch(() => {});
    });
  }

  private stop(remote: boolean): void {
    const owner = this.owner;
    const t = this.ticket;
    const pending = this.pending;
    const gate = this.gate;
    this.revision++;
    this.issuance = undefined;
    this.live = false;
    this.gate = undefined;
    this.pending = undefined;
    if (this.timer >= 0) clearInterval(this.timer);
    this.timer = -1;
    this.channel?.stop();
    this.channel = undefined;
    if (pending) this.vault.forget(owner, pending.id);
    if (remote && gate && t) {
      const version = this.revision;
      this.control(async () => {
        if (this.gate || this.owner !== owner || this.revision !== version || !this.active()) return;
        const ticket = t.expiresAt > Date.now() ? t : await this.obtain(true);
        if (this.gate || this.owner !== owner || this.revision !== version) return;
        await this.relay.announce(ticket);
        await this.flush(ticket, owner);
      }).catch(() => {});
    }
  }

  close(): void {
    const gate = this.gate;
    this.stop(true);
    if (gate) {
      const until = Date.now() + 2 * MINUTE_MS;
      for (const row of this.vault.rows(this.owner)) {
        if (!gate.link || row.id === gate.link) row.dismissedUntil = Math.max(row.dismissedUntil, until);
      }
      this.vault.save();
    }
    this.notify();
  }

  select(shares: LinkShares, range: LinkRange): void {
    this.verifyOwner();
    if (!this.active()) throw new Error('link_unavailable');
    if (!validShares(shares) || !validRange(range) || (range.since && range.since > linkDay(Date.now()))) {
      throw new Error('link_scope');
    }
    if (this.gate || this.busy) this.close();
    this.vault.select(this.owner, shares, range);
    this.progress.clear();
    this.notify();
  }

  dismiss(id: string): void {
    this.verifyOwner();
    const row = this.vault.find(this.owner, id);
    if (!row) return;
    row.dismissedUntil = Date.now() + 30 * MINUTE_MS;
    this.vault.save();
    this.notify();
  }

  async disconnect(id: string): Promise<void> {
    this.verifyOwner();
    const owner = this.owner;
    if (!this.vault.find(owner, id)) return;
    this.close();
    this.vault.forget(owner, id);
    this.progress.delete(id);
    this.notify();
    try {
      const t = await this.obtain();
      await this.flush(t, owner);
    } catch (_) {
      this.problem = 'link_removal';
      this.notify();
    }
  }
}
