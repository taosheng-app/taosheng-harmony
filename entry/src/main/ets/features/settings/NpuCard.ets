import { npuDevice } from 'libtaoaac.so';
import { AppColors } from '../../common/AppUi';
import { ContentLanguage } from '../../i18n/ContentLanguage';
import { recognitionCode } from '../../i18n/SpeechLanguage';

@Component
export struct NpuCard {
  @Prop language: string = 'auto';
  @State supported: boolean = false;
  aboutToAppear(): void {
    try { this.supported = npuDevice() === 'HIAI_F'; } catch (_) { this.supported = false; }
  }

  build() {
    if (this.supported) {
      Column({ space: 6 }) {
        Text($r('app.string.ui_npu_title')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
        Text(recognitionCode(this.language, ContentLanguage.current) === 'auto' ?
          $r('app.string.ui_npu_hint') : $r('app.string.ui_npu_auto'))
          .fontSize(12).fontColor(AppColors.sub).lineHeight(18)
      }.alignItems(HorizontalAlign.Start).width('100%')
    }
  }
}
