import { AppColors } from '../../common/AppUi';
import { packClock, packDay } from '../../core/recordings/RecordingSelection';

@Component
export struct RecordingTimeBound {
  @Prop first: boolean = true;
  @Prop at: number = 0;
  @Prop minTime: number = 1;
  change: (time: number) => void = () => {};

  private date(): void {
    const at = new Date(this.at);
    DatePickerDialog.show({
      start: new Date(this.minTime), end: new Date(), selected: at,
      onAccept: (v: DatePickerResult) => {
        if (v.year === undefined || v.month === undefined || v.day === undefined) return;
        this.change(new Date(v.year, v.month, v.day, at.getHours(), at.getMinutes()).getTime());
      }
    });
  }

  private time(): void {
    const at = new Date(this.at);
    TimePickerDialog.show({ selected: at, useMilitaryTime: true,
      onAccept: (v: TimePickerResult) => {
        if (v.hour === undefined || v.minute === undefined) return;
        at.setHours(v.hour, v.minute, 0, 0);
        this.change(at.getTime());
      }
    });
  }

  build() {
    Row({ space: 10 }) {
      Text(this.first ? $r('app.string.ui_rp_from') : $r('app.string.ui_rp_to')).fontSize(14).fontColor(AppColors.sub)
      Button(packDay(this.at)).fontSize(14).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
        .layoutWeight(1).height(36).borderRadius(12).onClick(() => this.date())
      Button(packClock(this.at)).fontSize(14).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
        .width('30%').height(36).borderRadius(12).onClick(() => this.time())
    }.width('100%')
  }
}
