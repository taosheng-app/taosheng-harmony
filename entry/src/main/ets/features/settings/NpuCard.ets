import { common } from '@kit.AbilityKit';
import { npuDevice } from 'libtaoaac.so';
import { AppColors } from '../../common/AppUi';
import { NpuPacks } from '../../core/NpuPacks';
import { ContentLanguage } from '../../i18n/ContentLanguage';
import { recognitionCode } from '../../i18n/SpeechLanguage';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct NpuCard {
  @Prop language: string = 'auto';
  @State supported: boolean = false;
  @State general: boolean = false;
  @State legacy: boolean = false;
  @State shortReady: boolean = false;
  @State progress: number = -1;
  @State error: string = '';
  @StorageProp('npuRemoval') @Watch('removed') removal: number = 0;

  private removed(): void {
    if (this.root !== '' && this.supported && !NpuPacks.busy) this.refresh();
  }

  private root: string = '';
  private timer: number = -1;

  aboutToAppear(): void {
    this.root = (this.getUIContext().getHostContext() as common.UIAbilityContext).filesDir;
    try { this.supported = npuDevice() === 'HIAI_F'; } catch (_) { this.supported = false; }
    if (this.supported) this.refresh();
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) clearTimeout(this.timer);
    this.timer = -1;
  }

  private refresh(): void {
    this.progress = NpuPacks.busy ? NpuPacks.percent : -1;
    this.error = NpuPacks.error;
    if (NpuPacks.busy) {
      this.timer = setTimeout(() => { this.refresh(); }, 350);
    } else {
      this.general = NpuPacks.ready(this.root, false);
      this.legacy = this.general && NpuPacks.legacy(this.root);
      this.shortReady = this.general && NpuPacks.ready(this.root, true);
    }
  }

  build() {
    if (this.supported) {
      Column({ space: 6 }) {
        Text($r('app.string.ui_npu_title')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
        Text(this.shortReady ? $r('app.string.ui_npu_both') : this.general ? $r('app.string.ui_npu_one') :
          $r('app.string.ui_npu_hint')).fontSize(12).fontColor(AppColors.sub).lineHeight(18)
        if (this.progress >= 0) {
          Progress({ value: this.progress, total: 100, type: ProgressType.Linear }).color(AppColors.blue).width('100%')
          Button(UiLanguage.text($r('app.string.ui_npu_stop')) + ' · ' + this.progress + '%')
            .height(34).fontSize(12).width('100%').backgroundColor(AppColors.blueSoft).fontColor(AppColors.blue)
            .onClick(() => { NpuPacks.cancel(); })
        } else if (recognitionCode(this.language, ContentLanguage.current) !== 'auto') {
          Text($r('app.string.ui_npu_auto')).fontSize(12).fontColor(AppColors.sub)
        } else if (!this.shortReady) {
          if (this.error !== '') {
            Text(this.error === 'space' ? $r('app.string.ui_npu_space') : $r('app.string.ui_npu_retry'))
              .fontSize(12).fontColor(AppColors.sub)
          }
          Button(this.legacy ? $r('app.string.ui_npu_short_legacy') :
            this.general ? $r('app.string.ui_npu_short') : $r('app.string.ui_npu_base'))
            .height(34).fontSize(12).width('100%').backgroundColor(AppColors.blueSoft).fontColor(AppColors.blue)
            .onClick(() => {
              NpuPacks.install(this.root, this.general);
              this.refresh();
            })
        }
      }.alignItems(HorizontalAlign.Start).width('100%')
    }
  }
}
