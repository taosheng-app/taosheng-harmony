import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors, AppHeader, AppMetrics } from '../common/AppUi';
import { Nav } from '../common/Nav';
import { LineActions } from '../core/LineActions';
import { Player } from '../core/Player';
import { Redo, RedoOpts } from '../core/Redo';
import { Runtime } from '../core/Runtime';
import { SegmentStore, TranscriptRow } from '../core/SegmentStore';
import { ImportNotes } from '../core/imports/ImportNotes';
import { ImportManager, failureCode } from '../core/imports/ImportManager';
import { ImportProgress, ImportRecords, SavedNotes, settled } from '../core/imports/ImportRecords';
import { validateId } from '../core/imports/ImportRules';
import { fileClock, importError, recordingStatus, whenRecorded } from '../features/imports/ImportLabels';
import { KindRow } from '../features/imports/ImportSetup';
import { redoDuration, redoResult } from '../features/redo/RedoChoices';
import { RedoForm } from '../features/redo/RedoForm';
import { UiLanguage } from '../i18n/UiLanguage';

interface ImportParams {
  id: string;
}

@Entry
@Component
struct ImportRecordPage {
  @StorageProp('uiLocale') locale: string = 'zh-Hans';
  @StorageProp('importRevision') @Watch('refresh') revision: number = 0;
  @State private record: ImportProgress | undefined = undefined;
  @State private members: ImportProgress[] = [];
  @State private notes: SavedNotes | undefined = undefined;
  @State private rows: TranscriptRow[] = [];
  @State private message: string = '';
  @State private category: string = '';
  @State private playing: string = '';
  @State private limit: number = 50;
  @State private sheet: boolean = false;
  @State private busy: boolean = false;
  @State private canSummarize: boolean = false;
  @State private undoAt: number = 0;
  private recordingId: string = '';
  private active: boolean = false;
  private playSerial: number = 0;
  private playingPath: string = '';
  private selectedDay: string = '';
  private selectedIds: string[] = [];

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  onPageShow(): void {
    this.recordingId = (router.getParams() as ImportParams)?.id ?? '';
    this.active = true;
    this.refresh();
  }

  onPageHide(): void {
    this.active = false;
    this.stop();
  }

  private refresh(): void {
    if (!this.active) {
      return;
    }
    try {
      validateId(this.recordingId);
      const ctx = this.context();
      const data = ImportRecords.progress(ctx);
      const group = ImportRecords.members(data, this.recordingId);
      const record = group.find((item: ImportProgress): boolean => item.entry.id === this.recordingId);
      if (!record) {
        throw new Error('import_missing');
      }
      this.record = record;
      this.members = group;
      this.category = this.category || record.entry.kind;
      const combined = ImportRecords.rows(ctx, group);
      this.rows = combined.filter((r: TranscriptRow): boolean => r.importId === this.recordingId);
      this.notes = ImportRecords.load(ctx, group, combined);
      this.canSummarize = combined.length > 0 && group.every(settled) &&
        !group.some((r: ImportProgress): boolean => r.entry.organize);
    } catch (e) {
      this.message = importError(failureCode(e as Error));
      this.record = undefined;
      this.notes = undefined;
      this.rows = [];
    }
  }

  private stop(): void {
    this.playSerial++;
    this.playing = '';
    if (this.playingPath && this.playingPath === Player.path) {
      Player.stop();
    }
    this.playingPath = '';
  }

  private async play(index: number, fromStart: boolean = false): Promise<void> {
    if (index >= this.rows.length || !this.active) {
      return;
    }
    const row = this.rows[index];
    const serial = ++this.playSerial;
    this.message = '';
    const base = row.id.split('#')[0];
    try {
      const path = SegmentStore.findSegment(this.context(), row);
      if (!path || !path.endsWith('_' + this.recordingId + '.wav')) {
        this.stop();
        this.message = UiLanguage.text($r('app.string.ui_imp_missing_audio'));
        return;
      }
      this.playing = row.id;
      this.playingPath = path;
      const started = await Player.play({
        path: path, startSec: fromStart ? 0 : LineActions.startSecOf(row),
        onEnded: () => {
          if (serial !== this.playSerial || !this.active) {
            return;
          }
          let next = index + 1;
          while (next < this.rows.length && this.rows[next].id.split('#')[0] === base) {
            next++;
          }
          this.playing = '';
          this.playingPath = '';
          if (next < this.rows.length) {
            this.play(next, true);
          }
        },
        onNotice: (text: string) => {
          if (serial === this.playSerial) {
            this.message = text;
            this.playing = '';
          }
        }
      });
      if (!started && serial === this.playSerial) {
        this.playing = '';
        this.message = UiLanguage.text($r('app.string.ui_imp_missing_audio'));
      }
    } catch (_) {
      this.stop();
      this.message = UiLanguage.text($r('app.string.ui_imp_missing_audio'));
    }
  }

