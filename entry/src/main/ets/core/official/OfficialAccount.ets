import { Modules, Part } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { DeviceFiles } from './DeviceFiles';
import { OfficialSession } from './OfficialSession';
import { ServiceFailure, ServiceNotice } from './OfficialWire';
import { Disclosure, TrialInfo, disclosure, notices, purposeGroup, trialInfo } from './ServiceInfo';
import { AccountLedger } from './AccountLedger';
import { Checkout, StoreView, emptyStore, readCatalog } from './Checkout';
import { Binding, MiniCode, Toolbox } from './Toolbox';
import { AccountRecovery, ChangedCode, redeemCode } from './AccountRecovery';
import { Wallet, blankWallet, readWallet, settledWallet, validWallet } from './Wallet';

interface LocalAccount {
  consent: string;
  removed: boolean;
  moved?: boolean;
  asrCap?: number;
  wallet: Wallet;
  dismissed: string[];
  purposes: string[];
  paused?: string[];
}

function initial(): LocalAccount {
  return { consent: '', removed: false, wallet: blankWallet(), dismissed: [], purposes: [] };
}

/** 服务身份、账户和模型选择相互独立，切换购买渠道无需变更任何一个。 */
export class OfficialAccount {
  private static shared: OfficialAccount | undefined = undefined;
  readonly api: OfficialSession;
  readonly recovery: AccountRecovery;
  readonly ledger: AccountLedger;
  private readonly files: DeviceFiles;
  private readonly box: Toolbox;
  private readonly checkout: Checkout;
  private state: LocalAccount;
  private generation: number = 0;
  private changing: boolean = false;
  private syncing: boolean = false;
  private catalogNotices: ServiceNotice[] = [];
  private sale: StoreView = emptyStore();
  private shown?: Disclosure;

  static get(ctx: common.Context): OfficialAccount {
    if (!OfficialAccount.shared) OfficialAccount.shared = new OfficialAccount(ctx.getApplicationContext());
    return OfficialAccount.shared;
  }

  constructor(ctx: common.Context, checkout: Checkout = new Checkout()) {
    this.api = OfficialSession.get(ctx);
    this.files = new DeviceFiles(ctx);
    this.checkout = checkout;
    this.box = new Toolbox(this.api, this.files, checkout);
    this.recovery = new AccountRecovery(this.api, this.files);
    this.ledger = new AccountLedger(this.api);
    this.state = this.load();
  }

  private load(): LocalAccount {
    const raw = this.files.read('official-account');
    if (!raw) return initial();
    const v = JSON.parse(raw) as LocalAccount;
    if (!v || typeof v.consent !== 'string' || typeof v.removed !== 'boolean' ||
      !Array.isArray(v.dismissed) || !Array.isArray(v.purposes) ||
      (v.paused !== undefined && !Array.isArray(v.paused)) ||
      (v.asrCap !== undefined && (!Number.isInteger(v.asrCap) || v.asrCap < 0 || v.asrCap > 9999)) ||
      !v.wallet || (v.wallet.revision !== -1 && !validWallet(v.wallet))) throw new ServiceFailure('LOCAL_STATE_INVALID');
    if (v.wallet.revision === -1) v.wallet = blankWallet();
    return v;
  }

  private save(): void {
    try {
      this.files.write('official-account', JSON.stringify(this.state));
    } catch (_) {
      this.state = this.load();
      throw new ServiceFailure('LOCAL_STATE_INVALID');
    }
    AppStorage.setOrCreate('officialAccountRefresh', Date.now());
  }

  get wallet(): Wallet { return this.state.wallet; }
  get moved(): boolean { return this.state.moved === true; }
  get removed(): boolean { return this.state.removed; }
  get consent(): string { return this.state.consent; }
  get asrCap(): number { return this.state.asrCap ?? 0; }
  get version(): number { return this.generation; }
  get store(): StoreView { return this.sale; }

  get accepted(): boolean {
    const v = this.state.consent;
    return Modules.has(Part.Official) && !!v && (!this.wallet.processorsRevision || this.wallet.processorsRevision === v) &&
      (!this.shown || this.shown.revision === v);
  }

  get pending(): boolean { return !!this.box.pending(); }

  async preview(): Promise<Disclosure> {
    const item = disclosure(await this.api.readPublic('/v1/processors'));
    this.shown = item;
    return item;
  }

  async agree(revision: string): Promise<void> {
    if (!revision || revision !== this.shown?.revision) throw new ServiceFailure('CONSENT_REQUIRED');
    this.state.consent = revision;
    this.save();
    await this.refresh(true);
  }

  revoke(): void {
    this.state.consent = '';
    this.state.paused = [];
    this.state.purposes = [];
    this.generation++;
    this.save();
  }

