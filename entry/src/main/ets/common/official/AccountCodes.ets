import { common } from '@kit.AbilityKit';
import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { OfficialAccount } from '../../core/official/OfficialAccount';
import { groupedCode, recoveryCode } from '../../core/official/AccountRecovery';
import { ServiceFailure } from '../../core/official/OfficialWire';
import { explain } from '../../core/official/OfficialText';
import { PrivateSurface, importCode, exportCode } from '../../core/official/ServiceFiles';

@Component
export struct AccountCodes {
  @Prop mode: string = '';
  onClose: (message: string) => void = () => {};
  onBusy: (value: boolean) => void = () => {};
  @State code: string = '';
  @State ready: boolean = false;
  @State input: string = '';
  @State working: boolean = false;
  @State error: string = '';
  @State alert: string = '';
  @State saved: boolean = true;
  @State resume: boolean = false;
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private account: OfficialAccount = OfficialAccount.get(this.ctx);
  private privacy: PrivateSurface = new PrivateSurface();
  private visible: boolean = false;

  aboutToAppear(): void {
    this.visible = true;
    this.prepare();
  }

  aboutToDisappear(): void {
    this.visible = false;
    this.code = '';
    this.input = '';
    this.privacy.close();
  }

  private async prepare(): Promise<void> {
    try {
      await this.privacy.open(this.ctx);
      if (!this.visible) return;
      this.resume = this.mode !== 'redeem' && this.account.recovery.canRetry();
      if (this.mode === 'show') this.code = this.account.recovery.view(this.account.wallet.supportId);
      this.ready = true;
    } catch (e) {
      this.error = explain(e as Error);
    }
  }

  private busy(value: boolean): void {
    this.working = value;
    this.onBusy(value);
  }

  private async pick(save: boolean): Promise<void> {
    if (this.working || !this.ready) return;
    this.busy(true);
    this.error = '';
    try {
      if (save) {
        if (await exportCode(this.ctx, this.code)) {
          this.alert = UiLanguage.text($r('app.string.ui_of_exported'));
          this.saved = true;
        }
      } else {
        const value = await importCode(this.ctx);
        if (value) this.input = value;
      }
    } catch (e) {
      this.error = (e as ServiceFailure).code === 'RECOVERY_INVALID' ? UiLanguage.text($r('app.string.ui_of_invalid')) : UiLanguage.text($r('app.string.ui_of_badfile'));
    } finally {
      this.busy(false);
    }
  }

  private async submit(): Promise<void> {
    if (this.working || !this.ready || this.code) return;
    this.busy(true);
    this.error = '';
    let redeemed = false;
    try {
      if (this.mode === 'redeem') {
        await this.account.credit(this.input.trim());
        redeemed = true;
      } else {
        const result = await this.account.recoveryCode(this.mode === 'restore' ? this.input : undefined, this.resume);
        this.input = '';
        this.saved = result.saved;
        this.code = result.code;
      }
    } catch (e) {
      this.error = (e as ServiceFailure).code === 'INVALID_REQUEST' && this.mode === 'create' ?
        UiLanguage.text($r('app.string.ui_of_recover_first')) : explain(e as Error);
      if (this.mode !== 'redeem') {
        this.resume = this.account.recovery.canRetry();
        if (this.account.recovery.uncertain()) this.alert = UiLanguage.text($r('app.string.ui_of_uncertain'));
      }
    } finally {
      this.busy(false);
    }
    if (this.visible && redeemed) this.onClose(UiLanguage.text($r('app.string.ui_of_credit_done')));
  }

  private allowed(): boolean {
    if (!this.ready || this.working) return false;
    if (this.mode === 'redeem') return this.input.trim().length > 0;
    if (this.mode === 'restore') return this.resume || !!recoveryCode(this.input);
    return this.mode === 'create' || this.mode === 'rotate';
  }

  build() {
    SectionCard({ title: this.mode === 'redeem' ? $r('app.string.ui_of_redeem') : $r('app.string.ui_of_recovery') }) {
      if (this.error) {
        Text(this.error).fontSize(14).lineHeight(20).fontColor(AppColors.danger).width('100%')
      }
      if (this.alert) {
        Text(this.alert).fontSize(14).lineHeight(20).fontColor(AppColors.primary).width('100%')
      }
      if (this.ready && this.code) {
        Text(groupedCode(this.code)).fontSize(21).fontWeight(600).fontFamily('monospace')
          .fontColor(AppColors.text).width('100%').padding(16).backgroundColor(AppColors.fill)
          .borderRadius(12).textAlign(TextAlign.Center)
        if (!this.saved) {
          Text($r('app.string.ui_of_no_copy')).fontSize(14).lineHeight(21).fontColor(AppColors.danger).width('100%')
        }
        Text($r('app.string.ui_of_rec_desc')).fontSize(14).lineHeight(22).fontColor(AppColors.text).width('100%')
        Text($r('app.string.ui_of_secret')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        Button($r('app.string.ui_of_export')).width('100%').height(44).fontSize(15).fontColor(AppColors.onAction)
          .backgroundColor(AppColors.action).enabled(!this.working).onClick(() => { this.pick(true); })
        Text($r('app.string.ui_done')).fontSize(15).fontColor(AppColors.primary).padding(10)
          .onClick(() => { if (!this.working) this.onClose(''); })
      } else if (this.ready) {
        if (this.mode !== 'redeem') {
          Text(this.mode === 'restore' ? $r('app.string.ui_of_recover_note') : this.mode === 'rotate' ? $r('app.string.ui_of_rotate_note') : $r('app.string.ui_of_rec_desc'))
            .fontSize(14).lineHeight(22).fontColor(AppColors.text).width('100%')
        }
        if (this.mode === 'redeem' || (this.mode === 'restore' && !this.resume)) {
          TextInput({ text: this.input, placeholder: this.mode === 'redeem' ? $r('app.string.ui_of_redeem_hint') : $r('app.string.ui_of_input') })
            .type(InputType.Password).enableAutoFill(false).fontSize(15).maxLength(80)
            .enabled(!this.working).onChange((value: string) => { this.input = value; })
          if (this.mode === 'restore') {
            Text($r('app.string.ui_of_import')).fontSize(14).fontColor(AppColors.primary).padding(8).onClick(() => { this.pick(false); })
          }
        }
        Button(this.mode === 'redeem' ? $r('app.string.ui_of_redeem_confirm') : this.resume ? $r('app.string.ui_of_resume') :
          this.mode === 'restore' ? $r('app.string.ui_of_restore_confirm') : this.mode === 'rotate' ? $r('app.string.ui_of_rotate') : $r('app.string.ui_of_save_code'))
          .width('100%').height(44).fontSize(15).backgroundColor(AppColors.action).fontColor(AppColors.onAction)
          .enabled(this.allowed()).onClick(() => { this.submit(); })
      }
      if (this.working) {
        LoadingProgress().height(28).width(28).color(AppColors.primary)
      }
    }
  }
}
