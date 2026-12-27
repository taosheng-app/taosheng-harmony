import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors, AppHeader, AppMetrics } from '../common/AppUi';
import { Nav } from '../common/Nav';
import { ImportFailure, receiveRecordings, selectRecordings } from '../core/AudioImport';
import { ImportManager, failureCode } from '../core/imports/ImportManager';
import { ImportProgress, ImportRecords } from '../core/imports/ImportRecords';
import { ImportEntry } from '../core/imports/ImportRules';
import { FolderWatch } from '../core/imports/FolderWatch';
import { WatchedFolder } from '../core/imports/FolderRules';
import { IncomingMedia, SharedRecordings } from '../platform/SharedRecordings';
import { RecordingFolders } from '../platform/RecordingFolders';
import { FolderCard } from '../features/imports/FolderCard';
import { ImportSetup } from '../features/imports/ImportSetup';
import { importError, kindName, recordingStatus, whenRecorded } from '../features/imports/ImportLabels';
import { redoDuration } from '../features/redo/RedoChoices';
import { UiLanguage } from '../i18n/UiLanguage';

@Entry
@Component
struct ImportPage {
  @StorageProp('uiLocale') locale: string = 'zh-Hans';
  @StorageProp('importRevision') @Watch('onChange') revision: number = 0;
  @StorageProp('incomingRecordings') @Watch('reloadIncoming') incomingSignal: number = 0;
  @State private incoming: IncomingMedia = { names: [], skipped: 0, sequence: 0 };
  @State private review: ImportEntry[] = [];
  @State private history: ImportProgress[] = [];
  @State private folders: WatchedFolder[] = [];
  @State private message: string = '';
  @State private warning: string = '';
  @State private failures: ImportFailure[] = [];
  @State private selected: ImportEntry[] = [];
  @State private selectedFolder: WatchedFolder | undefined = undefined;
  @State private editing: boolean = false;
  @State private open: boolean = false;
  @State private picking: boolean = false;
  @State private scanning: boolean = false;
  @State private paused: boolean = false;
  @State private queued: boolean = false;
  @State private limit: number = 20;
  private active: boolean = false;
  private supported: boolean = RecordingFolders.supported();

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  onPageShow(): void {
    this.active = true;
    this.reloadIncoming();
    this.refresh();
  }

  onPageHide(): void {
    this.active = false;
  }

  private reloadIncoming(): void {
    this.incoming = SharedRecordings.preview();
  }

  private onChange(): void {
    if (this.active && !this.open) {
      this.refresh();
    }
  }

  private refresh(): void {
    this.scanning = FolderWatch.busy();
    this.paused = ImportManager.isPaused();
    try {
      const data = ImportRecords.progress(this.context());
      this.review = data.filter((r: ImportProgress): boolean => r.entry.state === 'review')
        .map((r: ImportProgress): ImportEntry => r.entry);
      this.history = data.filter((r: ImportProgress): boolean => r.entry.state !== 'review');
      this.queued = this.history.some((r: ImportProgress): boolean => r.entry.state === 'queued');
      this.folders = FolderWatch.all(this.context());
      this.warning = '';
    } catch (_) {
      this.warning = importError('import_unreadable');
    }
  }

  private setup(files: ImportEntry[], folder?: WatchedFolder, editing: boolean = false): void {
    this.selected = files;
    this.selectedFolder = folder;
    this.editing = editing;
    this.open = true;
  }

  private async pick(shared: boolean = false): Promise<void> {
    if (this.picking) {
      return;
    }
    this.picking = true;
    this.failures = [];
    this.message = '';
    try {
      const progress = (i: number, count: number): void => {
        this.message = UiLanguage.text($r('app.string.ui_imp_busy'), [`${i}`, `${count}`]);
      };
      const batch = shared ?
        await receiveRecordings(this.context(), SharedRecordings.take(this.incoming.sequence), progress) :
        await selectRecordings(this.context(), progress);
      this.refresh();
      this.failures = batch.failed;
      if (batch.added.length + batch.duplicates.length + batch.failed.length === 0) {
        return;
      }
      this.message = UiLanguage.text($r('app.string.ui_imp_copied'),
        [`${batch.added.length}`, `${batch.duplicates.length}`, `${batch.failed.length}`]);
      const files = this.review.filter((e: ImportEntry): boolean => batch.added.includes(e.id));
      if (files.length && this.active) {
        this.setup(files.reverse());
      } else if (this.active && batch.duplicates.length === 1 && !batch.failed.length) {
        this.message = UiLanguage.text($r('app.string.ui_imp_duplicate'));
        this.show(batch.duplicates[0]);
      }
    } catch (e) {
      this.message = importError(failureCode(e as Error));
    } finally {
      this.picking = false;
    }
  }

