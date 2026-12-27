import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { RecordingTimeBound } from './RecordingTimeBound';
import { dayTime, packDay, packClock } from '../../core/recordings/RecordingSelection';
import { RecordCleanup, RecordReview } from '../../core/RecordCleanup';

@Component
export struct RecordCleanupSheet {
  changed: () => void = () => {};
  close: () => void = () => {};
  backup?: () => void;
  @State minutes: number = -1;
  @State start: number = dayTime(packDay(Date.now()));
  @State end: number = Math.floor(Date.now() / 60000) * 60000;
  @State message: string = '';

  private stamp(at: number): string {
    return packDay(at) + ' ' + packClock(at);
  }

  private review(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const now = Date.now();
    const first = this.minutes === -1 ? this.start : this.minutes === 0 ? 1 : now - this.minutes * 60000;
    const end = this.minutes === -1 ? Math.min(now, this.end) : now;
    if (first > end || first < 1) {
      this.message = UiLanguage.text($r('app.string.ui_rp_reverse'));
      return;
    }
    try {
      const plan: RecordReview = RecordCleanup.review(ctx, first, end);
      const count = plan.preview;
      if (count.lines === 0) {
        this.message = UiLanguage.text($r('app.string.ui_store_none'));
        return;
      }
      AlertDialog.show({
        title: $r('app.string.ui_store_record_title'),
        message: (this.minutes === 0 ? UiLanguage.text($r('app.string.ui_rc_all_what')) : this.stamp(first) + ' – ' + this.stamp(end)) + '\n\n' +
          UiLanguage.text($r('app.string.ui_store_record_preview'),
            [count.lines.toString(), count.events.toString(), count.items.toString()]),
        primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
        secondaryButton: {
          value: $r('app.string.ui_delete'), fontColor: AppColors.danger, action: () => this.apply(ctx, plan),
        },
      });
    } catch (e) {
      this.message = UiLanguage.text($r('app.string.ui_store_blocked'));
    }
  }

  private apply(ctx: common.UIAbilityContext, plan: RecordReview): void {
    try {
      const result = RecordCleanup.apply(ctx, plan);
      if (!result) {
        this.message = UiLanguage.text($r('app.string.ui_store_record_changed'));
      } else {
        this.message = UiLanguage.text($r('app.string.ui_store_record_done'),
          [result.lines.toString(), result.events.toString(), result.parts.toString()]);
        if (result.lines !== plan.preview.lines || result.events !== plan.preview.events) {
          this.message += ' ' + UiLanguage.text($r('app.string.ui_store_error'));
        }
        this.changed();
      }
    } catch (e) {
      this.message = UiLanguage.text($r('app.string.ui_store_error'));
    }
  }

  @Builder
  choice(title: Resource, minutes: number) {
    Button(title).height(34).fontSize(13).layoutWeight(1).padding({ left: 1, right: 1 })
      .fontColor(this.minutes === minutes ? AppColors.onSelected : AppColors.text)
      .backgroundColor(this.minutes === minutes ? AppColors.selected : AppColors.cardSoft)
      .onClick(() => { this.minutes = minutes; this.message = ''; })
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Text($r('app.string.ui_store_record_title')).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
        Text($r('app.string.ui_rc_warning')).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
        Text($r('app.string.ui_store_backup_first')).fontSize(15).fontColor(AppColors.primary)
          .padding({ top: 6, bottom: 6 }).onClick(() => {
            this.close();
            if (this.backup) this.backup();
            else router.pushUrl({ url: 'pages/DataPage' });
          })
        Row({ space: 6 }) {
          this.choice($r('app.string.ui_rc_short'), 10)
          this.choice($r('app.string.ui_rc_mid'), 30)
          this.choice($r('app.string.ui_rc_hour'), 60)
          this.choice($r('app.string.ui_store_custom'), -1)
          this.choice($r('app.string.ui_all'), 0)
        }.width('100%')
        if (this.minutes === -1) {
          RecordingTimeBound({ first: true, at: this.start, change: (value: number) => { this.start = value; this.message = ''; } })
          RecordingTimeBound({ first: false, at: this.end, change: (value: number) => { this.end = value; this.message = ''; } })
          if (this.start > this.end) {
            Text($r('app.string.ui_rp_reverse')).fontSize(13).fontColor(AppColors.danger).width('100%')
          }
        }
        Text($r('app.string.ui_rc_scope')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        Text($r('app.string.ui_rc_archive')).fontSize(13).lineHeight(19).fontColor(AppColors.amber).width('100%')
        Button($r('app.string.ui_rc_preview')).enabled(this.minutes !== -1 || this.start <= this.end).fontSize(15).fontColor(AppColors.danger)
          .width('100%').height(46).backgroundColor(AppColors.cardSoft).onClick(() => this.review())
        if (this.message) {
          Text(this.message).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
        }
      }.padding({ left: 20, right: 20, top: 8, bottom: 32 }).width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').align(Alignment.TopStart)
  }
}