  selected(purpose: string): boolean {
    return Modules.purpose(purposeGroup(purpose)) && this.state.purposes.includes(purposeGroup(purpose));
  }

  paused(purpose: string): boolean {
    const group = purposeGroup(purpose);
    // A disabled service must never reroute an earlier selection to a different network provider.
    return this.state.paused?.includes(group) === true ||
      (!Modules.purpose(group) && this.state.purposes.includes(group));
  }

  get needsReview(): boolean { return (this.state.paused?.length ?? 0) > 0; }

  /** 换绑后暂停原选择，不能悄悄把内容转交给本机已保存的其他服务。 */
  private pauseChoices(): void {
    this.state.paused = Array.from(new Set<string>((this.state.paused ?? []).concat(this.state.purposes)));
    this.state.purposes = [];
  }

  choose(purpose: string, enabled: boolean): void {
    const group = purposeGroup(purpose);
    if (!group) throw new ServiceFailure('INVALID_REQUEST');
    if (enabled && !Modules.purpose(group)) throw new ServiceFailure('FEATURE_DISABLED');
    if (enabled) this.requireAccount();
    if (this.selected(group) === enabled && !this.paused(group)) return;
    this.state.paused = (this.state.paused ?? []).filter(p => p !== group);
    this.state.purposes = this.state.purposes.filter(p => p !== group);
    if (enabled) this.state.purposes.push(group);
    this.save();
  }

  setAsrCap(n: number): void {
    if (!Number.isInteger(n) || n < 0 || n > 9999) throw new ServiceFailure('INVALID_REQUEST');
    this.state.asrCap = n;
    this.save();
  }

  requireAccount(): void {
    if (!Modules.has(Part.Official)) throw new ServiceFailure('FEATURE_DISABLED');
    if (this.removed) throw new ServiceFailure('DEVICE_REMOVED');
    if (!this.accepted || this.wallet.revision < 0) throw new ServiceFailure('CONSENT_REQUIRED');
  }

  private accept(next: Wallet, moved: boolean): void {
    const different = this.wallet.supportId && next.supportId && next.supportId !== this.wallet.supportId;
    if (moved || different) {
      this.generation++;
      this.sale = emptyStore();
      this.state.dismissed = [];
      this.pauseChoices();
    }
    if (moved || different || next.revision >= this.wallet.revision) this.state.wallet = next;
    this.state.removed = false;
    this.state.moved = false;
    this.save();
  }

  private detached(code: string): void {
    this.state.removed = code === 'DEVICE_REMOVED';
    this.state.moved = !this.state.removed;
    this.state.wallet = blankWallet();
    this.pauseChoices();
    this.generation++;
    this.sale = emptyStore();
    this.save();
  }

  async refresh(allowRegistration: boolean = false, moved: boolean = false): Promise<Wallet> {
    const epoch = this.generation;
    try {
      if (allowRegistration && !this.consent) throw new ServiceFailure('CONSENT_REQUIRED');
      const raw = await this.api.request({ path: '/v1/wallet', allowRegistration: allowRegistration });
      if (epoch === this.generation) this.accept(readWallet(raw), moved);
      return this.wallet;
    } catch (e) {
      const err = e as ServiceFailure;
      if (epoch === this.generation && ['DEVICE_REMOVED', 'WALLET_MOVED', 'DEVICE_NOT_REGISTERED',
        'KEY_UNAVAILABLE', 'IDENTITY_INVALID'].includes(err.code)) this.detached(err.code);
      throw err;
    }
  }

  async startNew(): Promise<void> {
    if (!this.consent || (!this.removed && !this.moved)) throw new ServiceFailure('INVALID_REQUEST');
    this.enter();
    try {
      this.box.clear();
      this.api.replaceIdentity();
      this.generation++;
      this.state.moved = false;
      this.state.removed = false;
      this.save();
      await this.refresh(true, true);
    } finally {
      this.changing = false;
    }
  }

  settle(raw: string, version: number): void {
    if (version !== this.generation) return;
    const next = settledWallet(raw, this.wallet);
    if (next) this.accept(next, false);
  }

  async storeView(): Promise<StoreView> {
    const epoch = this.generation;
    const info = await this.api.endpoint();
    const data = Modules.has(Part.Purchases) ? await readCatalog(this.api).catch(() => undefined) : undefined;
    const view = await this.checkout.view(this.wallet, data);
    if (epoch === this.generation) {
      this.sale = view;
      this.catalogNotices = (data?.notices ?? []).concat(info.notices ?? []);
    }
    return this.sale;
  }

