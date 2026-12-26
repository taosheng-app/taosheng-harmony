/** 主壳上的首次引导。返回键、冷启动进度和采集生命周期由 MainShell 统一管理。 */
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { AppColors } from '../common/AppUi';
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
  @State message: string = '';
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
          this.message = '通知尚未开启，待办提醒可能无法送达。稍后也可以在系统设置中开启。';
          return;
        }
      }
      this.go(2);
    } catch (e) {
      this.denied = !allAllowed(MIC);
      this.message = this.denied ? '' : '权限状态暂时不可用，请重试。';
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
    this.message = this.notifOk ? '' : '请到系统设置的“通知与状态栏”里允许涛声发送通知。';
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
    .accessibilityText('第 ' + Math.min(this.step, 4) + ' 步，共 4 步')
  }

  @Builder
  welcomeLine(icon: string, label: string) {
    Row({ space: 12 }) {
      Text(icon).fontSize(16).lineHeight(22)
      Text(label).fontSize(15).lineHeight(21).layoutWeight(1).fontColor(AppColors.sub)
    }.width('100%').padding({ top: 6, bottom: 6 })
  }

  @Builder
  welcome() {
    Blank().height(48)
    Row({ space: 5 }) {
      ForEach([14, 26, 38, 22, 32, 16], (h: number) => {
        Text('').width(5).height(h).borderRadius(3).backgroundColor(Color.White)
      }, (h: number): string => h.toString())
    }.width(84).height(84).borderRadius(24).justifyContent(FlexAlign.Center).backgroundColor(AppColors.primary)
    Text('涛声').fontSize(34).fontWeight(FontWeight.Bold).fontColor(AppColors.text).margin({ top: 28 })
    Text('全天听你说的话，整理成一件件事和待办。').fontSize(16).lineHeight(22)
      .fontWeight(FontWeight.Medium).fontColor(AppColors.text).margin({ top: 10, bottom: 28 })
    this.welcomeLine('🎙', '有人说话才录，没人说话不录')
    this.welcomeLine('🔒', '默认在本机转写，录音留在手机里')
    this.welcomeLine('✨', '自动整理成事件、待办和每日回顾')
  }

  @Builder
  welcomeActions() {
    SheetAction({ label: '开始', run: (): void => this.go(1) })
    Text('换手机了？从备份恢复').fontSize(13).lineHeight(18).fontColor(AppColors.primary)
      .width('100%').textAlign(TextAlign.Center).padding({ top: 14, bottom: 8 })
      .onClick(() => this.done(true, false))
  }

  @Builder
  permissions() {
    Blank().height(24)
    guideHeading('先打开几项必要权限', '系统会依次弹出确认。允许后，涛声会在后台开始聆听。')
    Blank().height(24)
    GuideCard() {
      guideReason('🎙', '麦克风', '用来录下说话的声音。必需。')
      guideReason('🔔', '通知', '显示后台运行状态，也用来提醒待办。')
      guideReason('🔋', '不被系统关掉', '录音时启用鸿蒙长时任务，支持切到后台和锁屏后继续收音。')
    }
    Text('本机转写模型已随包安装，无需再下载。').fontSize(12).lineHeight(16)
      .fontColor(AppColors.faint).margin({ top: 16 })
    if (this.denied) {
      Text('没有麦克风权限，涛声就录不了音。可以再试一次，或到系统设置里手动打开。')
        .fontSize(13).lineHeight(18).fontColor(AppColors.amber).margin({ top: 16 })
      Text('去系统设置').fontSize(13).fontColor(AppColors.primary).padding({ top: 10, bottom: 12 })
        .onClick(() => { this.allow(true); })
    } else if (this.message) {
      Text(this.message).fontSize(13).lineHeight(18).fontColor(AppColors.amber).margin({ top: 16 })
    }
  }

  @Builder
  permissionActions() {
    SheetAction({ label: this.busy ? '正在请求…' : (this.denied ? '再试一次' :
      (this.micOk && (this.notifOk || this.notifAsked) ? '继续' : '允许并继续')),
      available: !this.busy, run: (): void => { this.allow(); } })
  }

  @Builder
  extras() {
    Blank().height(32)
    guideHeading('基本设置好了 🎉', '还有几项可以让涛声更好用，要现在设置吗？以后也能在设置里找到。')
    Blank().height(24)
    GuideCard() {
      guideReason('🔋', '后台保活', '检查录音和通知状态，了解如何保持后台运行。')
      guideReason('☁️', '备份', '换手机、误删后可以恢复文字和设置。')
      guideReason('📮', '推送', '把每日回顾送到常用的邮箱或网盘。')
      guideReason('📍', '足迹', '记下每天去过哪，事件上显示当时在哪。')
    }
  }

  @Builder
  extrasActions() {
    SheetAction({ label: '现在设置', run: (): void => this.go(5) })
    Blank().height(10)
    SheetAction({ label: '直接开始', secondary: true, run: (): void => this.done(false, true) })
  }

  @Builder
  keepAlive() {
    Blank().height(24)
    guideHeading('让涛声在后台不被关掉', '录音期间请保留后台任务，避免从最近任务中清理涛声。')
    Blank().height(20)
    GuideCard() {
      guideReason('🎙', '麦克风', this.micOk ? '✓ 已允许' : '请到系统设置里打开麦克风权限。')
      guideReason('🔋', '后台录音', this.running ? '✓ 正在聆听' : '录音开始后会自动申请后台长时任务。')
      guideReason('🔔', '通知', this.notifOk ? '✓ 已开启' : '待办到点后，涛声会通过通知提醒你。')
      if (!this.notifOk) {
        Text('去设置').fontSize(13).fontColor(AppColors.primary).enabled(!this.busy)
          .padding({ left: 32, top: 4, bottom: 12 }).onClick(() => { this.retryNotifications(); })
      }
    }
    if (!this.notifOk && this.message) {
      Text(this.message).fontSize(13).lineHeight(18).fontColor(AppColors.amber).margin({ top: 10 })
    }
    Text('备份、推送、足迹可以在今天页顶部的“继续完善”里接着设置。')
      .fontSize(12).lineHeight(16).fontColor(AppColors.faint).margin({ top: 12 })
  }

  @Builder
  enter() {
    SheetAction({ label: '进入涛声', available: !this.busy, run: (): void => this.done(false, false) })
  }

  build() {
    Column() {
      if (this.step > 0) {
        this.progress()
      }
      Column() {
        if (this.step === 0) {
          GuideLayout({ content: this.welcome, actions: this.welcomeActions })
        } else if (this.step === 1) {
          GuideLayout({ content: this.permissions, actions: this.permissionActions })
        } else if (this.step === 2) {
          ModelSetup({ busy: $busy, next: (): void => this.go(3) })
        } else if (this.step === 3) {
          TrySpeech({ since: this.since, next: (): void => this.go(4) })
        } else if (this.step === 4) {
          GuideLayout({ content: this.extras, actions: this.extrasActions })
        } else {
          GuideLayout({ content: this.keepAlive, actions: this.enter })
        }
      }.layoutWeight(1).width('100%')
    }.width('100%').height('100%').backgroundColor(AppColors.bg)
  }
}
