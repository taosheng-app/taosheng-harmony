import { AppColors } from '../common/AppUi';
import { FOLLOW_INTERFACE } from './SpeechLanguage';

@Component
export struct SpeechLanguagePicker {
  @Prop selected: string = 'auto';
  choose: (key: string) => void = () => {};

  @Builder
  option(key: string, title: Resource) {
    Text(title).fontSize(13).minFontSize(11).maxFontSize(13).maxLines(2)
      .textAlign(TextAlign.Center).layoutWeight(1)
      .fontColor(this.selected === key ? AppColors.onAccent : AppColors.sub)
      .backgroundColor(this.selected === key ? AppColors.primary : AppColors.cardSoft)
      .constraintSize({ minHeight: 38 }).padding({ top: 6, bottom: 6, left: 4, right: 4 }).borderRadius(12)
      .onClick(() => this.choose(key))
  }

  build() {
    Column({ space: 6 }) {
      Text($r('app.string.ui_asr_language')).fontSize(12).fontColor(AppColors.faint).width('100%')
      Row({ space: 6 }) {
        this.option('auto', $r('app.string.ui_asr_auto'))
        this.option(FOLLOW_INTERFACE, $r('app.string.ui_asr_follow'))
      }.width('100%')
      Row({ space: 6 }) {
        this.option('zh', $r('app.string.ui_asr_mandarin'))
        this.option('yue', $r('app.string.ui_asr_cantonese'))
        this.option('en', $r('app.string.ui_asr_english'))
      }.width('100%')
      Row({ space: 6 }) {
        this.option('ja', $r('app.string.ui_asr_japanese'))
        this.option('ko', $r('app.string.ui_asr_korean'))
        Blank().layoutWeight(1)
      }.width('100%')
      Text(this.selected === FOLLOW_INTERFACE ? $r('app.string.ui_asr_follow_tip') : $r('app.string.ui_asr_auto_tip'))
        .fontSize(12).fontColor(AppColors.sub).width('100%').lineHeight(18)
    }.width('100%')
  }
}
