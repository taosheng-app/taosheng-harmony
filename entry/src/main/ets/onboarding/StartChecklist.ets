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
  label: string;
  detail: string;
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
      steps.push({ label: '开始聆听', detail: '允许麦克风和通知，有人说话才会录', page: 'capture', done: false });
    }
    if (!AsrRouter.ready(ctx)) {
      steps.push({ label: '选择转写方式', detail: '用本机模型转写，或配置云端转写', page: 'transcript', done: false });
    }
    if (Providers.ordered().length === 0) {
      steps.push({ label: '设置整理模型', detail: '填一个大模型密钥，把原话整理成事和待办', page: 'model', done: false });
    }
    if (AsrRouter.isLocal()) {
      steps.push({ label: '区分说话人', detail: '转写时分出不同的人', page: 'transcript', done: AppFlags.separateSpeakers });
    }
    steps.push({ label: '后台不被关掉', detail: '允许通知，查看后台录音状态', page: 'capture', done: notifications });
    steps.push({ label: '设置备份', detail: '定期保存记录，换手机也能恢复', page: 'backup', done: AppFlags.lastBackupAt > 0 });
    const mail: MailCfg = MailPush.load(ctx);
    const channelReady: boolean = AppFlags.pushChannel === 'mail' ? mail.enabled && mailReady(mail) : Nutstore.load(ctx);
    steps.push({ label: '设置推送', detail: '把每日回顾送到邮箱或网盘', page: 'push', done: channelReady && AppFlags.autoPush });
    steps.push({ label: '足迹', detail: '记下每天去过哪，事件上显示当时在哪', page: 'location', done: AppFlags.locationOn });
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
            Text('继续完善').fontSize(16).lineHeight(22).fontColor(AppColors.text).fontWeight(FontWeight.Medium)
            Text(`${this.completed} / ${this.steps.length}`).fontSize(12).fontColor(AppColors.primary)
            Blank()
            Text('不再显示').fontSize(12).lineHeight(16).fontColor(AppColors.faint).padding(6)
              .onClick(() => Settings.dismissStartChecklist(getContext(this) as common.UIAbilityContext, true))
          }.width('100%')
          Row({ space: 4 }) {
            ForEach(this.steps, (step: SetupStep) => {
              Text('').layoutWeight(1).height(4).borderRadius(2)
                .backgroundColor(step.done ? AppColors.primary : AppColors.track)
            }, (s: SetupStep): string => s.page + s.label + s.done.toString())
          }.width('100%').padding({ top: 6, bottom: 6 })
          ForEach(this.steps, (step: SetupStep, i: number) => {
            this.stepRow(step, i)
          }, (s: SetupStep, i: number): string => s.label + i.toString() + s.done.toString())
        }
        Blank().height(16)
      }
    }.width('100%')
  }
}
