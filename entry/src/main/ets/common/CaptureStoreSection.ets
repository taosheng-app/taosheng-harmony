import { common } from '@kit.AbilityKit';
import { RecordingPackSheet } from '../features/settings/RecordingPackSheet';
import { AppColors } from './AppUi';
import { AppMotion } from './AppMotion';
import { Retention } from '../core/Retention';
import { Storage, StorageUsage, UsageRow } from '../core/Storage';
import { AudioStorageSheet, retainLabel } from '../features/settings/AudioStorageSheet';

/** “录音管理”和“存储空间”打开同一份录音保留设置。 */
@Component
export struct CaptureStoreSection {
  toPush: () => void = () => {};
  @State days: number = 0;
  @State keep: boolean = true;
  @State usageText: string = '';
  @State open: boolean = false;
  @State packing: boolean = false;
  private sequence: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  aboutToDisappear(): void {
    this.sequence++;
  }

  private refresh(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const p = Retention.load(ctx);
    this.days = p.days;
    this.keep = p.keepStarred;
    const ticket = ++this.sequence;
    Storage.scanAsync(ctx).then((usage: StorageUsage) => {
      if (ticket === this.sequence) {
        const clips = usage.rows.find((r: UsageRow) => r.key === 'segments');
        this.usageText = clips ? Storage.human(clips.bytes) : '';
      }
    }).catch((): void => {});
  }

  @Builder
  pack() {
    RecordingPackSheet({ close: () => { this.packing = false; } })
  }

  @Builder
  sheet() {
    AudioStorageSheet({ changed: () => this.refresh(), toPush: () => { this.open = false; this.toPush(); } })
  }

  @Builder
  row(title: Resource, sub: ResourceStr, click: () => void) {
    Row({ space: 12 }) {
      Text(title).fontSize(15).fontColor(AppColors.text).fontWeight(FontWeight.Medium)
      Text(sub).fontSize(13).lineHeight(19).fontColor(AppColors.sub).layoutWeight(1)
        .textAlign(TextAlign.End)
      Text('›').fontSize(20).fontColor(AppColors.faint)
    }.constraintSize({ minHeight: 52 }).padding({ top: 8, bottom: 8 }).width('100%')
      .clickEffect(AppMotion.press()).onClick(click)
  }

  build() {
    Column({ space: 9 }) {
      Text($r('app.string.ui_store_audio_folder')).fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor(AppColors.sub).width('100%').padding({ left: 4 })
      Column() {
        this.row($r('app.string.ui_store_clip'), retainLabel(this.days) +
          (this.keep && this.days > 0 ? ' ★' : '') + (this.usageText ? ' · ' + this.usageText : ''), () => {
          this.refresh();
          this.open = true;
        })
        Divider().strokeWidth(0.5).color(AppColors.line)
        this.row($r('app.string.ui_store_export'), $r('app.string.ui_store_export_hint'), () => {
          this.packing = true;
        })
      }.padding({ left: 16, right: 16 }).width('100%').borderRadius(22).backgroundColor(AppColors.card)
        .bindSheet($$this.open, this.sheet(), {
          height: SheetSize.FIT_CONTENT, dragBar: true, showClose: false, backgroundColor: AppColors.card,
        })
    }.width('100%')
      .bindSheet($$this.packing, this.pack(), {
        height: SheetSize.LARGE, dragBar: true, showClose: false, backgroundColor: AppColors.card,
      })
  }
}