  private copy(text: string): void {
    LineActions.copyText(text).then((ok: boolean) => {
      this.message = UiLanguage.text(ok ? $r('app.string.ui_copied') : $r('app.string.ui_imp_error'));
    });
  }

  private organize(): void {
    try {
      this.message = '';
      ImportNotes.request(this.context(), this.recordingId, this.category);
      this.refresh();
    } catch (e) {
      this.message = importError(failureCode(e as Error));
    }
  }

  private retry(): void {
    if (!Runtime.asrHook?.('retry-import-' + this.recordingId)) {
      this.message = importError('import_queue');
    } else {
      this.message = '';
      ImportManager.touch();
    }
  }

  private remove(): void {
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_imp_remove_audio')),
      message: UiLanguage.text($r('app.string.ui_imp_remove_audio_note')) + '\n' +
        UiLanguage.text($r('app.string.ui_imp_protect_note')),
      primaryButton: { value: UiLanguage.text($r('app.string.ui_cancel')), action: () => {} },
      secondaryButton: { value: UiLanguage.text($r('app.string.ui_delete')), fontColor: AppColors.danger,
        action: () => {
          this.stop();
          try {
            const count = ImportRecords.deleteAudio(this.context(), this.recordingId);
            this.message = UiLanguage.text($r('app.string.ui_imp_deleted'), [`${count}`]);
          } catch (e) {
            this.message = importError(failureCode(e as Error));
          }
        } }
    });
  }

  private redo(day: string): void {
    this.stop();
    this.selectedDay = day;
    this.selectedIds = Array.from(new Set<string>(this.rows.filter((r: TranscriptRow): boolean =>
      r.day === day).map((r: TranscriptRow): string => r.id.split('#')[0])));
    this.sheet = true;
  }

  private async startRedo(scope: string, opts: RedoOpts): Promise<void> {
    this.sheet = false;
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.undoAt = 0;
    try {
      const out = await Redo.retranscribeSegments(this.context(), this.selectedDay, this.selectedIds,
        (stage: string): void => { this.message = stage; }, opts.asrSource);
      this.message = out.ok ? redoResult(out, scope, this.selectedIds.length) : out.error;
      this.undoAt = out.undoAt ?? 0;
      ImportManager.touch();
    } catch (_) {
      this.message = UiLanguage.text($r('app.string.ui_redo_failed'));
    } finally {
      this.busy = false;
      this.refresh();
    }
  }

  private undo(): void {
    const result = Redo.undo(this.context(), this.undoAt);
    this.message = result.ok ? UiLanguage.text($r('app.string.ui_redo_undone')) : result.error;
    this.undoAt = 0;
    ImportManager.touch();
  }

  @Builder
  private form() {
    RedoForm({ day: this.selectedDay, segments: this.selectedIds, onCancel: () => { this.sheet = false; },
      onStart: (scope: string, options: RedoOpts) => { this.startRedo(scope, options); } })
  }

  @Builder
  private details(item: ImportProgress) {
    Column({ space: 10 }) {
      Text(item.entry.title).fontSize(19).fontWeight(FontWeight.Medium).fontColor(AppColors.text).width('100%')
      Text(whenRecorded(item.entry.startMs) + ' · ' + redoDuration(item.entry.durationMs))
        .fontSize(13).fontColor(AppColors.sub)
      Text(recordingStatus(item)).fontSize(14)
        .fontColor(item.failed > 0 || item.entry.notesError ? AppColors.amber : AppColors.primary)
      if (item.failed > 0) {
        Button($r('app.string.ui_imp_asr_retry')).fontSize(14).height(40).width('100%')
          .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).onClick(() => this.retry())
      }
      if (this.rows.length) {
        Button(this.playing ? $r('app.string.ui_stop') : $r('app.string.ui_imp_whole'))
          .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).width('100%').height(44)
          .onClick(() => {
            if (this.playing) {
              this.stop();
            } else {
              this.play(0, true);
            }
          })
      }
      if (settled(item)) {
        ForEach(item.entry.days, (day: string) => {
          Button(UiLanguage.text($r('app.string.ui_redo_scope_trans')) + (item.entry.days.length > 1 ? ' · ' + day : ''))
            .fontSize(14).height(40).backgroundColor(AppColors.cardSoft).fontColor(AppColors.text).width('100%')
            .enabled(!this.busy && !item.entry.organize && this.rows.some((r: TranscriptRow): boolean => r.day === day))
            .onClick(() => { this.redo(day); })
        }, (day: string) => day)
        if (this.undoAt) {
          Text($r('app.string.ui_redo_done_undo')).fontSize(14).fontColor(AppColors.primary)
            .padding(8).onClick(() => this.undo())
        }
        Text($r('app.string.ui_imp_remove_audio')).fontSize(14).fontColor(AppColors.danger)
          .padding({ top: 6, bottom: 6 }).enabled(!this.busy).onClick(() => this.remove())
      }
    }.padding(16).alignItems(HorizontalAlign.Start).width('100%').backgroundColor(AppColors.card).borderRadius(20)
  }

  @Builder
  private summary() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text($r('app.string.ui_imp_org_text')).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(AppColors.text).layoutWeight(1)
        if (this.notes) {
          Text($r('app.string.ui_copy')).fontSize(14).fontColor(AppColors.primary)
            .onClick(() => { this.copy(this.notes?.summary ?? ''); })
        }
      }.width('100%')
      if (this.members.length > 1) {
        Text(UiLanguage.text($r('app.string.ui_imp_notes_with'), [`${this.members.length}`]))
          .fontSize(13).fontColor(AppColors.sub)
      }
      if (this.notes) {
        Text(this.notes.summary).fontSize(15).lineHeight(24).fontColor(AppColors.text).width('100%')
          .copyOption(CopyOptions.LocalDevice)
        Text(this.notes.provider + ' · ' + whenRecorded(this.notes.at)).fontSize(12).fontColor(AppColors.faint)
      }
      KindRow({ selected: this.category, choose: (kind: string) => { this.category = kind; } })
      Text($r('app.string.ui_imp_org_detail')).fontSize(13).fontColor(AppColors.sub).width('100%')
      Button(this.notes ? $r('app.string.ui_imp_org_retry') : $r('app.string.ui_imp_org_start'))
        .height(42).width('100%').fontSize(15).fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft)
        .enabled(this.canSummarize && !this.busy).opacity(this.canSummarize && !this.busy ? 1 : 0.5)
        .onClick(() => this.organize())
    }.padding(16).alignItems(HorizontalAlign.Start).width('100%').backgroundColor(AppColors.card).borderRadius(20)
  }

  @Builder
  private lines() {
    Column({ space: 9 }) {
      Row() {
        Text($r('app.string.ui_imp_origin')).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(AppColors.text).layoutWeight(1)
        if (this.rows.length) {
          Text($r('app.string.ui_copy')).fontSize(14).fontColor(AppColors.primary)
            .onClick(() => { this.copy(this.rows.map((r: TranscriptRow): string =>
              fileClock(r.startMs) + ' ' + r.spkName + ' ' + r.text).join('\n')); })
        }
      }.width('100%')
      Text(this.rows.length ? $r('app.string.ui_imp_tap') : $r('app.string.ui_imp_error_empty'))
        .fontSize(13).fontColor(AppColors.sub)
      ForEach(this.rows.slice(0, this.limit), (line: TranscriptRow, index: number) => {
        Column({ space: 4 }) {
          Text(fileClock(line.startMs) + '  ' + line.spkName).fontSize(12).fontColor(AppColors.sub)
          Text(line.text).fontSize(15).lineHeight(23).width('100%')
            .fontColor(this.playing === line.id ? AppColors.primary : AppColors.text)
        }.padding({ top: 4, bottom: 4 }).alignItems(HorizontalAlign.Start).width('100%').accessibilityGroup(true)
          .onClick(() => { this.play(index); })
      }, (line: TranscriptRow, index: number) => `${line.id}-${index}-${line.at}-${line.textEditedAt}-${line.spkName}`)
      if (this.rows.length > this.limit) {
        Text($r('app.string.ui_imp_more')).fontSize(14).fontColor(AppColors.primary)
          .width('100%').textAlign(TextAlign.Center).padding(10).onClick(() => { this.limit += 50; })
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding(16).backgroundColor(AppColors.card).borderRadius(20)
  }

  build() {
    Column() {
      AppHeader({ title: UiLanguage.text($r('app.string.ui_imp_history')), onBack: () => Nav.backOrHome() })
      if (this.message) {
        Text(this.message).fontSize(14).fontColor(AppColors.sub).padding({ bottom: 12 }).width('100%')
      }
      Scroll() {
        Column({ space: 12 }) {
          if (this.record) {
            this.details(this.record)
            this.summary()
            this.lines()
          }
        }.width('100%').padding({ bottom: 30 })
      }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
    }.width('100%').height('100%').backgroundColor(AppColors.bg).padding(AppMetrics.pagePadding)
      .bindSheet($$this.sheet, this.form(), {
        height: SheetSize.LARGE, showClose: false, dragBar: true, backgroundColor: AppColors.card
      })
  }
}
