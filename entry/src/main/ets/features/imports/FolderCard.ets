import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { FolderWatch } from '../../core/imports/FolderWatch';
import { FolderAudio, WatchedFolder, countFolder } from '../../core/imports/FolderRules';
import { failureCode } from '../../core/imports/ImportManager';
import { RecordingFolders } from '../../platform/RecordingFolders';
import { UiLanguage } from '../../i18n/UiLanguage';
import { redoDuration } from '../redo/RedoChoices';
import { folderStats, importError, whenRecorded } from './ImportLabels';

@Component
export struct FolderCard {
  @Require @Prop folder: WatchedFolder = {
    uri: '', id: '', name: '', added: 0, lastScan: 0, enabled: false, accessible: false,
    error: '', history: 'new', kind: 'normal', source: 'local', organize: false, files: []
  };
  edit: (folder: WatchedFolder) => void = () => {};
  onShow: (id: string) => void = () => {};
  @State private error: string = '';
  @State private limit: number = 0;
  @State private busy: boolean = false;

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async restore(): Promise<void> {
    this.busy = true;
    try {
      const ctx = this.context();
      const uri = await RecordingFolders.pick(ctx);
      if (uri && uri !== this.folder.uri) {
        this.error = UiLanguage.text($r('app.string.ui_imp_folder_same'));
      } else if (uri) {
        await RecordingFolders.persist(uri);
        FolderWatch.setEnabled(ctx, this.folder.id, true);
        this.error = '';
      }
    } catch (_) {
      this.error = importError('import_no_access');
    } finally {
      this.busy = false;
    }
  }

  private remove(): void {
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_imp_folder_quit')),
      message: UiLanguage.text($r('app.string.ui_imp_folder_quit_note')),
      primaryButton: { value: UiLanguage.text($r('app.string.ui_cancel')), action: () => {} },
      secondaryButton: { value: UiLanguage.text($r('app.string.ui_imp_remove')), fontColor: AppColors.danger,
        action: () => {
          this.busy = true;
          FolderWatch.remove(this.context(), this.folder.id).catch(() => {
            this.error = importError('import_no_access');
          }).finally(() => { this.busy = false; });
        } }
    });
  }

  private toggle(): void {
    try {
      FolderWatch.setEnabled(this.context(), this.folder.id, !this.folder.enabled);
    } catch (e) {
      this.error = importError(failureCode(e as Error));
    }
  }

  private visible(): FolderAudio[] {
    return this.folder.files.filter((item: FolderAudio): boolean => item.state !== 'hidden');
  }

  private open(row: FolderAudio): void {
    if (row.state === 'linked') {
      this.onShow(row.linkedId);
      return;
    }
    if (row.state === 'waiting') {
      return;
    }
    try {
      FolderWatch.queueOne(this.context(), this.folder.id, row.name);
    } catch (e) {
      this.error = importError(failureCode(e as Error));
    }
  }

  @Builder
  private row(item: FolderAudio) {
    Row({ space: 8 }) {
      Column({ space: 4 }) {
        Text(item.name).fontSize(14).fontColor(AppColors.text).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        Text(whenRecorded(item.startMs) + (item.durationMs > 0 ? ' · ' + redoDuration(item.durationMs) : ''))
          .fontSize(12).fontColor(AppColors.sub)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(item.state === 'linked' ? $r('app.string.ui_imp_folder_added') :
        (item.state === 'waiting' ? $r('app.string.ui_imp_queued') :
          (item.state === 'failed' ? $r('app.string.ui_try_again') : $r('app.string.ui_transcript'))))
        .fontColor(item.state === 'waiting' || !this.folder.enabled ? AppColors.sub : AppColors.primary)
        .fontSize(13)
    }.width('100%').constraintSize({ minHeight: 52 }).accessibilityGroup(true)
      .enabled(item.state === 'linked' || (this.folder.enabled && this.folder.accessible && item.state !== 'waiting'))
      .onClick(() => this.open(item))
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.folder.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
          .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.ui_edit')).fontSize(14).fontColor(AppColors.primary)
          .padding({ top: 8, bottom: 8, left: 8 }).onClick(() => this.edit(this.folder))
      }.width('100%')
      Text(folderStats(countFolder(this.folder.files, this.folder.added)))
        .fontSize(13).fontColor(AppColors.sub).width('100%')
      if (this.folder.lastScan > 0) {
        Text(UiLanguage.text($r('app.string.ui_imp_folder_when'), [whenRecorded(this.folder.lastScan)]))
          .fontSize(12).fontColor(AppColors.faint)
      }
      if (this.error || this.folder.error) {
        Text(this.error || importError(this.folder.error)).fontSize(13).fontColor(AppColors.amber)
      }
      Row({ space: 8 }) {
        if (!this.folder.accessible) {
          Button($r('app.string.ui_imp_folder_need')).fontSize(13).height(38).layoutWeight(1)
            .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
            .onClick(() => { this.restore(); })
        } else {
          Button(this.folder.enabled ? $r('app.string.ui_imp_folder_stop') : $r('app.string.ui_imp_folder_resume'))
            .fontSize(13).height(38).layoutWeight(1).backgroundColor(AppColors.cardSoft)
            .fontColor(AppColors.text).onClick(() => this.toggle())
        }
        Button($r('app.string.ui_imp_remove')).fontSize(13).height(38)
          .backgroundColor(AppColors.cardSoft).fontColor(AppColors.danger).onClick(() => this.remove())
      }.width('100%').enabled(!this.busy)
      if (this.visible().length > 0) {
        ForEach(this.visible().slice(0, this.limit), (item: FolderAudio) => {
          Divider().color(AppColors.line).strokeWidth(0.5)
          this.row(item)
        }, (item: FolderAudio) => item.name + '-' + item.state + '-' + item.modified)
        if (this.limit < this.visible().length) {
          Text($r('app.string.ui_imp_more')).fontSize(14).fontColor(AppColors.primary).width('100%')
            .textAlign(TextAlign.Center).padding(8).onClick(() => { this.limit += 20; })
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).borderRadius(20).backgroundColor(AppColors.card)
  }
}