  announcements(history: boolean = false): ServiceNotice[] {
    return notices(this.catalogNotices, Date.now(), this.wallet, history, this.state.dismissed);
  }

  dismiss(id: string): void {
    this.state.dismissed = this.state.dismissed.filter(v => v !== id).slice(-99);
    this.state.dismissed.push(id);
    this.save();
  }

  async trial(): Promise<TrialInfo> {
    return trialInfo(await this.api.request({ path: '/v1/trial/status' }));
  }

  private enter(): void {
    if (this.changing) throw new ServiceFailure('BUSY');
    this.changing = true;
  }

  async credit(input?: string): Promise<Wallet> {
    this.requireAccount();
    const redeem = input !== undefined;
    if (redeem) this.checkout.external(this.sale, 'redeem');
    const body = redeem ? JSON.stringify({ code: redeemCode(input ?? '') }) : '{}';
    this.enter();
    const epoch = this.generation;
    try {
      const raw = await this.api.request({ path: redeem ? '/v1/redeem' : '/v1/trial/claim', body: body });
      if (epoch === this.generation) this.accept(readWallet(raw, this.wallet), false);
      return this.wallet;
    } catch (e) {
      if (!redeem && (e as ServiceFailure).code === 'TRIAL_UNAVAILABLE') return await this.refresh();
      throw e as Error;
    } finally {
      this.changing = false;
    }
  }

  async status(): Promise<Binding> {
    return this.box.status();
  }

  async toolbox(buy: boolean, again: boolean = false): Promise<MiniCode> {
    if (buy && !Modules.has(Part.MiniPurchase)) throw new ServiceFailure('FEATURE_DISABLED');
    if (!this.removed || buy) this.requireAccount();
    if (!this.accepted) throw new ServiceFailure('CONSENT_REQUIRED');
    this.enter();
    try {
      return await this.box.open(this.sale, buy, this.removed, again);
    } finally {
      this.changing = false;
    }
  }

  async resumeBinding(): Promise<Binding | undefined> {
    if (!this.accepted || this.changing) return undefined;
    const saved = this.box.pending();
    if (!saved) return undefined;
    const epoch = this.generation;
    this.enter();
    try {
      const b = await this.box.status(saved);
      if (epoch !== this.generation || !this.accepted) return undefined;
      // 同一钱包首次绑定保留本机模型选择。加入其他钱包时由 accept 按支持编号暂停。
      if (b.status === 'bound') await this.refresh(false, !this.wallet.supportId);
      if (b.status !== 'pending' && this.consent) this.box.clear();
      return b;
    } catch (e) {
      if (['BIND_EXPIRED', 'BIND_CANCELLED', 'NOT_FOUND'].includes((e as ServiceFailure).code)) this.box.clear();
      throw e as Error;
    } finally {
      this.changing = false;
    }
  }

  async recoveryCode(input?: string, retry: boolean = false): Promise<ChangedCode> {
    this.requireAccount();
    this.enter();
    try {
      const next = await this.recovery.change(input, retry);
      const restore = input !== undefined || retry;
      const owner = restore ? next.wallet?.supportId ?? '' : this.wallet.supportId;
      const result = this.recovery.finish(owner, next.code);
      try {
        if (restore) {
          this.box.clear();
          this.accept(next.wallet ?? blankWallet(), true);
        }
        await this.refresh();
      } catch (_) {}
      return result;
    } finally {
      this.changing = false;
    }
  }

  purchaseLink(): string {
    this.requireAccount();
    this.checkout.external(this.sale, 'web');
    return this.sale.web;
  }

  async buyProduct(id: string): Promise<void> {
    this.requireAccount();
    this.enter();
    try {
      await this.checkout.purchase(id);
      await this.reconcile();
    } finally {
      this.changing = false;
    }
  }

  /** 普通页面回到前台时只读取已授权设备的余额，绝不新建身份或开启服务。 */
  async foreground(): Promise<void> {
    if (!Modules.has(Part.Official)) return;
    if (this.syncing || this.changing || !this.accepted || !this.api.registered()) return;
    this.syncing = true;
    try {
      if (this.pending) {
        try {
          if ((await this.resumeBinding())?.status === 'bound') return;
        } catch (e) {
          if (this.pending) throw e as Error;
        }
      }
      if (this.accepted) await this.reconcile();
    } finally {
      this.syncing = false;
    }
  }

  async reconcile(): Promise<void> {
    if (!Modules.has(Part.Official)) return;
    if (!this.consent || this.removed || this.moved || !this.api.registered()) return;
    const epoch = this.generation;
    try {
      if (this.accepted) await this.checkout.reconcile();
    } finally {
      if (epoch === this.generation && this.consent) await this.refresh();
    }
  }
}
