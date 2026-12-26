import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { statfs } from '@kit.CoreFileKit';
import { AppColors, AppHeader, AppMetrics } from '../common/AppUi';
import { AppMotion } from '../common/AppMotion';
import { Nav } from '../common/Nav';
import { Storage, StorageUsage, UsageRow } from '../core/Storage';
import { StorageCleanup } from '../core/StorageCleanup';
import { AudioStorageSheet } from '../features/settings/AudioStorageSheet';
import { RecordCleanupSheet } from '../features/settings/RecordCleanupSheet';
import { reviewCleanup } from '../features/settings/CleanupDialog';
import { UiLanguage } from '../i18n/UiLanguage';

interface StorageKind {
  id: string;
  title: Resource;
  hint: Resource;
  tint: string;
  folders: string[];
}

const KINDS: StorageKind[] = [
  { id: 'audio', title: $r('app.string.ui_store_audio'), hint: $r('app.string.ui_store_audio_hint'),
    tint: '#F07B2E', folders: ['segments', 'sessions'] },
  { id: 'models', title: $r('app.string.ui_store_models'), hint: $r('app.string.ui_store_models_hint'),
    tint: '#5B5BD6', folders: ['sleep-model'] },
  { id: 'records', title: $r('app.string.ui_store_records'), hint: $r('app.string.ui_store_records_hint'),
    tint: '#3B82C4', folders: ['transcripts', 'digest', 'diary', 'sleep', 'location'] },
  { id: 'safety', title: $r('app.string.ui_store_safety'), hint: $r('app.string.ui_store_safety_hint'),
    tint: '#34A853', folders: ['before-restore'] },
  { id: 'cache', title: $r('app.string.ui_store_cache'), hint: $r('app.string.ui_store_cache_hint'),
    tint: '#E0A030', folders: ['quick', 'export'] },
  { id: 'other', title: $r('app.string.ui_store_other'), hint: $r('app.string.ui_store_other_hint'),
    tint: '#8E8E93', folders: [] },
];

@Entry
@Component
struct StoragePage {
  @StorageProp('uiLocale') locale: string = 'zh-Hans';
  @State sizes: number[] = [0, 0, 0, 0, 0, 0];
  @State total: number = -1;
  @State free: number = -1;
  @State error: boolean = false;
  @State scanning: boolean = false;
  @State message: string = '';
  @State sheetId: string = '';
  @State open: boolean = false;
  private seq: number = 0;

  onPageShow(): void {
    if (this.total < 0 && Storage.cachedAt() > 0) {
      this.fill(Storage.cached(), Storage.cachedTotal());
    }
    this.refresh();
  }

  aboutToDisappear(): void {
    this.seq++;
  }

  private fill(rows: UsageRow[], total: number): void {
    const sizes: number[] = KINDS.map(() => 0);
    for (const row of rows) {
      const index: number = KINDS.findIndex((group: StorageKind) => group.folders.includes(row.key));
      sizes[index >= 0 ? index : KINDS.length - 1] += row.bytes;
    }
    this.sizes = sizes;
    this.total = total;
  }

  private refresh(): void {
    const ticket = ++this.seq;
    const ctx = getContext(this) as common.UIAbilityContext;
    this.scanning = true;
    this.error = false;
    statfs.getFreeSize(ctx.filesDir).then((bytes: number) => {
      if (ticket === this.seq) {
        this.free = bytes;
      }
    }).catch(() => {
      if (ticket === this.seq) {
        this.free = -1;
      }
    });
    Storage.scanAsync(ctx).then((info: StorageUsage) => {
      if (ticket === this.seq) {
        this.fill(info.rows, info.total);
        this.scanning = false;
      }
    }).catch(() => {
      if (ticket === this.seq) {
        this.scanning = false;
        this.error = true;
      }
    });
  }

  private select(id: string): void {
    this.message = '';
    if (id === 'models') {
      AlertDialog.show({ title: $r('app.string.ui_store_models'), message: $r('app.string.ui_store_models_note'),
        confirm: { value: $r('app.string.ui_ok'), action: () => {} } });
    } else if (id === 'audio' || id === 'records') {
      this.sheetId = id;
      this.open = true;
    } else if (id === 'cache' || id === 'safety') {
      const ctx = getContext(this) as common.UIAbilityContext;
      reviewCleanup(ctx, StorageCleanup.plan(ctx, id, 0, true), id === 'cache' ?
        $r('app.string.ui_store_cache_info') : $r('app.string.ui_store_safety_info'), (message: string) => {
        this.message = message;
        this.refresh();
      });
    }
  }

