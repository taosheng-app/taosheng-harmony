import { Modules, Part } from '../core/modules/Modules';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { AppFlags, Settings } from '../core/Settings';
import { Digest } from '../core/Digest';
import { Runtime } from '../core/Runtime';
import { ServiceChoices } from '../common/official/ServiceChoices';
import { WeChatCard } from '../common/claw/WeChatCard';
import { LinkEntry } from '../common/link/LinkEntry';
import { BalanceCard } from '../common/official/BalanceCard';
import { DisclosureCard } from '../common/official/DisclosureCard';
import { StoreCard } from '../common/official/StoreCard';
import { AccountCodes } from '../common/official/AccountCodes';
import { AccountHistory, UsageCard } from '../common/official/AccountHistory';
import { ToolboxCard } from '../common/official/ToolboxCard';
import { OfficialAccount } from '../core/official/OfficialAccount';
import { Disclosure } from '../core/official/ServiceInfo';
import { ServiceNotice } from '../core/official/OfficialWire';
import { Binding } from '../core/official/Toolbox';
import { StoreView, emptyStore, safeWebsite } from '../core/official/Checkout';
import { Usage, LedgerDay } from '../core/official/AccountLedger';
import { blankWallet, Wallet, serviceDate } from '../core/official/Wallet';
import { explain } from '../core/official/OfficialText';
import { UiLanguage } from '../i18n/UiLanguage';

