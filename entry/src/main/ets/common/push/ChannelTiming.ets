import { AppColors } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { PushDaily, PushTiming } from '../../core/PushDaily';
import { topicLabel } from '../../core/push/PushContent';
import { Choices, minutePicker } from './ChannelControls';
import { channelTime, optionName } from './ChannelLabels';

@Component
export struct ChannelTiming {
  @Prop topic: string;
  @Prop value: PushTiming;
  @State expanded: boolean = false;
  @Prop local: boolean = false;
  private gaps: number[] = [5, 15, 30, 60, 120, 240];
  private weekdays: number[] = [1, 2, 3, 4, 5, 6, 7];
  changed: (value: PushTiming) => void = () => {};

  private label(): string {
    const t = this.value;
    let detail = '';
    if (t.type === 'change') detail = UiLanguage.text($r('app.string.ui_redo_minutes'), [String(t.gap)]);
    if (t.type === 'today') detail = t.times.map((m: number): string => channelTime(m)).join('  ');
    if (t.type === 'yesterday') detail = channelTime(t.at);
    return optionName(t.type) + (detail ? ' · ' + detail : '');
  }

  private adjust(index: number): void {
    const times = this.value.times.slice();
    minutePicker(index < 0 ? 1320 : times[index], (v: number) => {
      if (index < 0) times.push(v);
      else times[index] = v;
      this.changed(PushDaily.timingToday(Array.from(new Set(times)).sort((a: number, b: number) => a - b),
        this.value.weekdays));
    });
  }

  private selectDay(day: number): void {
    const current = this.value.weekdays.slice();
    const next = current.includes(day) ? current.filter(n => n !== day) : current.concat([day]);
    this.changed(PushDaily.timingToday(this.value.times, next.length === 7 ? [] : next));
  }

  private setType(type: string): void {
    if (type === this.value.type) return;
    if (type === 'change') this.changed(PushDaily.timingChange(30));
    if (type === 'today') this.changed(PushDaily.timingToday([1320]));
    if (type === 'yesterday') this.changed(PushDaily.timingYesterday(480));
    if (type === 'manual') this.changed(PushDaily.timingManual());
  }

  @Builder
  today() {
    ForEach(this.value.times, (time: number, index: number) => {
      Row({ space: 8 }) {
        Text(channelTime(time)).fontSize(17).fontWeight(500).fontColor(AppColors.primary).layoutWeight(1)
          .onClick(() => { this.adjust(index); })
        if (this.value.times.length > 1) {
          Button($r('app.string.ui_imp_remove')).height(30).fontSize(12).backgroundColor(AppColors.cardSoft)
            .fontColor(AppColors.sub).onClick(() => {
              this.changed(PushDaily.timingToday(this.value.times.filter(n => n !== time), this.value.weekdays));
            })
        }
      }.width('100%').constraintSize({ minHeight: 36 })
    }, (time: number, index: number) => String(time) + ':' + index)
    if (this.value.times.length < 24) {
      Button($r('app.string.ui_ch_add_time')).height(32).fontSize(13).backgroundColor(AppColors.primarySoft)
        .fontColor(AppColors.primary).onClick(() => { this.adjust(-1); })
    }
    Text(this.value.weekdays.length ? $r('app.string.ui_ch_days') : $r('app.string.ui_ch_every')).fontSize(13)
      .fontColor(AppColors.sub).width('100%')
    Row({ space: 4 }) {
      ForEach(this.weekdays, (day: number) => {
        Button(UiLanguage.text($r('app.string.ui_sc_weekdays')).split(' ')[day - 1]).layoutWeight(1).height(34)
          .fontSize(13).padding(0).fontColor(this.value.weekdays.includes(day) ? AppColors.onAccent : AppColors.sub)
          .backgroundColor(this.value.weekdays.includes(day) ? AppColors.primary : AppColors.cardSoft)
          .onClick(() => { this.selectDay(day); })
      }, (day: number) => String(day))
    }.width('100%')
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text(topicLabel(this.topic)).fontSize(15).fontColor(AppColors.text).layoutWeight(2)
        Text(this.label()).fontSize(13).fontColor(AppColors.sub).layoutWeight(3).textAlign(TextAlign.End)
        Text(this.expanded ? '⌃' : '›').fontSize(18).fontColor(AppColors.faint)
      }.width('100%').constraintSize({ minHeight: 40 }).onClick(() => { this.expanded = !this.expanded; })
      if (this.expanded) {
        Choices({ current: this.value.type, values: this.topic === 'records' || this.topic === 'lines' ?
          ['change', 'today', 'yesterday', 'manual'] : ['change', 'today', 'manual'],
          changed: (v: string) => { this.setType(v); } })
        if (this.value.type === 'today') {
          this.today()
        } else if (this.value.type === 'yesterday') {
          Button(channelTime(this.value.at)).backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
            .height(36).onClick(() => {
              minutePicker(this.value.at, (m: number) => { this.changed(PushDaily.timingYesterday(m)); });
            })
        } else if (this.value.type === 'change') {
          Text($r('app.string.ui_ch_gap')).fontSize(13).fontColor(AppColors.sub).width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.local ? this.gaps : this.gaps.slice(1), (gap: number) => {
              Button(UiLanguage.text($r('app.string.ui_redo_minutes'), [String(gap)]))
                .fontSize(13).height(32).fontColor(this.value.gap === gap ? AppColors.onAccent : AppColors.sub)
                .backgroundColor(this.value.gap === gap ? AppColors.primary : AppColors.cardSoft)
                .margin({ right: 6, bottom: 6 }).onClick(() => { this.changed(PushDaily.timingChange(gap)); })
            }, (gap: number) => String(gap))
          }.width('100%')
        }
      }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}
