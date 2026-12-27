import { AppColors } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { BackupHistory } from '../../core/BackupHistory';
import { emptyPreview, RestorePreview } from '../../core/backup/RestorePreview';

export function restoreIssue(code: string): string {
  switch (code) {
    case 'locked': return UiLanguage.text($r('app.string.ui_bk_unlock_desc'));
    case 'password': return UiLanguage.text($r('app.string.ui_bk_wrong'));
    case 'base': return UiLanguage.text($r('app.string.ui_bk_missing_base'));
    case 'version': return UiLanguage.text($r('app.string.ui_bk_version'));
    case 'empty': return UiLanguage.text($r('app.string.ui_bk_no_records'));
    case 'snapshot': return UiLanguage.text($r('app.string.ui_bk_snapshot_error'));
    case 'stage': return UiLanguage.text($r('app.string.ui_bk_stage_error'));
    default: return UiLanguage.text($r('app.string.ui_bk_select_issue'));
  }
}

@Component
export struct RestoreDetails {
  data: RestorePreview = emptyPreview();
  @Link secrets: boolean;

  @Builder
  detail(line: ResourceStr) {
    Text(line).fontColor(AppColors.sub).fontSize(13).lineHeight(19).width('100%')
  }

  build() {
    Column({ space: 9 }) {
      Row({ space: 10 }) {
        Text(this.data.converted ? (this.data.converted.kind === 'bundle' ?
          $r('app.string.ui_bk_shared') : $r('app.string.ui_bk_old')) :
          (this.data.incremental ? $r('app.string.ui_bk_inc') : $r('app.string.ui_bk_hmos')))
          .layoutWeight(1).fontColor(AppColors.text).fontWeight(500).fontSize(15)
        Text(this.data.encrypted ? $r('app.string.ui_bk_locked') : $r('app.string.ui_bk_plain'))
          .fontSize(12).fontColor(AppColors.primary)
      }.width('100%')
      this.detail((this.data.createdAt > 0 ? BackupHistory.stamp(this.data.createdAt) + ' · ' : '') +
        UiLanguage.text($r('app.string.ui_bk_stat'), [String(this.data.files), BackupHistory.human(this.data.bytes)]))
      if (this.data.converted) {
        Divider().color(AppColors.line).strokeWidth(0.5)
        this.detail(UiLanguage.text($r('app.string.ui_bk_primary'), [String(this.data.converted.transcripts),
          String(this.data.converted.events), String(this.data.converted.items)]))
        this.detail(UiLanguage.text($r('app.string.ui_bk_secondary'), [String(this.data.converted.diary),
          String(this.data.converted.asks), String(this.data.converted.skillCards)]))
        this.detail(UiLanguage.text($r('app.string.ui_bk_extra'), [String(this.data.converted.topics),
          String(this.data.converted.nights), String(this.data.converted.locations)]))
        if (!this.data.converted.transcripts && !this.data.converted.events && !this.data.converted.items) {
          Text($r('app.string.ui_bk_no_core')).fontSize(13).fontColor(AppColors.danger).lineHeight(20).width('100%')
        }
      }
      Divider().color(AppColors.line).strokeWidth(0.5)
      if (this.data.encrypted && this.data.hasSecrets) {
        Row({ space: 10 }) {
          Text(this.data.converted ? $r('app.string.ui_bk_sensitive') : $r('app.string.ui_bk_sensitive_native'))
            .fontSize(13).fontColor(AppColors.text).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.secrets }).selectedColor(AppColors.primary)
            .onChange((v: boolean) => { this.secrets = v; })
        }.width('100%')
      }
      if (!this.secrets) {
        this.detail($r('app.string.ui_bk_no_secrets'))
      }
      this.detail(UiLanguage.text($r('app.string.ui_bk_impacts'), [String(this.data.replaced), String(this.data.deleted)]))
      Text($r('app.string.ui_bk_warning')).fontSize(13).lineHeight(20).fontColor(AppColors.danger)
        .width('100%').padding(12).backgroundColor(AppColors.dangerSoft).borderRadius(14)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
