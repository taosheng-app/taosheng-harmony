import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { SegmentStore } from '../../core/SegmentStore';
import { RecordCleanup, RecordReview } from '../../core/RecordCleanup';

@Component
export struct RecordCleanupSheet {
  changed: () => void = () => {};
  close: () => void = () => {};
  @State start: number = Date.now();
  @State end: number = Date.now();
  @State message: string = '';

  private pick(from: boolean): void {
    const selected = new Date(from ? this.start : this.end);
    DatePickerDialog.show({
      start: new Date(1970, 0, 2), end: new Date(), selected: selected,
      onAccept: (result: DatePickerResult) => {
        const next: number = new Date(result.year ?? selected.getFullYear(), result.month ?? selected.getMonth(),
          result.day ?? selected.getDate()).getTime();
        if (from) {
          this.start = next;
        } else {
          this.end = next;
        }
        this.message = '';
      },
    });
  }

  private review(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const first: Date = new Date(this.start);
    first.setHours(0, 0, 0, 0);
    const end: Date = new Date(this.end);
    end.setHours(23, 59, 59, 999);
    if (first > end) {
      this.message = UiLanguage.text($r('app.string.ui_store_record_invalid'));
      return;
    }
    try {
      const plan: RecordReview = RecordCleanup.review(ctx, first.getTime(), Math.min(Date.now(), end.getTime()));
      const count = plan.preview;
      if (count.lines === 0) {
        this.message = UiLanguage.text($r('app.string.ui_store_none'));
        return;
      }
      AlertDialog.show({
        title: $r('app.string.ui_store_record_title'),
        message: SegmentStore.dayOf(this.start) + ' – ' + SegmentStore.dayOf(this.end) + '\n\n' +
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
  dateRow(label: Resource, ms: number, from: boolean) {
    Row({ space: 8 }) {
      Text(label).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
      Text(SegmentStore.dayOf(ms)).fontSize(15).fontColor(AppColors.primary)
      Text('›').fontSize(19).fontColor(AppColors.faint)
    }.constraintSize({ minHeight: 44 }).width('100%').onClick(() => this.pick(from))
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Text($r('app.string.ui_store_record_title')).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
        Text($r('app.string.ui_store_record_warning')).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
        Text($r('app.string.ui_store_backup_first')).fontSize(15).fontColor(AppColors.primary)
          .padding({ top: 6, bottom: 6 }).onClick(() => {
            this.close();
            router.pushUrl({ url: 'pages/DataPage' });
          })
        this.dateRow($r('app.string.ui_store_record_from'), this.start, true)
        this.dateRow($r('app.string.ui_store_record_until'), this.end, false)
        Button($r('app.string.ui_store_check')).fontSize(15).fontColor(AppColors.danger)
          .width('100%').height(46).backgroundColor(AppColors.cardSoft).onClick(() => this.review())
        if (this.message) {
          Text(this.message).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
        }
      }.padding({ left: 20, right: 20, top: 8, bottom: 32 }).width('100%').alignItems(HorizontalAlign.Start)
    }.height('100%').width('100%').align(Alignment.TopStart)
  }
}
