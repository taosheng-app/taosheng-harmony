import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { points } from '../../core/official/OfficialText';

@Component
export struct ServiceChoices {
  @Prop speech: boolean = false;
  @Prop digest: boolean = false;
  @Prop ask: boolean = false;
  @Prop busy: boolean = false;
  @Prop cap: number = 0;
  @State value: string = '';
  @State setting: boolean = false;
  @State confirmSpeech: boolean = false;
  onSelect: (scope: string, on: boolean) => void = () => {};
  onLimit: (value: number) => void = () => {};

  @Builder
  choice(label: Resource, scope: string, selected: boolean) {
    Row({ space: 12 }) {
      Text(label).fontSize(15).lineHeight(22).layoutWeight(1).fontColor(AppColors.text)
      Toggle({ type: ToggleType.Switch, isOn: selected })
        .accessibilityText(label).selectedColor(AppColors.primary).enabled(!this.busy || selected)
        .onChange((on: boolean) => {
          if (on === selected) return;
          if (scope === 'asr' && (on || this.confirmSpeech)) this.confirmSpeech = on;
          else this.onSelect(scope, on);
        })
    }.width('100%')
  }

  @Builder
  limit() {
    Row() {
      Text($r('app.string.ui_oc_cap')).fontSize(14).layoutWeight(1).fontColor(AppColors.text)
      Text(this.cap ? points(this.cap * 1000) : UiLanguage.text($r('app.string.ui_ch_no_limit')))
        .fontSize(14).fontColor(AppColors.primary)
        .padding(7).onClick(() => { this.value = String(this.cap); this.setting = !this.setting; })
    }.width('100%')
    if (this.setting) {
      Row({ space: 8 }) {
        ForEach([0, 100, 300], (n: number) => {
          Text(n ? points(n * 1000) : UiLanguage.text($r('app.string.ui_ch_no_limit'))).fontSize(13).fontColor(AppColors.primary)
            .textAlign(TextAlign.Center).backgroundColor(AppColors.primarySoft)
            .borderRadius(14).padding(8).layoutWeight(1)
            .onClick(() => { this.value = String(n); })
        })
      }.width('100%')
      Row({ space: 8 }) {
        TextInput({ text: this.value, placeholder: $r('app.string.ui_oc_points') })
          .layoutWeight(1).maxLength(4).type(InputType.Number).onChange((s: string) => { this.value = s; })
        Button($r('app.string.ui_save')).fontSize(14).backgroundColor(AppColors.primary).fontColor(AppColors.onAccent)
          .enabled(/^\d{1,4}$/.test(this.value)).onClick(() => {
            this.onLimit(Number(this.value));
            this.setting = false;
          })
      }.width('100%')
    }
    Text($r('app.string.ui_oc_cap_help')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
  }

  build() {
    SectionCard({ title: $r('app.string.ui_oc_use') }) {
      this.choice($r('app.string.ui_oc_asr'), 'asr', this.speech || this.confirmSpeech)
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
      this.limit()
      Divider().color(AppColors.line)
      this.choice($r('app.string.ui_oc_use_llm'), 'digest', this.digest)
      this.choice($r('app.string.ui_ask'), 'ask', this.ask)
      Text($r('app.string.ui_oc_llm_help')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
    }
  }
}
