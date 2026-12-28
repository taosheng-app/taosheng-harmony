import { Modules, Part } from '../../core/modules/Modules';
import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { SettingsTabs } from '../SettingsTabs';

@Component
export struct SpeechLimit {
  @Prop @Watch('reset') cap: number = 0;
  @State setting: boolean = false;
  @State value: string = '';
  onLimit: (n: number) => void = () => {};

  aboutToAppear(): void { this.reset(); }
  private reset(): void {
    this.setting = this.cap > 0;
    this.value = this.cap > 0 ? String(this.cap) : '';
  }

  build() {
    Column({ space: 8 }) {
      Text($r('app.string.ui_oc_cap')).fontSize(14).fontWeight(500).fontColor(AppColors.text).width('100%')
      SettingsTabs({ titles: [$r('app.string.ui_ch_no_limit'), $r('app.string.ui_store_custom')], selected: this.setting ? 1 : 0,
        onSelect: (i: number) => {
          this.setting = i === 1;
          if (i === 0) { this.value = ''; this.onLimit(0); }
        } })
      if (this.setting) {
        Row({ space: 8 }) {
          TextInput({ text: this.value, placeholder: $r('app.string.ui_oc_points') }).type(InputType.Number)
            .layoutWeight(1).maxLength(4).onChange((s: string) => { this.value = s; })
          Button($r('app.string.ui_save')).fontSize(14).backgroundColor(AppColors.primary).fontColor(AppColors.onAccent)
            .enabled(/^[1-9][0-9]{0,3}$/.test(this.value)).onClick(() => { this.onLimit(Number(this.value)); })
        }.width('100%')
      }
      Text($r('app.string.ui_oc_cap_help')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
    }.width('100%')
  }
}


@Component
export struct ServiceChoices {
  @Prop speech: boolean = false;
  @Prop digest: boolean = false;
  @Prop ask: boolean = false;
  @Prop busy: boolean = false;
  @Prop cap: number = 0;
  @State confirmSpeech: boolean = false;
  onSelect: (scope: string, on: boolean) => void = () => {};
  onLimit: (value: number) => void = () => {};

  private selected(scope: string): boolean {
    if (scope === 'asr') return this.speech || this.confirmSpeech;
    return scope === 'digest' ? this.digest : this.ask;
  }

  @Builder
  choice(label: Resource, scope: string) {
    Row({ space: 12 }) {
      Text(label).fontSize(15).lineHeight(22).layoutWeight(1).fontColor(AppColors.text)
      Toggle({ type: ToggleType.Switch, isOn: this.selected(scope) })
        .accessibilityText(label).selectedColor(AppColors.primary).enabled(!this.busy || this.selected(scope))
        .onChange((on: boolean) => {
          if (on === this.selected(scope)) return;
          if (scope === 'asr' && (on || this.confirmSpeech)) this.confirmSpeech = on;
          else this.onSelect(scope, on);
        })
    }.width('100%')
  }

  build() {
    SectionCard({ title: $r('app.string.ui_oc_use') }) {
      if (Modules.has(Part.Speech)) {
        this.choice($r('app.string.ui_oc_asr'), 'asr')
        if (this.confirmSpeech && !this.speech) {
          Text($r('app.string.ui_oc_asr_ask')).fontSize(14).lineHeight(21).fontColor(AppColors.text).width('100%')
          Row({ space: 8 }) {
            Button($r('app.string.ui_cancel')).fontSize(14).layoutWeight(1).backgroundColor(AppColors.fill)
              .fontColor(AppColors.sub).onClick(() => { this.confirmSpeech = false; })
            Button($r('app.string.ui_oc_select')).fontSize(14).layoutWeight(1).backgroundColor(AppColors.primary)
              .fontColor(AppColors.onAccent).enabled(!this.busy).onClick(() => {
                this.confirmSpeech = false;
                this.onSelect('asr', true);
              })
          }.width('100%')
        }
        Text($r('app.string.ui_oc_asr_help')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
        SpeechLimit({ cap: this.cap, onLimit: this.onLimit })
      }
      if (Modules.has(Part.Speech) && (Modules.has(Part.Digest) || Modules.has(Part.Ask))) {
        Divider().color(AppColors.line)
      }
      if (Modules.has(Part.Digest)) {
        this.choice($r('app.string.ui_oc_use_llm'), 'digest')
      }
      if (Modules.has(Part.Ask)) {
        this.choice($r('app.string.ui_ask'), 'ask')
      }
      if (Modules.has(Part.Digest) || Modules.has(Part.Ask)) {
        Text($r('app.string.ui_oc_llm_help')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
      }
    }
  }
}
