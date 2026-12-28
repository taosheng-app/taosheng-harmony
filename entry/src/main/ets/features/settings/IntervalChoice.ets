import { AppColors } from '../../common/AppUi';
import { SettingsTabs } from '../../common/SettingsTabs';
import { UiLanguage } from '../../i18n/UiLanguage';
import { IntervalOptions } from './IntervalOptions';

/** Presets apply immediately. A draft never changes a running schedule until saved. */
@Component
export struct IntervalChoice {
  @Prop speech: boolean = false;
  @Prop @Watch('sync') live: boolean = false;
  @Prop @Watch('sync') minutes: number = 30;
  @State custom: boolean = false;
  @State draft: string = '';
  onApply: (minutes: number) => void = (_minutes: number) => {};

  aboutToAppear(): void {
    this.sync();
  }

  private sync(): void {
    this.custom = IntervalOptions.index(this.speech, this.live, this.minutes) === 3;
    this.draft = this.custom ? String(this.minutes) : '';
  }

  private labels(): ResourceStr[] {
    const items: ResourceStr[] = [];
    for (const m of IntervalOptions.choices(this.speech)) {
      items.push(m === 0 ? $r('app.string.ui_sm_live') : UiLanguage.text($r('app.string.ui_redo_minutes'), [String(m)]));
    }
    items.push($r('app.string.ui_store_custom'));
    return items;
  }

  private active(): boolean {
    return !this.live && Number(this.draft) === this.minutes;
  }

  build() {
    Column({ space: 8 }) {
      SettingsTabs({ titles: this.labels(), neutral: true,
        selected: this.custom ? 3 : IntervalOptions.index(this.speech, this.live, this.minutes),
        onSelect: (i: number) => {
          this.custom = i === 3;
          if (!this.custom) {
            this.draft = '';
            this.onApply(IntervalOptions.choices(this.speech)[i]);
          }
        } })
      if (this.custom) {
        Row({ space: 8 }) {
          TextInput({ placeholder: '20', text: this.draft }).type(InputType.Number).maxLength(3)
            .width(76).height(38).fontSize(16).textAlign(TextAlign.Center)
            .fontColor(AppColors.text).placeholderColor(AppColors.faint).backgroundColor(AppColors.fill)
            .onChange((value: string) => { this.draft = value; })
          Text($r('app.string.ui_interval_unit')).layoutWeight(1).fontSize(14).fontColor(AppColors.sub)
          Button(this.active() ? $r('app.string.ui_interval_active') : $r('app.string.ui_save'))
            .enabled(IntervalOptions.valid(this.draft) && !this.active())
            .height(38).fontSize(14).fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
            .onClick(() => {
              if (IntervalOptions.valid(this.draft) && !this.active()) this.onApply(Number(this.draft));
            })
        }.width('100%')
        Text(!this.draft || IntervalOptions.valid(this.draft) ? $r('app.string.ui_interval_hint') : $r('app.string.ui_interval_error'))
          .width('100%').fontSize(13).lineHeight(18)
          .fontColor(!this.draft || IntervalOptions.valid(this.draft) ? AppColors.faint : AppColors.danger)
      }
    }.width('100%')
  }
}
