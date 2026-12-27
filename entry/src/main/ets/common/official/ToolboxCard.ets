import { common } from '@kit.AbilityKit';
import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { MiniCode, blankCode, Binding } from '../../core/official/Toolbox';
import { OfficialAccount } from '../../core/official/OfficialAccount';
import { amount } from '../../core/official/Wallet';
import { codeCountdown, explain } from '../../core/official/OfficialText';
import { saveMiniCode } from '../../core/official/ServiceFiles';

@Component
export struct ToolboxCard {
  @Prop buy: boolean = false;
  onFinish: () => void = () => {};
  onChanged: () => void = () => {};
  @StorageProp('appForeground') @Watch('activity') foreground: boolean = true;
  @State busy: boolean = false;
  @State note: string = '';
  @State error: string = '';
  @State code: MiniCode = blankCode();
  @State bound: boolean = false;
  @State balance: string = '';
  @State grant: number = 0;
  @State joined: string = '';
  @State now: number = 0;
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private account: OfficialAccount = OfficialAccount.get(this.ctx);
  private interval: number = -1;
  private retry: number = -1;
  private previousId: string = '';
  private last: number = 0;
  private active: boolean = false;
  private checking: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.previousId = this.account.wallet.supportId;
    this.now = Date.now();
    this.open(false);
    this.interval = setInterval(() => {
      if (this.foreground && this.active && this.code.expiresAt > 0) {
        this.now = Date.now();
        if (this.now - this.last >= 3000) this.check();
      }
    }, 1000);
  }

  aboutToDisappear(): void {
    this.active = false;
    this.stopRetry();
    if (this.interval >= 0) clearInterval(this.interval);
    this.interval = -1;
    this.code = blankCode();
  }

  private stopRetry(): void {
    if (this.retry >= 0) clearTimeout(this.retry);
    this.retry = -1;
  }

  private activity(): void {
    this.stopRetry();
    if (!this.active || !this.foreground) return;
    if (this.code.expiresAt > 0) this.check();
    else if (this.buy && (this.code.store || this.bound)) this.returned(0);
  }

  private updateBalance(): void {
    const wallet = this.account.wallet;
    this.balance = wallet.revision >= 0 ? UiLanguage.text($r('app.string.ui_of_now'), [amount(wallet.remaining)]) : '';
  }

  private async returned(attempt: number): Promise<void> {
    if (!this.active || !this.foreground || this.checking || this.busy) return;
    this.checking = true;
    const before = this.account.wallet;
    try {
      await this.account.reconcile();
      if (!this.active) return;
      this.error = '';
      this.updateBalance();
      const current = this.account.wallet;
      if (this.account.removed || this.account.moved || before.supportId !== current.supportId) {
        this.onFinish();
        return;
      }
      // 查余额本身也会改变 revision。只展示服务端余额，给延迟到账留两次短暂复查。
      if (attempt < 2 && this.foreground && current.paid <= before.paid &&
        current.expiresAt <= before.expiresAt && current.queue.length <= before.queue.length) {
        this.retry = setTimeout(() => { this.returned(attempt + 1); }, attempt === 0 ? 3000 : 9000);
      }
    } catch (e) {
      if (this.active) {
        this.error = explain(e as Error);
        this.balance = '';
        if (this.account.removed || this.account.moved) this.onFinish();
      }
    } finally {
      this.checking = false;
    }
  }

  private async open(again: boolean): Promise<void> {
    if (this.busy || this.checking) return;
    this.stopRetry();
    this.busy = true;
    this.error = '';
    this.note = '';
    try {
      const code = await this.account.toolbox(this.buy, again);
      if (this.active) {
        this.bound = false;
        this.balance = '';
        if (code.store) this.updateBalance();
        this.code = code;
        this.last = 0;
        this.now = Date.now();
      }
    } catch (e) {
      if (this.active) this.error = explain(e as Error);
    } finally {
      this.busy = false;
    }
  }

  private async check(): Promise<void> {
    if (this.checking || this.busy || !this.active || !this.foreground) return;
    this.checking = true;
    this.last = Date.now();
    try {
      const result: Binding | undefined = await this.account.resumeBinding();
      if (!result || !this.active) return;
      this.error = '';
      if (result.status === 'pending') return;
      this.code = blankCode();
      if (result.status === 'bound') {
        this.bound = true;
        this.grant = result.grantedCredits ?? 0;
        const id = this.account.wallet.supportId;
        this.joined = this.previousId && this.previousId !== id ? id : '';
        this.updateBalance();
        this.note = '';
        this.onChanged();
        if (this.buy && this.foreground) {
          this.stopRetry();
          this.retry = setTimeout(() => { this.returned(1); }, 3000);
        }
      } else {
        this.error = result.status === 'expired' ? UiLanguage.text($r('app.string.ui_of_expired')) : UiLanguage.text($r('app.string.ui_of_cancelled'));
      }
    } catch (e) {
      if (this.active) {
        this.error = explain(e as Error);
        if (!this.account.pending) this.code = blankCode();
      }
    } finally {
      this.checking = false;
    }
  }

  private async wechat(): Promise<void> {
    this.error = '';
    try {
      await this.ctx.startAbility({ bundleName: 'com.tencent.wechat', abilityName: 'EntryAbility' });
    } catch (_) {
      this.error = UiLanguage.text($r('app.string.ui_of_open_failed'));
    }
  }

  private async save(): Promise<void> {
    try {
      await saveMiniCode(this.ctx, this.code.uri);
      this.note = UiLanguage.text($r('app.string.ui_of_saved'));
      if (this.active) await this.wechat();
    } catch (_) {
      this.error = UiLanguage.text($r('app.string.ui_of_save_failed'));
    }
  }

  build() {
    SectionCard({ title: this.buy ? $r('app.string.ui_of_mini') : $r('app.string.ui_of_bind') }) {
      if (this.busy) {
        LoadingProgress().height(32).width(32).color(AppColors.primary)
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor(AppColors.danger).width('100%')
      }
      if (this.note) {
        Text(this.note).fontColor(AppColors.primary).fontSize(13).width('100%')
      }
      if (this.bound) {
        Text($r('app.string.ui_of_success')).fontSize(22).fontWeight(600).fontColor(AppColors.primary)
        if (this.grant) {
          Text(UiLanguage.text($r('app.string.ui_of_granted'), [String(this.grant)]))
            .fontSize(16).fontWeight(600).fontColor(AppColors.primary)
        }
        if (this.joined) {
          Text(UiLanguage.text($r('app.string.ui_of_new_number'), [this.joined])).fontSize(14).lineHeight(21).fontColor(AppColors.sub)
        }
        if (this.buy) {
          Text($r('app.string.ui_of_mini_note')).fontSize(14).fontColor(AppColors.sub).lineHeight(22)
          Button($r('app.string.ui_of_continue')).width('100%').fontColor(AppColors.onAction).backgroundColor(AppColors.action)
            .onClick(() => { this.wechat(); })
        }
      } else if (this.code.expiresAt || this.code.store) {
        if (this.code.uri) {
          Image(this.code.uri).width(200).height(200).objectFit(ImageFit.Contain)
            .backgroundColor(Color.White).borderRadius(16).padding(8)
        } else {
          Text($r('app.string.ui_of_pending')).fontSize(14).lineHeight(21).fontColor(AppColors.sub)
        }
        if (this.code.check) {
          Text(this.code.check).fontWeight(700).fontSize(30).letterSpacing(6).fontColor(AppColors.text)
        }
        if (this.code.expiresAt) {
          Text(codeCountdown(this.code.expiresAt, this.now)).fontSize(13).fontColor(AppColors.sub)
        }
        if (this.code.uri) {
          Text($r('app.string.ui_of_steps')).fontSize(14).lineHeight(21).width('100%').fontColor(AppColors.text)
          if (this.code.check) {
            Text($r('app.string.ui_of_bind_number')).fontSize(14).lineHeight(21).fontWeight(600).width('100%').fontColor(AppColors.text)
            if (this.buy) {
              Text($r('app.string.ui_of_explain_buy')).fontSize(13).lineHeight(20).width('100%').fontColor(AppColors.sub)
            }
          }
          SaveButton({ text: SaveDescription.SAVE_TO_GALLERY }).height(44).width('100%')
            .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) this.save();
              else this.error = UiLanguage.text($r('app.string.ui_of_save_failed'));
            })
        }
        Button($r('app.string.ui_of_wechat')).width('100%').height(44).backgroundColor(AppColors.fill).fontColor(AppColors.text)
          .onClick(() => { this.wechat(); })
      }
      if (this.bound || this.code.store || this.code.expiresAt) {
        Text($r('app.string.ui_of_shared')).fontSize(13).lineHeight(20).width('100%').fontColor(AppColors.sub)
      }
      if (this.balance) {
        Text(this.balance).fontSize(17).fontWeight(600).fontColor(AppColors.text).width('100%')
        if (this.buy) {
          Text($r('app.string.ui_of_delay')).fontSize(13).lineHeight(20).fontColor(AppColors.sub).width('100%')
        }
      }
      if (!this.busy && (!this.bound || this.buy)) {
        Text(this.bound ? $r('app.string.ui_of_rebuy') : $r('app.string.ui_of_again')).fontSize(14).fontColor(AppColors.primary).padding(8)
          .onClick(() => { this.open(true); })
      }
      if (this.bound || this.code.store) {
        Button(this.buy ? $r('app.string.ui_of_check') : $r('app.string.ui_done')).height(44).width('100%').fontSize(15)
          .fontColor(AppColors.onAction).backgroundColor(AppColors.action).onClick(this.onFinish)
      }
    }
  }
}
