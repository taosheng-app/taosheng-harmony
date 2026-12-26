import { common } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { AppColors } from '../common/AppUi';
import { ShellNav } from '../common/ShellNav';
import { AsrRouter } from '../core/AsrRouter';
import { MailCfg, MailPush, mailReady } from '../core/MailPush';
import { Nutstore } from '../core/Nutstore';
import { Providers } from '../core/Providers';
import { AppFlags, Settings } from '../core/Settings';
import { GuideCard } from './GuideLayout';

interface SetupStep {
  label: Resource;
  detail: Resource;
  page: string;
  done: boolean;
}

/** 首页只检查当前配置是否完整，不参与任何采集或后台任务。 */
@Component
export struct StartChecklist {
  @Prop @Watch('refresh') active: boolean = false;
  @Prop @Watch('refresh') showSeq: number = 0;
  @StorageProp('checklistRefresh') @Watch('refresh') revision: number = 0;
  @StorageProp('startChecklistDismissed') @Watch('refresh') dismissed: boolean = false;
  @StorageProp('recordRunning') @Watch('refresh') running: boolean = false;
  @StorageProp('sleepMonitorOn') @Watch('refresh') sleeping: boolean = false;
  @State steps: SetupStep[] = [];
  @State completed: number = 0;
  @State upcoming: number = 0;
  private request: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  aboutToDisappear(): void {
    this.request++;
  }

  private async refresh(): Promise<void> {
    const seq: number = ++this.request;
    if (this.dismissed || AppFlags.startChecklistDismissed || !AppFlags.onboarded) {
      this.steps = [];
      return;
    }
    if (!this.active) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    let notifications: boolean = false;
    try {
      notifications = await notificationManager.isNotificationEnabled();
    } catch (e) {
      notifications = false;
    }
    if (seq !== this.request) {
      return;
    }
    const steps: SetupStep[] = [];
    if (!this.running && !this.sleeping) {
      steps.push({ label: $r('app.string.ui_guide_begin'), detail: $r('app.string.ui_guide_begin_help'), page: 'capture', done: false });
    }
    if (!AsrRouter.ready(ctx)) {
      steps.push({ label: $r('app.string.ui_guide_asr'), detail: $r('app.string.ui_guide_asr_help'), page: 'transcript', done: false });
    }
    if (Providers.ordered().length === 0) {
      steps.push({ label: $r('app.string.ui_guide_summary'), detail: $r('app.string.ui_guide_summary_help'), page: 'model', done: false });
    }
    if (AsrRouter.isLocal()) {
      steps.push({ label: $r('app.string.ui_guide_speakers'), detail: $r('app.string.ui_guide_speaker_help'), page: 'transcript', done: AppFlags.separateSpeakers });
    }
    steps.push({ label: $r('app.string.ui_guide_stay_active'), detail: $r('app.string.ui_guide_check_background'), page: 'capture', done: notifications });
    steps.push({ label: $r('app.string.ui_guide_backup'), detail: $r('app.string.ui_guide_restore_help'), page: 'backup', done: AppFlags.lastBackupAt > 0 });
    const mail: MailCfg = MailPush.load(ctx);
    const channelReady: boolean = AppFlags.pushChannel === 'mail' ? mail.enabled && mailReady(mail) : Nutstore.load(ctx);
    steps.push({ label: $r('app.string.ui_guide_delivery'), detail: $r('app.string.ui_guide_delivery_help'), page: 'push', done: channelReady && AppFlags.autoPush });
    steps.push({ label: $r('app.string.ui_location_short'), detail: $r('app.string.ui_guide_location_tip'), page: 'location', done: AppFlags.locationOn });
    this.completed = steps.filter((s: SetupStep) => s.done).length;
    this.upcoming = steps.findIndex((s: SetupStep) => !s.done);
    if (this.completed === steps.length) {
      this.steps = [];
      Settings.dismissStartChecklist(ctx, true);
    } else {
      this.steps = steps;
    }
  }

  @Builder
  stepRow(step: SetupStep, pos: number) {
    Row({ space: 12 }) {
      Text(step.done ? '✓' : (pos + 1).toString()).fontSize(12).fontWeight(FontWeight.Medium)
        .width(24).height(24).borderRadius(12).textAlign(TextAlign.Center)
        .fontColor(step.done ? AppColors.success : (pos === this.upcoming ? AppColors.onAccent : AppColors.primary))
        .backgroundColor(step.done ? AppColors.successSoft : (pos === this.upcoming ? AppColors.primary : AppColors.primarySoft))
      Column() {
        Text(step.label).fontSize(15).lineHeight(21)
          .fontWeight(pos === this.upcoming ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(step.done ? AppColors.faint : AppColors.text)
        if (!step.done) {
          Text(step.detail).fontSize(12).lineHeight(16).fontColor(AppColors.sub)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (!step.done) {
        Text('›').fontSize(16).fontColor(AppColors.faint)
      }
    }.width('100%').padding({ top: 10, bottom: 10 }).alignItems(VerticalAlign.Top)
    .onClick(() => ShellNav.requestSettingsPage(step.page))
  }

  build() {
    Column() {
      if (this.steps.length > 0 && !this.dismissed) {
        GuideCard({ inset: 10 }) {
          Row({ space: 8 }) {
            Text($r('app.string.ui_guide_finish')).fontSize(16).lineHeight(22).fontColor(AppColors.text).fontWeight(FontWeight.Medium)
            Text(`${this.completed} / ${this.steps.length}`).fontSize(12).fontColor(AppColors.primary)
            Blank()
            Text($r('app.string.ui_guide_hide')).fontSize(12).lineHeight(16).fontColor(AppColors.faint).padding(6)
              .onClick(() => Settings.dismissStartChecklist(getContext(this) as common.UIAbilityContext, true))
          }.width('100%')
          Row({ space: 4 }) {
            ForEach(this.steps, (step: SetupStep) => {
              Text('').layoutWeight(1).height(4).borderRadius(2)
                .backgroundColor(step.done ? AppColors.primary : AppColors.track)
            }, (s: SetupStep): string => s.page + s.label.id.toString() + s.done.toString())
          }.width('100%').padding({ top: 6, bottom: 6 })
          ForEach(this.steps, (step: SetupStep, i: number) => {
            this.stepRow(step, i)
          }, (s: SetupStep, i: number): string => s.label.id.toString() + i.toString() + s.done.toString())
        }
        Blank().height(16)
      }
    }.width('100%')
  }
}