@Component
export struct OfficialPanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private account: OfficialAccount = OfficialAccount.get(this.ctx);
  private scroll: Scroller = new Scroller();
  private shown: boolean = false;
  private redeemRequested: boolean = false;
  @StorageProp('appForeground') @Watch('focusChanged') foreground: boolean = true;
  @State digest: boolean = false;
  @State ask: boolean = false;
  @State paused: boolean = false;
  @State speech: boolean = false;
  @State cap: number = 0;
  @State page: string = '';
  @State wallet: Wallet = blankWallet();
  @State accepted: boolean = false;
  @State removed: boolean = false;
  @State moved: boolean = false;
  @State hasCode: boolean = false;
  @State interrupted: boolean = false;
  @State pending: boolean = false;
  @State error: string = '';
  @State tip: string = '';
  @State offline: boolean = false;
  @State busy: boolean = false;
  @State detailBusy: boolean = false;
  @State trial: number = 0;
  @State binding: Binding = { status: '' };
  @State info: Disclosure = { revision: '', processors: [], trainingUse: '' };
  @State store: StoreView = emptyStore();
  @State messages: ServiceNotice[] = [];
  @State usage: Usage[] = [];
  @State days: LedgerDay[] = [];
  @State before: string = '';

  aboutToAppear(): void {
    this.navigation.back = (): boolean => this.handleBack();
    this.navigation.show = (): void => {
      this.shown = true;
      AppStorage.setOrCreate<boolean>('officialPageShown', true);
      this.focusChanged();
    };
    this.navigation.hide = (): void => {
      this.shown = false;
      AppStorage.setOrCreate<boolean>('officialPageShown', false);
    };
    this.shown = true;
    AppStorage.setOrCreate<boolean>('officialPageShown', true);
    const params = this.navigation.embedded ? undefined : router.getParams() as Record<string, string>;
    this.redeemRequested = params?.['action'] === 'redeem';
    this.sync();
    if (this.account.consent) this.reload();
    else if (this.redeemRequested) this.privacy();
  }

  aboutToDisappear(): void {
    this.shown = false;
    AppStorage.setOrCreate<boolean>('officialPageShown', false);
  }

  private handleBack(): boolean {
    this.back();
    return true;
  }

  private focusChanged(): void {
    if (!this.foreground || !this.shown || !this.account.consent) return;
    if (this.page !== 'bind' && this.page !== 'buy' && this.page !== 'privacy') this.reload();
  }

  private sync(): void {
    this.accepted = this.account.accepted;
    this.paused = this.account.needsReview;
    this.digest = this.account.selected('digest');
    this.ask = this.account.selected('ask');
    this.speech = this.account.selected('asr') && AppFlags.asrSource === 'official';
    this.cap = this.account.asrCap;
    this.removed = this.account.removed;
    this.moved = this.account.moved;
    this.wallet = this.account.wallet;
    this.store = this.account.store;
    this.pending = this.account.pending;
    this.hasCode = this.account.recovery.canView(this.wallet.supportId);
    this.interrupted = this.account.recovery.uncertain();
    this.messages = this.account.announcements(this.page === 'announcements');
  }

  private change(scope: string, on: boolean): void {
    try {
      this.account.choose(scope, on);
      Digest.refreshProviders(this.ctx);
      if (scope === 'asr' && (on || AppFlags.asrSource === 'official')) {
        Settings.saveAsrSource(this.ctx, on ? 'official' : 'local');
        Runtime.asrHook?.('settings');
      }
      this.error = '';
    } catch (e) { this.error = explain(e as Error); }
    this.sync();
  }

  private resumeOwn(): void {
    for (const p of ['asr', 'digest', 'ask']) {
      if (this.account.paused(p)) this.change(p, false);
    }
  }

  private limit(value: number): void {
    try {
      this.account.setAsrCap(value);
      this.cap = this.account.asrCap;
      Runtime.asrHook?.('settings');
    } catch (e) { this.error = explain(e as Error); }
  }

  private show(page: string): void {
    this.error = '';
    this.tip = '';
    this.page = page;
    setTimeout(() => { if (this.shown) this.scroll.scrollEdge(Edge.Top); }, 25);
  }

  private back(): void {
    if (this.detailBusy) return;
    if (this.page === '') {
      this.navigation.close();
      return;
    }
    const reload = ['buy', 'bind', 'redeem', 'restore', 'rotate', 'create'].includes(this.page);
    this.show('');
    this.sync();
    if (reload && this.account.consent) this.reload();
  }

  private close(message: string = ''): void {
    this.show('');
    this.tip = message;
    this.sync();
    this.reload();
  }

  private async privacy(): Promise<void> {
    this.show('privacy');
    this.busy = true;
    try {
      this.info = await this.account.preview();
      this.sync();
    } catch (e) {
      this.error = explain(e as Error);
    } finally {
      this.busy = false;
    }
  }

  private async reload(action: string = ''): Promise<void> {
    if (this.busy || !this.shown) return;
    this.busy = true;
    this.error = '';
    const last = this.account.wallet.supportId;
    try {
      if (action === 'consent') {
        this.show('');
        await this.account.agree(this.info.revision);
      } else if (action === 'new') {
        this.show('');
        await this.account.startNew();
      } else if (action === 'claim') {
        await this.account.credit();
        this.tip = UiLanguage.text($r('app.string.ui_of_credit_done'));
      } else if (action !== 'linked') {
        const resumed = this.account.pending ? await this.account.resumeBinding() : undefined;
        if (resumed?.status !== 'bound') await this.account.reconcile();
      }
      this.sync();
      this.offline = false;
      if (last !== this.wallet.supportId) {
        this.usage = [];
        this.days = [];
        this.before = '';
        this.binding = { status: '' };
      }
      if (!this.accepted || this.removed || this.moved || this.wallet.revision < 0) return;
      const epoch = this.account.version;
      this.trial = 0;
      await Promise.all([this.loadStore(epoch), this.loadUsage(epoch), this.loadTrial(epoch)]);
      this.sync();
      if (this.redeemRequested && this.store.redeem && this.page === '') {
        this.redeemRequested = false;
        this.show('redeem');
      }
    } catch (e) {
      this.sync();
      this.offline = true;
      this.error = explain(e as Error);
    } finally {
      this.busy = false;
    }
  }

  private async loadUsage(epoch: number): Promise<void> {
    try {
      const rows = await this.account.ledger.usage();
      if (epoch === this.account.version) this.usage = rows;
    } catch (_) {}
  }

  private async loadTrial(epoch: number): Promise<void> {
    if (this.wallet.trialClaimed) return;
    try {
      const offer = await this.account.trial();
      if (offer.available && epoch === this.account.version) this.trial = offer.credits;
    } catch (_) {}
  }

  private async loadStore(epoch: number): Promise<void> {
    const next = await this.account.storeView();
    if (epoch !== this.account.version) return;
    this.store = next;
    this.binding = { status: '' };
    if (next.bind && !this.pending) {
      try {
        const bind = await this.account.status();
        if (epoch === this.account.version) this.binding = bind;
      } catch (_) {}
    }
  }

  private async ledger(more: boolean): Promise<void> {
    if (this.busy) return;
    if (!more) {
      this.show('ledger');
      this.days = [];
      this.before = '';
    }
    this.busy = true;
    this.error = '';
    const epoch = this.account.version;
    try {
      const page = await this.account.ledger.page(this.before);
      if (epoch === this.account.version) {
        this.days = this.days.concat(page.days);
        this.before = page.next ?? '';
      }
    } catch (e) {
      this.error = explain(e as Error);
    } finally {
      this.busy = false;
    }
  }

  private async open(url: string): Promise<void> {
    if (!safeWebsite(url)) return;
    try {
      await this.ctx.openLink(url);
    } catch (_) {
      this.error = UiLanguage.text($r('app.string.ui_of_connect'));
    }
  }

  private async purchase(id: string): Promise<void> {
    if (this.busy) return;
    try {
      if (id) {
        this.busy = true;
        await this.account.buyProduct(id);
        this.busy = false;
        this.close(UiLanguage.text($r('app.string.ui_of_credit_done')));
      } else if (this.store.web) {
        const link = this.account.purchaseLink();
        await this.open(link);
      } else if (this.store.miniProgram) {
        this.show('buy');
      }
    } catch (e) {
      this.error = explain(e as Error);
    } finally {
      this.busy = false;
    }
  }

  private refresh(): void {
    if (this.busy) return;
    if (this.page === 'privacy') this.privacy();
    else if (this.page === 'ledger') this.ledger(false);
    else this.reload();
  }

  private title(): string {
    if (this.page === 'ledger') return UiLanguage.text($r('app.string.ui_of_ledger'));
    if (this.page === 'announcements') return UiLanguage.text($r('app.string.ui_of_history'));
    if (this.page === 'buy') return UiLanguage.text($r('app.string.ui_of_buy'));
    if (this.page === 'bind') return UiLanguage.text($r('app.string.ui_of_bind'));
    return UiLanguage.text($r('app.string.ui_of_title'));
  }

  @Builder
  notice(item: ServiceNotice) {
    SectionCard({ title: item.title || $r('app.string.ui_of_history'), hint: item.effectiveAt ? serviceDate(item.effectiveAt) : '' }) {
      Text(item.text).width('100%').fontColor(AppColors.text).fontSize(14).lineHeight(21)
      if (!this.page) {
        Text($r('app.string.ui_dismiss')).fontColor(AppColors.primary).padding(6).fontSize(13)
          .onClick(() => { this.account.dismiss(item.id); this.sync(); })
      }
    }
  }

  @Builder
  action(label: Resource, page: string) {
    Row({ space: 8 }) {
      Text(label).fontSize(14).fontColor(AppColors.text).layoutWeight(1)
      Text('›').fontSize(20).fontColor(AppColors.faint)
    }.width('100%').constraintSize({ minHeight: 40 }).onClick(() => {
      if (this.busy) return;
      if (page === 'privacy') this.privacy();
      else {
        this.show(page);
        this.sync();
      }
    })
  }

  @Builder
  accountCard() {
    SectionCard({ title: $r('app.string.ui_of_recovery') }) {
      if (this.interrupted) {
        Text($r('app.string.ui_of_uncertain')).fontSize(13).fontColor(AppColors.amber).width('100%')
      } else if (!this.wallet.hasRecoveryCode && !this.hasCode && this.wallet.remaining > 0) {
        Text($r('app.string.ui_of_no_code')).fontSize(13).fontColor(AppColors.amber).width('100%')
      }
      Text($r('app.string.ui_of_rec_desc')).fontSize(13).fontColor(AppColors.sub).lineHeight(20).width('100%')
      if (this.hasCode) {
        this.action($r('app.string.ui_of_show_code'), 'show')
      }
      if (!this.account.recovery.canRetry()) {
        if (this.wallet.hasRecoveryCode || this.hasCode || this.interrupted) {
          this.action($r('app.string.ui_of_rotate'), 'rotate')
        } else if (this.wallet.trialClaimed || this.wallet.remaining > 0 || this.wallet.subscription) {
          this.action($r('app.string.ui_of_save_code'), 'create')
        }
      }
      this.action(this.account.recovery.canRetry() ? $r('app.string.ui_of_resume') : $r('app.string.ui_of_recover'), 'restore')
    }
  }

  @Builder
  home() {
    if (this.moved || this.removed) {
      SectionCard({ title: $r('app.string.ui_of_title') }) {
        Text(this.moved ? $r('app.string.ui_of_moved') : $r('app.string.ui_of_replaced')).fontSize(14).lineHeight(22).fontColor(AppColors.text)
        if (this.removed && this.accepted) {
          this.action($r('app.string.ui_of_link_again'), 'bind')
        }
        if (this.accepted) {
          this.action($r('app.string.ui_of_new'), 'new')
        } else {
          this.action($r('app.string.ui_of_start'), 'privacy')
        }
      }
    } else if (!this.accepted || this.wallet.revision === -1) {
      if (!this.busy || !this.account.consent) {
        SectionCard({ title: $r('app.string.ui_of_title') }) {
          Text(this.account.consent && !this.accepted ? $r('app.string.ui_of_revision') : $r('app.string.ui_of_intro'))
            .fontSize(15).lineHeight(23).fontColor(AppColors.text).width('100%')
          Button($r('app.string.ui_of_start')).width('100%').height(44).fontSize(15).enabled(!this.busy)
            .backgroundColor(AppColors.action).fontColor(AppColors.onAction).onClick(() => { this.privacy(); })
        }
      }
    } else {
      ForEach(this.messages, (n: ServiceNotice) => {
        this.notice(n)
      })
      BalanceCard({ wallet: this.wallet, trial: this.trial, binding: this.binding, busy: this.busy || this.offline,
        onClaim: () => { this.reload('claim'); }, onBind: () => { this.show('bind'); },
        onLedger: () => { this.ledger(false); } })
      if (Modules.has(Part.WeChat)) {
        WeChatCard()
      }
      if (Modules.has(Part.Agent) && this.wallet.features.includes('agentLink')) {
        LinkEntry({ onOpen: () => this.navigation.next('AgentLinkPage', 'account') })
      }
      if (Modules.has(Part.Purchases) && (this.store.plans.length || this.store.packs.length || this.store.redeem || this.store.miniProgram)) {
        StoreCard({ view: this.store, busy: this.busy || this.offline, current: this.wallet.subscription,
          onBuy: (id: string) => { this.purchase(id); }, onRedeem: () => { this.show('redeem'); } })
      }
      if (this.usage.length) {
        UsageCard({ days: this.usage, note: this.store.labels.usageNote || '', onOpen: () => { this.ledger(false); } })
      }
      if (this.paused) {
        SectionCard() {
          Text($r('app.string.ui_oc_reselect')).fontSize(14).lineHeight(21).fontColor(AppColors.text).width('100%')
          Button($r('app.string.ui_oc_use_own')).fontSize(13).fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft)
            .width('100%').onClick(() => { this.resumeOwn(); })
        }
      }
      if (Modules.has(Part.Speech) || Modules.has(Part.Digest) || Modules.has(Part.Ask)) {
        ServiceChoices({ speech: this.speech, digest: this.digest, ask: this.ask, cap: this.cap, busy: this.busy || this.offline,
          onSelect: (scope: string, on: boolean) => { this.change(scope, on); },
          onLimit: (n: number) => { this.limit(n); } })
      }
      if (this.pending) {
        SectionCard() {
          Text($r('app.string.ui_of_pending')).fontSize(14).lineHeight(21).width('100%').fontColor(AppColors.sub)
          this.action($r('app.string.ui_of_bind'), 'bind')
        }
      }
      if (this.binding.maskedOpenid) {
        SectionCard({ title: $r('app.string.ui_of_bound'), hint: this.binding.maskedOpenid }) {
          Text(UiLanguage.text($r('app.string.ui_of_devices'), [String(this.binding.deviceCount ?? 1)]))
            .fontSize(14).width('100%').fontColor(AppColors.sub)
          Text($r('app.string.ui_of_shared')).fontSize(13).lineHeight(20).width('100%').fontColor(AppColors.sub)
        }
      }
      this.accountCard()
      SectionCard() {
        this.action($r('app.string.ui_of_history'), 'announcements')
        this.action($r('app.string.ui_of_privacy'), 'privacy')
        if (this.wallet.supportId) {
          Row({ space: 12 }) {
            Text($r('app.string.ui_of_id')).fontSize(13).fontColor(AppColors.sub).layoutWeight(1)
            Text(this.wallet.supportId).fontSize(13).fontColor(AppColors.sub).copyOption(CopyOptions.LocalDevice)
          }.width('100%')
        }
      }
    }
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      SettingsBar({ inset: true, title: this.title(), onBack: () => { this.back(); },
        actionText: (!this.page && !!this.account.consent) || this.page === 'ledger' || this.page === 'privacy' ?
          UiLanguage.text($r('app.string.ui_refresh')) : '', onAction: () => { this.refresh(); } })
      Scroll(this.scroll) {
        Column({ space: AppMetrics.gap }) {
          if (this.error && !this.removed && !this.moved) {
            Text(this.error).fontSize(14).lineHeight(21).width('100%').fontColor(AppColors.danger)
          }
          if (this.tip) {
            Text(this.tip).fontSize(14).lineHeight(21).width('100%').fontColor(AppColors.primary)
          }
          if (this.busy) {
            Text($r('app.string.ui_of_checking')).fontSize(13).width('100%').fontColor(AppColors.faint)
          } else if (this.offline && this.wallet.revision >= 0 && !this.page) {
            Text($r('app.string.ui_of_last')).fontSize(13).width('100%').fontColor(AppColors.amber)
          }
          if (this.page === 'privacy') {
            DisclosureCard({ info: this.info, accepted: this.accepted && this.wallet.revision >= 0, busy: this.busy,
              onAgree: () => { this.reload('consent'); }, onUrl: (url: string) => { this.open(url); },
              onRevoke: () => { this.account.revoke(); this.change('asr', false); this.show(''); } })
          } else if (this.page === 'ledger') {
            AccountHistory({ days: this.days, busy: this.busy, more: !!this.before, onNext: () => { this.ledger(true); } })
          } else if (this.page === 'announcements') {
            if (!this.messages.length) {
              Text($r('app.string.ui_of_no_notices')).fontSize(14).fontColor(AppColors.faint).margin({ top: 32 })
            }
            ForEach(this.messages, (n: ServiceNotice) => {
              this.notice(n)
            })
          } else if (this.page === 'bind' || this.page === 'buy') {
            ToolboxCard({ buy: this.page === 'buy', onFinish: () => { this.close(); },
              onChanged: () => { this.reload('linked'); } })
          } else if (this.page === 'new') {
            SectionCard({ title: $r('app.string.ui_of_new') }) {
              Text($r('app.string.ui_of_new_note')).fontSize(14).lineHeight(21).fontColor(AppColors.text)
              Button($r('app.string.ui_confirm')).height(44).width('100%').enabled(!this.busy).backgroundColor(AppColors.action)
                .fontColor(AppColors.onAction).onClick(() => { this.reload('new'); })
            }
          } else if (this.page) {
            AccountCodes({ mode: this.page, onBusy: (value: boolean) => { this.detailBusy = value; },
              onClose: (tip: string) => { this.close(tip); } })
          } else {
            this.home()
          }
        }.width('100%').padding({ bottom: 44 + this.bottomPad })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 16, right: 16 }).backgroundColor(AppColors.bg)
  }
}
