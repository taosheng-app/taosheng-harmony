import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { OptionRow } from '../../common/OptionRow';
import { Digest } from '../../core/Digest';
import { AsrRouter } from '../../core/AsrRouter';
import { FolderWatch } from '../../core/imports/FolderWatch';
import { countFolder, WatchedFolder } from '../../core/imports/FolderRules';
import { ImportChoice, ImportManager, failureCode } from '../../core/imports/ImportManager';
import { HISTORY_MODES, IMPORT_KINDS, ImportEntry, nearbyGroups, StartChoice } from '../../core/imports/ImportRules';
import { UiLanguage } from '../../i18n/UiLanguage';
import { RedoChoice, redoDuration, speechChoices } from '../redo/RedoChoices';
import { fileDay, fileClock, folderTotals, importError, kindName, kindTip, originName, periodName } from './ImportLabels';

@Component
export struct KindRow {
  @Prop selected: string = 'normal';
  choose: (kind: string) => void = () => {};

  build() {
    Column({ space: 8 }) {
      Row({ space: 4 }) {
        ForEach(IMPORT_KINDS, (kind: string) => {
          Text(kindName(kind)).fontSize(14).fontColor(this.selected === kind ? AppColors.primary : AppColors.sub)
            .fontWeight(this.selected === kind ? FontWeight.Medium : FontWeight.Regular)
            .textAlign(TextAlign.Center).constraintSize({ minHeight: 38 }).layoutWeight(1)
            .padding({ left: 2, right: 2 }).backgroundColor(this.selected === kind ? AppColors.card : Color.Transparent)
            .borderRadius(12).accessibilitySelected(this.selected === kind).onClick(() => { this.choose(kind); })
        }, (kind: string) => kind)
      }.padding(4).borderRadius(16).backgroundColor(AppColors.cardSoft).width('100%')
      Text(kindTip(this.selected)).fontSize(13).fontColor(AppColors.sub).width('100%')
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}

@Component
export struct ImportSetup {
  files: ImportEntry[] = [];
  folder: WatchedFolder | undefined = undefined;
  editing: boolean = false;
  onClose: () => void = () => {};
  @State private starts: StartChoice[] = [];
  @State private kind: string = 'normal';
  @State private source: string = '';
  @State private speech: RedoChoice[] = [];
  @State private history: string = 'new';
  @State private organize: boolean = false;
  @State private configured: boolean = false;
  @State private joining: boolean = false;
  @State private saving: boolean = false;
  @State private error: string = '';

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    this.starts = this.files.map((f: ImportEntry): StartChoice => {
      return { id: f.id, startMs: f.startMs, durationMs: f.durationMs };
    });
    this.kind = this.folder?.kind ?? (this.files.some((f: ImportEntry): boolean => f.kind === 'call') ?
      'call' : (this.files[0]?.kind ?? 'normal'));
    this.joining = !this.uncertain();
    this.speech = speechChoices(this.context());
    this.source = this.folder?.source ?? this.files[0]?.source ?? AsrRouter.current();
    this.history = this.folder?.history ?? 'new';
    this.configured = Digest.load(this.context());
    this.organize = this.configured && (this.folder?.organize ?? this.files[0]?.organize ?? false);
  }

  private file(row: StartChoice): ImportEntry {
    return this.files.find((f: ImportEntry): boolean => f.id === row.id) ?? this.files[0];
  }

  private uncertain(): boolean {
    return this.starts.some((time: StartChoice): boolean => {
      const f = this.file(time);
      return f.startMs === time.startMs && (f.timeOrigin === 'modified' || f.timeOrigin === 'received');
    });
  }

  private title(): string {
    if (this.folder) {
      return UiLanguage.text(this.editing ? $r('app.string.ui_imp_folder_manage') : $r('app.string.ui_imp_folder_add'));
    }
    return this.starts.length > 1 ? UiLanguage.text($r('app.string.ui_imp_confirm_many'), [`${this.starts.length}`]) :
      UiLanguage.text($r('app.string.ui_imp_confirm'));
  }

  private ready(): boolean {
    return !this.saving && this.speech.some((r: RedoChoice): boolean => r.ready && r.id === this.source) &&
      (this.folder !== undefined || this.starts.length > 0);
  }

  private replaceTime(row: StartChoice, date: Date): void {
    const index = this.starts.findIndex((v: StartChoice): boolean => v.id === row.id);
    if (index < 0) {
      return;
    }
    const fresh: StartChoice = { id: row.id, startMs: date.getTime(), durationMs: row.durationMs };
    this.starts.splice(index, 1, fresh);
    this.error = '';
  }

  private date(row: StartChoice): void {
    const cur = new Date(row.startMs);
    DatePickerDialog.show({
      start: new Date(1970, 0, 1), end: new Date(), selected: cur,
      onAccept: (v: DatePickerResult) => {
        cur.setFullYear(v.year ?? cur.getFullYear(), v.month ?? cur.getMonth(), v.day ?? cur.getDate());
        this.replaceTime(row, cur);
      }
    });
  }

  private time(row: StartChoice): void {
    const cur = new Date(row.startMs);
    TimePickerDialog.show({
      selected: cur, useMilitaryTime: true, format: TimePickerFormat.HOUR_MINUTE_SECOND,
      onAccept: (v: TimePickerResult) => {
        cur.setHours(v.hour, v.minute, v.second ?? 0, 0);
        this.replaceTime(row, cur);
      }
    });
  }

  private discard(row: StartChoice): void {
    try {
      ImportManager.discard(this.context(), row.id);
      this.starts = this.starts.filter((r: StartChoice): boolean => row.id !== r.id);
      if (this.starts.length === 0) {
        this.onClose();
      }
    } catch (e) {
      this.error = importError(failureCode(e as Error));
    }
  }

  private async commit(): Promise<void> {
    if (!this.ready()) {
      return;
    }
    this.saving = true;
    const ctx = this.context();
    const choice: ImportChoice = { kind: this.kind, source: this.source, organize: this.organize };
    try {
      if (this.folder) {
        if (this.editing) {
          FolderWatch.configure(ctx, this.folder.id, this.history, choice);
        } else {
          await FolderWatch.add(ctx, this.folder, this.history, choice);
        }
      } else {
        ImportManager.confirmBatch(ctx, this.starts, choice, this.joining);
      }
      this.onClose();
    } catch (e) {
      this.error = importError(failureCode(e as Error));
    } finally {
      this.saving = false;
    }
  }

  @Builder
  private startCard(row: StartChoice) {
    Column({ space: 7 }) {
      Row({ space: 12 }) {
        Text(this.file(row).title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
          .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.ui_imp_remove')).fontSize(13).fontColor(AppColors.sub)
          .padding({ top: 8, bottom: 8 }).onClick(() => this.discard(row))
      }.width('100%')
      Text(redoDuration(row.durationMs) + ' · ' +
        UiLanguage.text(originName(row.startMs === this.file(row).startMs ? this.file(row).timeOrigin : 'manual')))
        .fontSize(12).fontColor(AppColors.sub)
      Row({ space: 8 }) {
        Button(fileDay(row.startMs)).fontSize(14).height(38).layoutWeight(1.25)
          .fontColor(AppColors.primary).backgroundColor(AppColors.card).onClick(() => this.date(row))
        Button(fileClock(row.startMs)).fontSize(14).height(38).layoutWeight(1)
          .fontColor(AppColors.primary).backgroundColor(AppColors.card).onClick(() => this.time(row))
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(13).borderRadius(16).backgroundColor(AppColors.cardSoft)
  }

  @Builder
  private folderCard(folder: WatchedFolder) {
    Text(folder.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
    Text($r('app.string.ui_imp_folder_info')).fontSize(13).lineHeight(19).fontColor(AppColors.sub)
    Text($r('app.string.ui_imp_folder_period')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
    ForEach(HISTORY_MODES, (period: string) => {
      OptionRow({ title: UiLanguage.text(periodName(period)), chosen: this.history === period,
        note: period === 'new' ? '' : folderTotals(countFolder(folder.files, folder.added, period)),
        choose: () => { this.history = period; }
      })
    }, (period: string) => period)
    if (this.editing) {
      Text($r('app.string.ui_imp_new_only')).fontSize(13).fontColor(AppColors.sub)
    }
  }

  @Builder
  private switches() {
    if (!this.folder && this.starts.length > 1 && nearbyGroups(this.starts, true).length < this.starts.length) {
      Row({ space: 8 }) {
        Column({ space: 5 }) {
          Text(UiLanguage.text($r('app.string.ui_imp_join'), [`${nearbyGroups(this.starts, true).length}`]))
            .fontSize(15).fontColor(AppColors.text).width('100%')
          Text(this.uncertain() ? $r('app.string.ui_imp_estimate') : $r('app.string.ui_imp_join_hint'))
            .fontSize(13).fontColor(this.uncertain() ? AppColors.amber : AppColors.sub)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.joining }).selectedColor(AppColors.primary)
          .onChange((v: boolean) => { this.joining = v; })
      }.width('100%').margin({ top: 8 })
    }
    Row({ space: 8 }) {
      Column({ space: 5 }) {
        Text($r('app.string.ui_imp_org')).fontSize(15).fontColor(AppColors.text).width('100%')
        Text(this.configured ? $r('app.string.ui_imp_org_detail') : $r('app.string.ui_imp_error_model'))
          .fontSize(13).fontColor(AppColors.sub)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: this.organize }).selectedColor(AppColors.primary)
        .enabled(this.configured).onChange((v: boolean) => { this.organize = v; })
    }.width('100%').margin({ top: 8, bottom: 8 })
  }

  build() {
    Column({ space: 12 }) {
      Text(this.title()).fontSize(21).fontWeight(FontWeight.Bold).fontColor(AppColors.text).width('100%')
      Scroll() {
        Column({ space: 10 }) {
          if (this.folder) {
            this.folderCard(this.folder)
          } else {
            ForEach(this.starts, (row: StartChoice) => {
              this.startCard(row)
            }, (row: StartChoice) => row.id + '-' + row.startMs)
          }
          Text($r('app.string.ui_redo_choose_asr')).fontSize(13).fontColor(AppColors.sub).margin({ top: 5 })
          ForEach(this.speech, (item: RedoChoice) => {
            OptionRow({ title: item.title, note: item.note, chosen: this.source === item.id && item.ready,
              ready: item.ready, choose: () => { this.source = item.id; } })
          }, (item: RedoChoice) => item.id)
          Text(this.folder ? $r('app.string.ui_imp_kind_folder') : $r('app.string.ui_imp_kind'))
            .fontSize(13).fontColor(AppColors.sub).margin({ top: 6 })
          KindRow({ selected: this.kind, choose: (v: string) => { this.kind = v; } })
          this.switches()
          Text($r('app.string.ui_imp_retention_note')).fontSize(12).lineHeight(18).fontColor(AppColors.sub)
            .width('100%')
        }.alignItems(HorizontalAlign.Start).width('100%')
      }.layoutWeight(1).width('100%').align(Alignment.Top)
      if (this.error) {
        Text(this.error).fontSize(13).fontColor(AppColors.danger).width('100%')
      }
      Row({ space: 10 }) {
        Button($r('app.string.ui_cancel')).fontSize(15).layoutWeight(1).height(48).enabled(!this.saving)
          .backgroundColor(AppColors.cardSoft).fontColor(AppColors.text).onClick(() => this.onClose())
        Button(this.folder ? (this.editing ? $r('app.string.ui_save') : $r('app.string.ui_imp_folder_enable')) :
          (this.starts.length > 1 ? $r('app.string.ui_imp_go_all') : $r('app.string.ui_imp_go')))
          .height(48).layoutWeight(1.7).fontSize(15).backgroundColor(AppColors.primary)
          .fontColor(AppColors.onAccent).enabled(this.ready()).opacity(this.ready() ? 1 : 0.45)
          .onClick(() => { this.commit(); })
      }.width('100%')
    }.width('100%').height('100%').padding({ left: 20, right: 20, top: 6, bottom: 24 })
  }
}
