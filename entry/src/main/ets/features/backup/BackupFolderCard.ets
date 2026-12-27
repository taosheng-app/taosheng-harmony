import { common } from '@kit.AbilityKit';
import { AppColors, SectionCard } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { Backup } from '../../core/Backup';
import { BackupLocation } from '../../core/backup/BackupLocation';
import { ChannelStore } from '../../core/push/ChannelStore';
import { FolderWatch } from '../../core/imports/FolderWatch';
import { PushFolder } from '../../platform/PushFolder';
import { RecordingFolders } from '../../platform/RecordingFolders';
import { BackupAction } from './BackupOptions';

@Component
export struct BackupFolderCard {
  @Prop uri: string = '';
  onSaved: () => void = () => {};
  exportFile: () => void = () => {};
  private ctx = getContext() as common.UIAbilityContext;
  private alive: boolean = false;
  @State busy: boolean = false;
  @State warning: string = '';

  aboutToAppear(): void { this.alive = true; }
  aboutToDisappear(): void { this.alive = false; }

  private used(uri: string): boolean {
    return new ChannelStore(this.ctx).usesFolder(uri) || FolderWatch.all(this.ctx).some(f => f.uri === uri);
  }

  private async release(uri: string): Promise<void> {
    if (!uri) return;
    try {
      if (uri !== BackupLocation.current(this.ctx) && !this.used(uri)) await PushFolder.revoke(uri);
    } catch (_) {}
  }

  private async update(clear: boolean): Promise<void> {
    if (!this.alive || this.busy) return;
    this.busy = true;
    this.warning = '';
    let selected = '';
    try {
      const before = BackupLocation.current(this.ctx);
      if (!clear) {
        selected = await RecordingFolders.pick(this.ctx);
        if (!selected || !this.alive) return;
        if (this.used(selected)) {
          this.warning = UiLanguage.text($r('app.string.ui_bf_conflict'));
          return;
        }
        await PushFolder.persist(selected);
        await PushFolder.activate(selected);
        await PushFolder.deactivate(selected);
      }
      if (!this.alive || Backup.busy() || before !== BackupLocation.current(this.ctx) || (selected && this.used(selected))) {
        await this.release(selected);
        this.warning = UiLanguage.text($r('app.string.ui_bk_wait'));
        return;
      }
      BackupLocation.save(this.ctx, selected);
      await this.release(before);
      if (this.alive) this.onSaved();
    } catch (_) {
      await this.release(selected);
      this.warning = UiLanguage.text($r('app.string.ui_bf_issue'));
    } finally {
      this.busy = false;
    }
  }

  private ask(clear: boolean): void {
    if (this.busy) return;
    AlertDialog.show({
      title: clear ? $r('app.string.ui_bf_only') : $r('app.string.ui_bf_use'),
      message: clear ? $r('app.string.ui_bf_stop') : $r('app.string.ui_bf_use_note'),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: clear ? $r('app.string.ui_bf_only') : $r('app.string.ui_ch_local_pick'), action: () => { this.update(clear); } }
    });
  }

  build() {
    SectionCard() {
      if (PushFolder.supported()) {
        BackupAction({ title: $r('app.string.ui_bk_folder_title'),
          detail: this.uri ? UiLanguage.text($r('app.string.ui_bf_active'), [RecordingFolders.folderName(this.uri)]) : $r('app.string.ui_bf_private'),
          action: this.uri ? $r('app.string.ui_bc_change') : $r('app.string.ui_choose'), onTap: () => { this.ask(false); } })
        if (this.uri) {
          Text($r('app.string.ui_bf_only')).fontColor(AppColors.primary).fontSize(13).width('100%').padding({ top: 5, bottom: 5 })
            .onClick(() => { this.ask(true); })
        }
      } else {
        BackupAction({ title: $r('app.string.ui_bk_folder_title'), detail: $r('app.string.ui_bk_folder_local'),
          action: $r('app.string.ui_bk_share'), onTap: this.exportFile })
      }
      if (this.warning) {
        Text(this.warning).fontColor(AppColors.danger).fontSize(13).lineHeight(18).width('100%')
      }
    }
  }
}
