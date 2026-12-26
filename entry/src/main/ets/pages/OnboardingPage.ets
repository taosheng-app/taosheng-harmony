/** 主壳上的首次引导。返回键、冷启动进度和采集生命周期由 MainShell 统一管理。 */
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { AppColors } from '../common/AppUi';
import { UiLanguage } from '../i18n/UiLanguage';
import { LanguageRow } from '../i18n/LanguageRow';
import { SheetAction } from '../common/SheetAction';
import { GuideCard, guideHeading, GuideLayout, guideReason } from '../onboarding/GuideLayout';
import { ModelSetup } from '../onboarding/ModelSetup';
import { TrySpeech } from '../onboarding/TrySpeech';
import { allAllowed, requestPermissions } from '../platform/Permission';

const MIC: Permissions[] = ['ohos.permission.MICROPHONE'];

@Component
export struct OnboardingPage {
  @Prop step: number = 0;
  @Prop since: number = 0;
  @Prop @Watch('refresh') showSeq: number = 0;
  @Link busy: boolean;
  go: (step: number) => void = () => {};
  done: (restore: boolean, skipExtras: boolean) => void = () => {};
  @State micOk: boolean = false;
  @State denied: boolean = false;
  @State notifOk: boolean = false;
  @State notifAsked: boolean = false;
  @State message: ResourceStr = '';
  @StorageProp('recordRunning') running: boolean = false;

  aboutToAppear(): void {
    this.refresh();
  }

  private refresh(): void {
    this.micOk = allAllowed(MIC);
    if (this.micOk) {
      this.denied = false;
    }
    notificationManager.isNotificationEnabled().then((ok: boolean) => {
      this.notifOk = ok;
    }).catch(() => {
      this.notifOk = false;
    });
  }

  private async enableNotifications(ctx: common.UIAbilityContext): Promise<boolean> {
    try {
      if (!(await notificationManager.isNotificationEnabled())) {
        await notificationManager.requestEnableNotification(ctx);
      }
    } catch (e) {
      // 取消和拒绝由实际授权状态区分，用户可以继续后续设置。
    }
    try {
      return await notificationManager.isNotificationEnabled();
    } catch (e) {
      return false;
    }
  }

