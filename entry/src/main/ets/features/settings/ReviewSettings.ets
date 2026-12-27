import { common } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { SectionCard, AppColors } from '../../common/AppUi';
import { ShellNav } from '../../common/ShellNav';
import { AppFlags, Settings } from '../../core/Settings';
import { ReviewDelivery } from '../../core/ReviewDelivery';
import { reviewWindow } from '../../core/ReviewScope';
import { SegmentStore } from '../../core/SegmentStore';
import { localSlot } from '../../core/WallClock';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct ReviewSettings {
  @Link on: boolean;
  @Link time: string;
  @State private notify: boolean = AppFlags.reviewNotify;
  @State private dayOffset: number = 0;
  @State private generating: boolean = false;
  @State private prompt: boolean = false;
  @State private note: string = '';
  @State private result: string = '';
  @State private error: boolean = false;
  private options: string[] = ['21:00', '22:00', '23:00'];

  private setTime(value: string): void {
    Settings.saveAutoDiaryAt(getContext() as common.UIAbilityContext, value);
    this.time = AppFlags.autoDiaryAt;
    this.reset();
  }

  private choose(): void {
    const current = Settings.clockMin(this.time);
    TimePickerDialog.show({
      selected: new Date(2000, 0, 1, Math.floor(current / 60), current % 60),
      useMilitaryTime: true,
      onAccept: (pick: TimePickerResult): void => {
        this.setTime(String(pick.hour).padStart(2, '0') + ':' + String(pick.minute).padStart(2, '0'));
      }
    });
  }

  private async setNotification(value: boolean): Promise<void> {
    if (this.prompt) return;
    this.prompt = true;
    const ctx = getContext() as common.UIAbilityContext;
    try {
      if (value && !await notificationManager.isNotificationEnabled()) {
        await notificationManager.requestEnableNotification(ctx);
        if (!await notificationManager.isNotificationEnabled()) throw new Error('disabled');
      }
      this.notify = value;
      Settings.saveReviewNotify(ctx, value);
    } catch (_) {
      this.notify = false;
      Settings.saveReviewNotify(ctx, false);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.ui_rev_denied') });
    } finally { this.prompt = false; }
  }

  private reset(): void {
    this.result = '';
    this.note = '';
    this.error = false;
  }

  private day(offset: number): string {
    return SegmentStore.dayOf(localSlot(Date.now(), 720, -offset));
  }

  private label(offset: number): string {
    return offset === 0 ? UiLanguage.text($r('app.string.ui_today')) : offset === 1 ? UiLanguage.text($r('app.string.ui_yesterday')) : UiLanguage.text($r('app.string.ui_before_yesterday'));
  }

  private async generate(): Promise<void> {
    if (this.generating) return;
    this.reset();
    this.generating = true;
    const day = this.day(this.dayOffset);
    this.note = UiLanguage.text($r('app.string.ui_rev_preparing'));
    try {
      const out = await ReviewDelivery.manual(getContext() as common.UIAbilityContext, day, () => {
        this.note = UiLanguage.text($r('app.string.ui_rev_writing'));
      });
      if (out.doc?.ok) {
        this.result = day;
        this.note = out.partial ? UiLanguage.text($r('app.string.ui_rev_partial')) : UiLanguage.text($r('app.string.ui_rev_ready'), [day]);
      } else {
        this.error = true;
        this.note = out.busy ? UiLanguage.text($r('app.string.ui_rev_busy')) : out.doc?.err || UiLanguage.text($r('app.string.ui_rev_failed'));
      }
    } catch (_) {
      this.error = true;
      this.note = UiLanguage.text($r('app.string.ui_rev_failed'));
    } finally { this.generating = false; }
  }

  @Builder
  pill(label: string, selected: boolean, action: () => void) {
    Text(label).fontSize(13).fontWeight(selected ? 600 : 400)
      .fontColor(selected ? AppColors.text : AppColors.sub)
      .backgroundColor(selected ? AppColors.card : Color.Transparent).borderRadius(20)
      .padding({ top: 8, bottom: 8, left: 5, right: 5 }).textAlign(TextAlign.Center)
      .layoutWeight(1).accessibilitySelected(selected).onClick(action)
  }

  build() {
    Column({ space: 18 }) {
      SectionCard({ title: $r('app.string.ui_rev_time') }) {
        Row({ space: 2 }) {
          ForEach(this.options, (item: string) => {
            this.pill(item, this.time === item, () => { this.setTime(item); })
          }, (item: string) => item)
          this.pill(this.options.includes(this.time) ? UiLanguage.text($r('app.string.ui_store_custom')) : this.time,
            !this.options.includes(this.time), () => { this.choose(); })
        }.width('100%').padding(3).borderRadius(22).backgroundColor(AppColors.cardSoft)
          .enabled(!this.generating)
        Row({ space: 14 }) {
          Column({ space: 4 }) {
            Text($r('app.string.ui_rev_auto')).fontSize(15).fontColor(AppColors.text)
            Text($r('app.string.ui_rev_help')).fontSize(12).lineHeight(18).fontColor(AppColors.sub)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.on }).selectedColor(AppColors.primary)
            .onChange((enabled: boolean) => {
              Settings.saveAutoDiary(getContext() as common.UIAbilityContext, enabled);
              this.on = enabled;
            })
        }.width('100%')
        Row({ space: 14 }) {
          Column({ space: 4 }) {
            Text($r('app.string.ui_rev_notify')).fontSize(15).fontColor(AppColors.text)
            Text($r('app.string.ui_rev_notice')).fontSize(12).lineHeight(18).fontColor(AppColors.sub)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.notify }).selectedColor(AppColors.primary)
            .enabled(!this.prompt && this.on)
            .onChange((enabled: boolean) => { this.setNotification(enabled); })
        }.width('100%').opacity(this.on ? 1 : 0.5)
      }
      SectionCard({ title: $r('app.string.ui_rev_manual') }) {
        Row({ space: 2 }) {
          ForEach([0, 1, 2], (item: number) => {
            this.pill(this.label(item), this.dayOffset === item, () => {
              if (this.dayOffset !== item) this.reset();
              this.dayOffset = item;
            })
          }, (item: number) => String(item))
        }.width('100%').padding(3).borderRadius(22).backgroundColor(AppColors.cardSoft).enabled(!this.generating)
        Text(reviewWindow(this.day(this.dayOffset), this.time).label)
          .fontSize(12).fontColor(AppColors.sub).width('100%')
        Button(UiLanguage.text($r('app.string.ui_rev_generate'), [this.label(this.dayOffset)])).fontSize(14)
          .backgroundColor(AppColors.primary).enabled(!this.generating).onClick(() => { this.generate(); })
        if (this.note) {
          Text(this.note).fontColor(this.error ? AppColors.danger : AppColors.sub).fontSize(12)
        }
        if (this.result) {
          Text($r('app.string.ui_rev_open')).fontColor(AppColors.primary).fontSize(14)
            .onClick(() => { ShellNav.requestMemory({ day: this.result, goTab: 3, goReview: 'true' }); })
        }
        Text($r('app.string.ui_rev_older')).fontSize(12).fontColor(AppColors.faint)
      }
    }.width('100%')
  }
}
