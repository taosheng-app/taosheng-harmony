import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { vibrator } from '@kit.SensorServiceKit';
import { Marks, MarkRec } from '../core/Marks';
import { Player } from '../core/Player';
import { LineMarks } from '../core/LineMarks';
import { MarkBook } from '../core/MarkBook';
import { TranscriptRow, SegmentStore } from '../core/SegmentStore';
import { AppColors } from './AppUi';

export class MarkActions {
  static failed(): void {
    promptAction.showToast({ message: $r('app.string.ui_moment_error') });
  }

  static confirm(ctx: common.Context, m: MarkRec, changed: () => void): void {
    AlertDialog.show({
      title: $r('app.string.ui_moment_confirm'),
      message: $r('app.string.ui_moment_detail'),
      primaryButton: { value: $r('app.string.ui_moment_keep'), action: () => {} },
      secondaryButton: {
        value: $r('app.string.ui_moment_remove'), fontColor: AppColors.danger,
        action: () => {
          if (MarkBook.remove(ctx, m)) changed();
          else MarkActions.failed();
        }
      }
    });
  }

  static toggle(ctx: common.Context, row: TranscriptRow, mark: MarkRec | undefined, changed: () => void): void {
    if (mark) {
      MarkActions.confirm(ctx, mark, changed);
      return;
    }
    if (!Marks.add(ctx, row.startMs, '', LineMarks.source(row, true))) {
      MarkActions.failed();
      return;
    }
    changed();
    promptAction.showToast({ message: $r('app.string.ui_moment_saved') });
  }

  static vibrate(): void {
    try {
      vibrator.startVibration({ type: 'time', duration: 24 }, { id: 0, usage: 'touch' })
        .catch(() => {});
    } catch (_) {
      // 设备没有振动器时保留视觉反馈。
    }
  }
}

@Component
export struct MarkKey {
  @Prop lit: boolean = false;
  onMark: () => void = () => {};
  onHold: () => void = () => {};

  build() {
    Stack() {
      Stack() {
        Image($r('app.media.moment_outline')).width(17.5).height(17.5)
          .draggable(false).hitTestBehavior(HitTestMode.None)
        Image($r('app.media.moment_filled')).width(17.5).height(17.5)
          .draggable(false).hitTestBehavior(HitTestMode.None)
          .opacity(this.lit ? 1 : 0).animation({ duration: this.lit ? 90 : 160 })
      }.width(34).height(34).borderRadius(17).backgroundColor('#33FFFFFF').hitTestBehavior(HitTestMode.None)
    }
    .width(48).height(44)
    .accessibilityText($r('app.string.ui_moment_name'))
    .accessibilityDescription($r('app.string.ui_moment_today'))
    .priorityGesture(GestureGroup(GestureMode.Exclusive,
      LongPressGesture({ repeat: false, duration: 450 }).onAction(() => this.onHold()),
      TapGesture().onAction(() => this.onMark())
    ))
  }
}