  private async allow(openSettings: boolean = false): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.message = '';
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      if (!allAllowed(MIC)) {
        if (openSettings) {
          await abilityAccessCtrl.createAtManager().requestPermissionOnSetting(ctx, MIC);
        } else {
          await requestPermissions(MIC);
        }
      }
      this.micOk = allAllowed(MIC);
      this.denied = !this.micOk;
      if (this.denied) {
        return;
      }
      if (!this.notifOk && !this.notifAsked) {
        this.notifOk = await this.enableNotifications(ctx);
        this.notifAsked = true;
        if (!this.notifOk) {
          this.message = $r('app.string.ui_guide_notify_disabled');
          return;
        }
      }
      this.go(2);
    } catch (e) {
      this.denied = !allAllowed(MIC);
      this.message = this.denied ? '' : $r('app.string.ui_guide_permissions_unavailable');
    } finally {
      this.busy = false;
    }
  }

  private async retryNotifications(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.notifOk = await this.enableNotifications(getContext(this) as common.UIAbilityContext);
    this.message = this.notifOk ? '' : $r('app.string.ui_guide_allow_notif');
    this.busy = false;
  }

  @Builder
  progress() {
    Row({ space: 6 }) {
      ForEach([1, 2, 3, 4], (n: number) => {
        Text('').width(Math.min(this.step, 4) === n ? 22 : 8).height(8).borderRadius(4)
          .backgroundColor(this.step >= n ? AppColors.primary : AppColors.line)
          .animation({ duration: 180 })
      }, (n: number): string => n.toString())
    }.justifyContent(FlexAlign.Center).width('100%').margin({ top: 16 })
    .accessibilityText(UiLanguage.text($r('app.string.ui_guide_step'), [Math.min(this.step, 4).toString()]))
  }

  @Builder
  welcomeLine(icon: string, label: ResourceStr) {
    Row({ space: 12 }) {
      Text(icon).fontSize(16).lineHeight(22)
      Text(label).fontSize(15).lineHeight(21).layoutWeight(1).fontColor(AppColors.sub)
    }.width('100%').padding({ top: 6, bottom: 6 })
  }

  @Builder
  welcome() {
    LanguageRow({ compact: true })
    Row({ space: 5 }) {
      ForEach([14, 26, 38, 22, 32, 16], (h: number) => {
        Text('').width(5).height(h).borderRadius(3).backgroundColor(Color.White)
      }, (h: number): string => h.toString())
    }.width(84).height(84).borderRadius(24).justifyContent(FlexAlign.Center).backgroundColor(AppColors.primary)
    Text($r('app.string.ui_app_title')).fontSize(34).fontWeight(FontWeight.Bold).fontColor(AppColors.text).margin({ top: 28 })
    Text($r('app.string.ui_guide_intro')).fontSize(16).lineHeight(22)
      .fontWeight(FontWeight.Medium).fontColor(AppColors.text).margin({ top: 10, bottom: 28 })
    this.welcomeLine('🎙', $r('app.string.ui_guide_speech_only'))
    this.welcomeLine('🔒', $r('app.string.ui_guide_private'))
    this.welcomeLine('✨', $r('app.string.ui_guide_auto_digest'))
  }

  @Builder
  welcomeActions() {
    SheetAction({ label: $r('app.string.ui_action_start'), run: (): void => this.go(1) })
    Text($r('app.string.ui_guide_restore')).fontSize(13).lineHeight(18).fontColor(AppColors.primary)
      .width('100%').textAlign(TextAlign.Center).padding({ top: 14, bottom: 8 })
      .onClick(() => this.done(true, false))
  }

  @Builder
  permissions() {
    Blank().height(24)
    guideHeading($r('app.string.ui_guide_permissions'), $r('app.string.ui_guide_permission_explainer'))
    Blank().height(24)
    GuideCard() {
      guideReason('🎙', $r('app.string.ui_mic'), $r('app.string.ui_guide_mic_help'))
      guideReason('🔔', $r('app.string.ui_notifications'), $r('app.string.ui_guide_notification_help'))
      guideReason('🔋', $r('app.string.ui_guide_keep_alive'), $r('app.string.ui_guide_background_help'))
    }
    Text($r('app.string.ui_guide_installed')).fontSize(12).lineHeight(16)
      .fontColor(AppColors.faint).margin({ top: 16 })
    if (this.denied) {
      Text($r('app.string.ui_guide_mic_denied'))
        .fontSize(13).lineHeight(18).fontColor(AppColors.amber).margin({ top: 16 })
      Text($r('app.string.ui_open_system_settings')).fontSize(13).fontColor(AppColors.primary).padding({ top: 10, bottom: 12 })
        .onClick(() => { this.allow(true); })
    } else if (this.message) {
      Text(this.message).fontSize(13).lineHeight(18).fontColor(AppColors.amber).margin({ top: 16 })
    }
  }

  @Builder
  permissionActions() {
    SheetAction({ label: this.busy ? $r('app.string.ui_requesting') : (this.denied ? $r('app.string.ui_retry') :
      (this.micOk && (this.notifOk || this.notifAsked) ? $r('app.string.ui_continue') : $r('app.string.ui_guide_allow'))),
      available: !this.busy, run: (): void => { this.allow(); } })
  }

  @Builder
  extras() {
    Blank().height(32)
    guideHeading($r('app.string.ui_guide_success'), $r('app.string.ui_guide_finish_help'))
    Blank().height(24)
    GuideCard() {
      guideReason('🔋', $r('app.string.ui_background_activity'), $r('app.string.ui_guide_background_status'))
      guideReason('☁️', $r('app.string.ui_backup_short'), $r('app.string.ui_guide_backup_help'))
      guideReason('📮', $r('app.string.ui_push_short'), $r('app.string.ui_guide_push_help'))
      guideReason('📍', $r('app.string.ui_location_short'), $r('app.string.ui_guide_location_help'))
    }
  }

  @Builder
  extrasActions() {
    SheetAction({ label: $r('app.string.ui_guide_now'), run: (): void => this.go(5) })
    Blank().height(10)
    SheetAction({ label: $r('app.string.ui_guide_skip'), secondary: true, run: (): void => this.done(false, true) })
  }

  @Builder
  keepAlive() {
    Blank().height(24)
    guideHeading($r('app.string.ui_guide_background'), $r('app.string.ui_guide_recents'))
    Blank().height(20)
    GuideCard() {
      guideReason('🎙', $r('app.string.ui_mic'), this.micOk ? $r('app.string.ui_guide_allowed') : $r('app.string.ui_guide_mic_how'))
      guideReason('🔋', $r('app.string.ui_background_recording'), this.running ? $r('app.string.ui_guide_listening') : $r('app.string.ui_guide_background_auto'))
      guideReason('🔔', $r('app.string.ui_notifications'), this.notifOk ? $r('app.string.ui_guide_enabled') : $r('app.string.ui_guide_reminders'))
      if (!this.notifOk) {
        Text($r('app.string.ui_go_settings')).fontSize(13).fontColor(AppColors.primary).enabled(!this.busy)
          .padding({ left: 32, top: 4, bottom: 12 }).onClick(() => { this.retryNotifications(); })
      }
    }
    if (!this.notifOk && this.message) {
      Text(this.message).fontSize(13).lineHeight(18).fontColor(AppColors.amber).margin({ top: 10 })
    }
    Text($r('app.string.ui_guide_checklist'))
      .fontSize(12).lineHeight(16).fontColor(AppColors.faint).margin({ top: 12 })
  }

  @Builder
  enter() {
    SheetAction({ label: $r('app.string.ui_guide_enter'), available: !this.busy, run: (): void => this.done(false, false) })
  }

  build() {
    Column() {
      if (this.step > 0) {
        this.progress()
      }
      Column() {
        if (this.step === 0) {
          GuideLayout({ content: () => { this.welcome() }, actions: () => { this.welcomeActions() } })
        } else if (this.step === 1) {
          GuideLayout({ content: () => { this.permissions() }, actions: () => { this.permissionActions() } })
        } else if (this.step === 2) {
          ModelSetup({ busy: $busy, next: (): void => this.go(3) })
        } else if (this.step === 3) {
          TrySpeech({ since: this.since, next: (): void => this.go(4) })
        } else if (this.step === 4) {
          GuideLayout({ content: () => { this.extras() }, actions: () => { this.extrasActions() } })
        } else {
          GuideLayout({ content: () => { this.keepAlive() }, actions: () => { this.enter() } })
        }
      }.layoutWeight(1).width('100%')
    }.width('100%').height('100%').backgroundColor(AppColors.bg)
  }
}
