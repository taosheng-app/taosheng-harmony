import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors } from '../../common/AppUi';
import { ImportRecords } from '../../core/imports/ImportRecords';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct ImportBanner {
  @StorageProp('importRevision') @Watch('schedule') revision: number = 0;
  @StorageProp('uiLocale') @Watch('schedule') locale: string = 'zh-Hans';
  @State private label: string = '';
  @State private warning: boolean = false;
  private timer: number = -1;

  aboutToAppear(): void {
    this.schedule();
  }

  aboutToDisappear(): void {
    clearTimeout(this.timer);
    this.timer = -1;
  }

  private schedule(): void {
    if (this.timer < 0) {
      this.timer = setTimeout(() => {
        this.timer = -1;
        this.refresh();
      }, 160);
    }
  }

  private refresh(): void {
    try {
      const records = ImportRecords.progress(this.getUIContext().getHostContext() as common.UIAbilityContext);
      let review = 0;
      let running = 0;
      let failed = 0;
      for (const r of records) {
        if (r.entry.state === 'review') {
          review++;
        } else if (r.entry.state === 'failed' || r.failed) {
          failed++;
        } else if (r.pending || r.entry.state === 'queued' || r.entry.organize) {
          running++;
        }
      }
      this.warning = failed > 0 && review + running === 0;
      this.label = review ? UiLanguage.text($r('app.string.ui_imp_banner_review'), [`${review}`]) :
        (running ? UiLanguage.text($r('app.string.ui_imp_banner_active'), [`${running}`]) :
          (failed ? UiLanguage.text($r('app.string.ui_imp_banner_retry'), [`${failed}`]) : ''));
    } catch (_) {
      this.label = '';
    }
  }

  build() {
    if (this.label) {
      Row({ space: 10 }) {
        Text(this.label).fontSize(14).fontColor(AppColors.text).layoutWeight(1)
        Text($r('app.string.ui_imp_now')).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(this.warning ? AppColors.amber : AppColors.primary)
      }.width('100%').padding({ left: 16, right: 16, top: 12, bottom: 12 }).borderRadius(16)
        .backgroundColor(this.warning ? AppColors.amberSoft : AppColors.primarySoft).accessibilityGroup(true)
        .onClick(() => { router.pushUrl({ url: 'pages/ImportPage' }); })
    }
  }
}