  private async pickFolder(): Promise<void> {
    if (this.picking) {
      return;
    }
    this.picking = true;
    this.message = '';
    this.failures = [];
    try {
      const ctx = this.context();
      const uri = await RecordingFolders.pick(ctx);
      if (uri) {
        this.message = UiLanguage.text($r('app.string.ui_imp_folder_pending'));
        const folder = await FolderWatch.preview(ctx, uri);
        this.message = '';
        if (this.active) {
          this.setup([], folder);
        }
      }
    } catch (e) {
      const code = failureCode(e as Error);
      this.message = importError(code === 'import_failed' ? 'import_no_access' : code);
    } finally {
      this.picking = false;
    }
  }

  private show(id: string): void {
    const entry = this.review.find((r: ImportEntry): boolean => r.id === id) ??
      this.history.find((r: ImportProgress): boolean => r.entry.id === id)?.entry;
    if (entry?.state === 'review' || entry?.state === 'failed') {
      this.setup([entry]);
    } else if (entry?.state === 'imported') {
      router.pushUrl({ url: 'pages/ImportRecordPage', params: { id: id } });
    }
  }

  private discard(id: string): void {
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_imp_drop')),
      message: UiLanguage.text($r('app.string.ui_imp_drop_note')),
      primaryButton: { value: UiLanguage.text($r('app.string.ui_cancel')), action: () => {} },
      secondaryButton: { value: UiLanguage.text($r('app.string.ui_imp_remove')), fontColor: AppColors.danger,
        action: () => {
          try {
            ImportManager.discard(this.context(), id);
            this.refresh();
          } catch (e) {
            this.message = importError(failureCode(e as Error));
          }
        } }
    });
  }

  @Builder
  private sheet() {
    ImportSetup({ files: this.selected, folder: this.selectedFolder, editing: this.editing,
      onClose: () => {
        this.open = false;
        this.refresh();
      }
    })
  }

  @Builder
  private card(entry: ImportEntry, label: string, warning: boolean) {
    Row({ space: 10 }) {
      Column({ space: 5 }) {
        Text(entry.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        Text(whenRecorded(entry.startMs) + ' · ' + redoDuration(entry.durationMs) + ' · ' +
          UiLanguage.text(kindName(entry.kind))).fontSize(12).fontColor(AppColors.sub)
        if (label) {
          Text(label).fontSize(13).fontColor(warning ? AppColors.amber : AppColors.primary)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start).accessibilityGroup(true).onClick(() => this.show(entry.id))
      if (entry.state !== 'imported') {
        Text($r('app.string.ui_imp_remove')).fontSize(13).fontColor(AppColors.sub).padding(8)
          .onClick(() => this.discard(entry.id))
      } else {
        Text('›').fontSize(22).fontColor(AppColors.faint).padding(6).onClick(() => this.show(entry.id))
      }
    }.width('100%').padding(16).borderRadius(20).backgroundColor(AppColors.card)
  }

  @Builder
  private heading(label: Resource) {
    Text(label).fontSize(15).fontWeight(FontWeight.Medium).fontColor(AppColors.sub).layoutWeight(1)
  }

  @Builder
  private sharedCard() {
    Column({ space: 10 }) {
      Text(UiLanguage.text($r('app.string.ui_imp_share_title'), [`${this.incoming.names.length}`]))
        .fontSize(17).fontWeight(FontWeight.Medium).fontColor(AppColors.text).width('100%')
      if (this.incoming.names.length) {
        Text(this.incoming.names.join(' · ')).fontSize(14).fontColor(AppColors.text)
          .maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        Text($r('app.string.ui_imp_share_note')).fontSize(13).fontColor(AppColors.sub)
      }
      if (this.incoming.skipped) {
        Text(UiLanguage.text($r('app.string.ui_imp_share_skip'), [`${this.incoming.skipped}`]))
          .fontSize(13).fontColor(AppColors.amber)
      }
      Row({ space: 8 }) {
        Button($r('app.string.ui_cancel')).fontSize(14).fontColor(AppColors.text)
          .backgroundColor(AppColors.cardSoft).height(42).onClick(() => {
            SharedRecordings.take(this.incoming.sequence);
          })
        if (this.incoming.names.length > 0) {
          Button($r('app.string.ui_imp_share_accept')).layoutWeight(1).height(42)
            .fontSize(14).fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
            .onClick(() => { this.pick(true); })
        }
      }.width('100%').enabled(!this.picking)
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(AppColors.card).borderRadius(20)
  }

  @Builder
  private actions() {
    Column({ space: 12 }) {
      Text($r('app.string.ui_imp_tip')).fontSize(15).fontColor(AppColors.text).lineHeight(22).width('100%')
      Button($r('app.string.ui_imp_pick')).width('100%').height(46).fontSize(16).fontWeight(FontWeight.Medium)
        .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).enabled(!this.picking)
        .onClick(() => { this.pick(); })
      Text($r('app.string.ui_imp_formats')).fontSize(12).fontColor(AppColors.sub).width('100%')
      if (this.message) {
        Text(this.message).fontSize(13).fontColor(AppColors.sub).width('100%')
      }
      ForEach(this.failures, (failure: ImportFailure) => {
        Text(failure.name + ' · ' + importError(failure.code)).fontSize(13).fontColor(AppColors.amber).width('100%')
      })
    }.width('100%').padding(16).borderRadius(22).backgroundColor(AppColors.card)
  }

  @Builder
  private directory() {
    Row({ space: 8 }) {
      this.heading($r('app.string.ui_imp_folder'))
      if (this.folders.length > 0 && this.supported) {
        Text(this.scanning ? $r('app.string.ui_imp_folder_pending') : $r('app.string.ui_imp_folder_tick'))
          .fontSize(13).fontColor(AppColors.primary).enabled(!this.scanning && !this.picking)
          .onClick(() => FolderWatch.tick(this.context(), true))
      }
    }.width('100%').padding({ top: 6, left: 4, right: 4 })
    ForEach(this.folders, (folder: WatchedFolder) => {
      FolderCard({ folder: folder, edit: (f: WatchedFolder) => { this.setup([], f, true); },
        onShow: (id: string) => this.show(id) })
    }, (f: WatchedFolder) => `${f.id}-${f.lastScan}-${f.enabled}-${f.error}-${this.scanning}`)
    if (this.supported) {
      Button($r('app.string.ui_imp_folder_add')).height(44).fontSize(15).fontColor(AppColors.primary)
        .backgroundColor(AppColors.primarySoft).width('100%').enabled(!this.picking)
        .onClick(() => { this.pickFolder(); })
    }
    Text(this.supported ? $r('app.string.ui_imp_folder_notes') : $r('app.string.ui_imp_folder_na'))
      .fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
  }

  build() {
    Column() {
      AppHeader({ title: UiLanguage.text($r('app.string.ui_imp_title')), onBack: () => Nav.backOrHome() })
      Scroll() {
        Column({ space: 12 }) {
          if (this.incoming.names.length + this.incoming.skipped > 0) {
            this.sharedCard()
          }
          this.actions()
          if (this.warning) {
            Text(this.warning).fontSize(14).fontColor(AppColors.danger).width('100%')
          }
          if (this.review.length > 0) {
            Row({ space: 10 }) {
              this.heading($r('app.string.ui_imp_review'))
              Button(this.review.length === 1 ? $r('app.string.ui_confirm') : $r('app.string.ui_imp_pick_all'))
                .fontSize(14).height(36).backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
                .onClick(() => { this.setup(this.review.slice().reverse()); })
            }.width('100%')
            ForEach(this.review, (entry: ImportEntry) => {
              this.card(entry, '', false)
            }, (entry: ImportEntry) => entry.id)
          }
          if (this.history.length > 0 || this.paused) {
            Row({ space: 12 }) {
              this.heading($r('app.string.ui_imp_history'))
              if (this.queued || this.paused) {
                Button(this.paused ? $r('app.string.ui_imp_resume') : $r('app.string.ui_imp_pause'))
                  .height(36).fontSize(13).backgroundColor(AppColors.card).fontColor(AppColors.primary)
                  .onClick(() => { ImportManager.pause(this.context(), !this.paused); })
              }
            }.padding({ top: 6, left: 4 }).width('100%')
            if (this.paused) {
              Text($r('app.string.ui_imp_pause_note')).fontSize(13).fontColor(AppColors.sub).width('100%')
            }
            ForEach(this.history.slice(0, this.limit), (item: ImportProgress) => {
              this.card(item.entry, recordingStatus(item), !!item.entry.error || !!item.entry.notesError || !!item.failed)
            }, (r: ImportProgress) => r.entry.id + '-' + recordingStatus(r))
            if (this.history.length > this.limit) {
              Button($r('app.string.ui_imp_more')).fontSize(14).fontColor(AppColors.primary)
                .backgroundColor(AppColors.card).onClick(() => { this.limit += 20; })
            }
          }
          this.directory()
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 28 })
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
    }.padding(AppMetrics.pagePadding).width('100%').height('100%').backgroundColor(AppColors.bg)
      .bindSheet($$this.open, this.sheet(), {
        height: SheetSize.LARGE, showClose: false, dragBar: true, backgroundColor: AppColors.card,
        onDisappear: () => { this.selected = []; this.selectedFolder = undefined; this.refresh(); }
      })
  }
}