  @Builder
  sheet() {
    if (this.sheetId === 'audio') {
      AudioStorageSheet({ changed: () => this.refresh() })
    } else if (this.sheetId === 'records') {
      RecordCleanupSheet({ changed: () => this.refresh(), close: () => { this.open = false; } })
    }
  }

  @Builder
  summary() {
    Column({ space: 10 }) {
      Text($r('app.string.ui_store_total')).fontSize(14).fontColor(AppColors.sub).width('100%')
      Row({ space: 12 }) {
        Text(this.total < 0 ? '—' : Storage.human(this.total)).fontSize(30).fontWeight(FontWeight.Bold)
          .fontColor(AppColors.text).layoutWeight(1).maxLines(1).minFontSize(18).maxFontSize(30)
        if (this.scanning) {
          LoadingProgress().height(20).width(20).color(AppColors.primary)
        }
      }.width('100%')
      Row() {
        ForEach(KINDS, (kind: StorageKind, index: number) => {
          if (this.sizes[index] > 0) {
            Row().height(12).width(`${100 * this.sizes[index] / Math.max(1, this.total)}%`)
              .backgroundColor(kind.tint)
          }
        }, (kind: StorageKind) => 'bar-' + kind.id)
      }.height(12).width('100%').borderRadius(6).clip(true).backgroundColor(AppColors.fill)
      if (this.error) {
        Text($r('app.string.ui_store_scan_error')).fontColor(AppColors.danger).fontSize(14).onClick(() => this.refresh())
      } else if (this.free >= 0) {
        Text(UiLanguage.text($r('app.string.ui_store_free'), [Storage.human(this.free)]))
          .fontSize(13).fontColor(AppColors.sub).width('100%')
      }
    }.padding(18).width('100%').alignItems(HorizontalAlign.Start).borderRadius(22).backgroundColor(AppColors.card)
  }

  @Builder
  item(kind: StorageKind, idx: number) {
    Row({ space: 11 }) {
      Row().width(10).height(10).backgroundColor(kind.tint).borderRadius(5)
      Column({ space: 3 }) {
        Text(kind.title).fontSize(16).fontColor(AppColors.text)
        Text(kind.hint).fontSize(12).lineHeight(17).fontColor(AppColors.faint)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.total < 0 ? '' : Storage.human(this.sizes[idx])).fontSize(14).fontColor(AppColors.sub)
      if (kind.id === 'cache') {
        Text($r('app.string.ui_store_clean')).fontSize(14).fontColor(AppColors.primary)
      } else {
        Text('›').fontSize(20).fontColor(kind.id === 'other' ? Color.Transparent : AppColors.faint)
      }
    }.width('100%').constraintSize({ minHeight: 63 }).padding({ top: 12, bottom: 12 })
      .clickEffect(AppMotion.press()).enabled(kind.id !== 'other' && (this.total >= 0 || kind.id === 'audio'))
      .onClick(() => this.select(kind.id))
  }

  build() {
    Column() {
      AppHeader({ title: UiLanguage.text($r('app.string.ui_storage')), onBack: () => Nav.backOrHome() })
      Scroll() {
        Column({ space: 16 }) {
          this.summary()
          Column() {
            ForEach(KINDS, (kind: StorageKind, idx: number) => {
              if (idx > 0) {
                Divider().color(AppColors.line).strokeWidth(0.5).margin({ left: 22 })
              }
              this.item(kind, idx)
            }, (kind: StorageKind) => kind.id)
          }.padding({ left: 16, right: 16 }).borderRadius(22).backgroundColor(AppColors.card).width('100%')
          if (this.message) {
            Text(this.message).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
          }
          Text($r('app.string.ui_store_place')).fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor(AppColors.sub).width('100%').padding({ left: 4 })
          Column({ space: 12 }) {
            Text($r('app.string.ui_store_explain')).fontSize(14).lineHeight(21).fontColor(AppColors.text)
            Text($r('app.string.ui_backup')).fontSize(15).fontColor(AppColors.primary).width('100%')
              .onClick(() => { router.pushUrl({ url: 'pages/DataPage' }); })
          }.padding(16).alignItems(HorizontalAlign.Start).width('100%').borderRadius(22).backgroundColor(AppColors.card)
        }.width('100%').padding({ bottom: 30 })
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }.padding(AppMetrics.pagePadding).width('100%').height('100%').backgroundColor(AppColors.bg)
      .bindSheet($$this.open, this.sheet(), {
        height: SheetSize.LARGE, showClose: false, dragBar: true, backgroundColor: AppColors.card,
      })
  }
}