@Component
export struct MarkSheet {
  @Prop day: string = '';
  onClose: () => void = () => {};
  onChanged: () => void = () => {};
  onPlay: (row: TranscriptRow) => void = () => {};
  onLocate: (row: TranscriptRow) => void = () => {};
  @State marks: MarkRec[] = [];
  @State editing: string = '';
  @State draft: string = '';
  private matches: Map<string, TranscriptRow> = new Map();

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const index = MarkBook.index(ctx, this.day, SegmentStore.loadTranscripts(ctx, this.day));
    this.matches = index.byMark;
    this.marks = index.dayMarks;
    this.editing = '';
    this.draft = '';
  }

  private changed(): void {
    this.reload();
    this.onChanged();
  }

  private save(m: MarkRec): void {
    if (MarkBook.note(getContext(this) as common.UIAbilityContext, m, this.draft)) this.changed();
    else MarkActions.failed();
  }

  private openLine(m: MarkRec, play: boolean): void {
    const r = this.matches.get(LineMarks.key(m));
    if (!r) return;
    this.onClose();
    if (play) this.onPlay(r);
    else this.onLocate(r);
  }

  @Builder
  item(m: MarkRec) {
    Column({ space: 6 }) {
      Row({ space: 12 }) {
        Text(LineMarks.clock(m.at)).fontSize(15).fontWeight(FontWeight.Bold)
          .fontColor(this.matches.has(LineMarks.key(m)) ? AppColors.primary : AppColors.text)
          .onClick(() => this.openLine(m, false))
        Blank()
        if (this.matches.has(LineMarks.key(m))) {
          Text($r('app.string.ui_moment_listen')).fontSize(13).height(40).fontColor(AppColors.primary)
            .onClick(() => this.openLine(m, true))
        }
        Text(m.label ? $r('app.string.ui_edit') : $r('app.string.ui_moment_note'))
          .fontSize(13).height(40).fontColor(AppColors.primary)
          .onClick(() => {
            this.draft = m.label;
            this.editing = LineMarks.key(m);
          })
        Text($r('app.string.ui_moment_remove')).fontSize(13).height(40).fontColor(AppColors.sub)
          .onClick(() => MarkActions.confirm(getContext(this) as common.UIAbilityContext, m, () => this.changed()))
      }.width('100%')
      Text() {
        Span($r('app.string.ui_moment_range'))
        Span('  ' + LineMarks.clock(Marks.startOf(m)) + ' – ' + LineMarks.clock(Marks.endOf(m)))
      }.fontSize(12).fontColor(AppColors.faint)
      if (this.editing === LineMarks.key(m)) {
        TextArea({ text: this.draft, placeholder: $r('app.string.ui_moment_note') })
          .fontSize(15).maxLength(80).onChange((v: string) => { this.draft = v; })
        Row({ space: 16 }) {
          Text(this.draft.length + '/80').fontSize(12).fontColor(AppColors.faint)
          Blank()
          Text($r('app.string.ui_cancel')).fontSize(14).height(40).fontColor(AppColors.sub)
            .onClick(() => { this.editing = ''; })
          Button($r('app.string.ui_save')).height(34).fontSize(14).backgroundColor(AppColors.primary)
            .onClick(() => this.save(m))
        }.width('100%')
      } else if (m.label) {
        Text(m.label).fontSize(15).fontColor(AppColors.text)
      }
      Text(this.matches.get(LineMarks.key(m))?.text || $r('app.string.ui_moment_missing'))
        .fontSize(14).fontColor(AppColors.sub).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        .onClick(() => this.openLine(m, false))
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 4, bottom: 16 })
  }

  build() {
    Column() {
      Row() {
        Text(this.day === Marks.dayOf(Date.now()) ? $r('app.string.ui_moment_today') : this.day)
          .fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
        Blank()
        Text($r('app.string.ui_done')).fontColor(AppColors.primary).height(44).onClick(() => this.onClose())
      }.width('100%')
      if (this.marks.length === 0) {
        Text(this.day === Marks.dayOf(Date.now()) ? $r('app.string.ui_moment_empty') : $r('app.string.ui_moment_none'))
          .width('100%').fontSize(15).fontColor(AppColors.sub).margin({ top: 16 })
      } else {
        List() {
          ForEach(this.marks, (m: MarkRec) => {
            ListItem() { this.item(m) }
          }, (m: MarkRec) => LineMarks.key(m) + ':' + m.label)
        }.layoutWeight(1).width('100%').divider({ strokeWidth: 0.5, color: AppColors.line })
      }
    }.padding({ left: 20, right: 20, bottom: 22 }).width('100%').height('100%').backgroundColor(AppColors.card)
  }
}

@Component
export struct PlaybackMark {
  current: () => TranscriptRow | undefined = () => undefined;
  onChanged: () => void = () => {};
  @State recent: MarkRec | undefined = undefined;
  private timer: number = -1;

  aboutToDisappear(): void {
    if (this.timer >= 0) clearTimeout(this.timer);
    this.recent = undefined;
  }

  private add(): void {
    const row = this.current();
    const ctx = getContext(this) as common.UIAbilityContext;
    if (!row || !Player.canReuse(Player.path)) {
      MarkActions.failed();
      return;
    }
    const m = MarkBook.playback(ctx, row, Player.path, Player.currentMs());
    if (!m) {
      MarkActions.failed();
      return;
    }
    this.recent = m;
    if (this.timer >= 0) clearTimeout(this.timer);
    this.timer = setTimeout(() => { this.recent = undefined; }, 4000);
    this.onChanged();
    MarkActions.vibrate();
    promptAction.showToast({ message: $r('app.string.ui_moment_saved') });
  }

  private undo(): void {
    if (this.recent && MarkBook.remove(getContext(this) as common.UIAbilityContext, this.recent)) {
      this.recent = undefined;
      this.onChanged();
    } else MarkActions.failed();
  }

  build() {
    Row({ space: 8 }) {
      Button($r('app.string.ui_moment_now')).height(32).fontSize(12)
        .fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft).onClick(() => this.add())
      if (this.recent) {
        Text($r('app.string.ui_undo')).fontColor(AppColors.primary).fontSize(12).height(32)
          .onClick(() => this.undo())
      }
    }
  }
}
