import { Modules } from '../core/modules/Modules';
import { NpuPacks } from '../core/NpuPacks';
import { common } from '@kit.AbilityKit';
import { statfs } from '@kit.CoreFileKit';
import { AppColors } from '../common/AppUi';
import { AppMotion } from '../common/AppMotion';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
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
    tint: '#5B5BD6', folders: ['sleep-model', 'om', 'om128'] },
  { id: 'records', title: $r('app.string.ui_store_records'), hint: $r('app.string.ui_store_records_hint'),
    tint: '#3B82C4', folders: ['transcripts', 'digest', 'diary', 'sleep', 'location'] },
  { id: 'safety', title: $r('app.string.ui_store_safety'), hint: $r('app.string.ui_store_safety_hint'),
    tint: '#34A853', folders: ['before-restore'] },
  { id: 'cache', title: $r('app.string.ui_store_cache'), hint: $r('app.string.ui_store_cache_hint'),
    tint: '#E0A030', folders: ['quick', 'export'] },
  { id: 'other', title: $r('app.string.ui_store_other'), hint: $r('app.string.ui_store_other_hint'),
    tint: '#8E8E93', folders: [] },
];

@Component
export struct StoragePanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  @StorageProp('uiLocale') locale: string = 'zh-Hans';
  @State sizes: number[] = [0, 0, 0, 0, 0, 0];
  @State total: number = -1;
  @State free: number = -1;
  @State error: boolean = false;
  @State scanning: boolean = false;
  @State message: string = '';
  @State sheetId: string = '';
  @State open: boolean = false;
  @State npuBytes: number = 0;
  @State shortBytes: number = 0;
  private seq: number = 0;

  aboutToAppear(): void {
    this.navigation.show = (): void => this.onRouteShow();
    if (this.navigation.embedded) this.onRouteShow();
  }

  private onRouteShow(): void {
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
    this.shortBytes = rows.find((r: UsageRow) => r.key === 'om128')?.bytes ?? 0;
    this.npuBytes = this.shortBytes + (rows.find((r: UsageRow) => r.key === 'om')?.bytes ?? 0);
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

  @State removable: number = 0;

  private removeNpu(shortOnly: boolean): void {
    AlertDialog.show({
      title: UiLanguage.text(shortOnly ? $r('app.string.ui_npu_remove_short') : $r('app.string.ui_npu_remove')),
      message: UiLanguage.text($r('app.string.ui_npu_confirm')),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_imp_remove'), fontColor: AppColors.danger, action: () => {
        this.open = false;
        if (NpuPacks.busy) {
          this.message = UiLanguage.text($r('app.string.ui_npu_blocked'));
          return;
        }
        const ctx = getContext(this) as common.UIAbilityContext;
        this.message = NpuPacks.remove(ctx.filesDir, shortOnly) ? '' : UiLanguage.text($r('app.string.ui_npu_failed'));
        AppStorage.setOrCreate('npuRemoval', Date.now());
        this.refresh();
      } }
    });
  }

  private removeSafety(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    reviewCleanup(ctx, StorageCleanup.plan(ctx, 'safety', 0, true), $r('app.string.ui_store_safety_info'), (message: string) => {
      this.open = false;
      this.message = message;
      this.refresh();
    });
  }

  private select(id: string): void {
    this.message = '';
    if (['models', 'safety', 'audio', 'records'].includes(id)) {
      if (id === 'safety') {
        const ctx = getContext(this) as common.UIAbilityContext;
        const plan = StorageCleanup.plan(ctx, 'safety', 0, true);
        this.removable = plan.blocked ? -1 : plan.bytes;
      }
      this.sheetId = id;
      this.open = true;
    } else if (id === 'cache') {
      const ctx = getContext(this) as common.UIAbilityContext;
      reviewCleanup(ctx, StorageCleanup.plan(ctx, id, 0, true), $r('app.string.ui_store_cache_info'), (message: string) => {
        this.message = message;
        this.refresh();
      });
    }
  }

  @Builder
  modelRow(label: Resource, value: string) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(label).fontSize(15).fontWeight(500).fontColor(AppColors.text)
        Text(value).fontSize(13).lineHeight(18).fontColor(AppColors.sub)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text($r('app.string.ui_st_included')).fontSize(13).fontColor(AppColors.sub)
    }.width('100%').padding({ top: 8, bottom: 8 })
  }

  @Builder
  sheet() {
    if (this.sheetId === 'audio') {
      AudioStorageSheet({ changed: () => this.refresh(), toPush: () => {
        this.open = false;
        this.navigation.next('push');
      } })
    } else if (this.sheetId === 'records') {
      RecordCleanupSheet({ changed: () => this.refresh(), close: () => { this.open = false; },
        backup: () => this.navigation.next('DataPage') })
    } else if (this.sheetId === 'models') {
      Column({ space: 10 }) {
        Text($r('app.string.ui_store_models')).fontSize(20).fontWeight(600).fontColor(AppColors.text).width('100%')
        this.modelRow($r('app.string.ui_st_asr'), 'SenseVoice · Paraformer')
        this.modelRow($r('app.string.ui_voiceprint'), 'CAMPPlus · pyannote')
        this.modelRow($r('app.string.ui_env'), 'Zipformer Small')
        if (this.npuBytes > 0) {
          if (this.shortBytes > 0 && this.shortBytes < this.npuBytes) {
            Button(UiLanguage.text($r('app.string.ui_npu_remove_short')) + ' · ' + Storage.human(this.shortBytes))
              .width('100%').height(40).fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft)
              .onClick(() => this.removeNpu(true))
          }
          Button(UiLanguage.text($r('app.string.ui_npu_remove')) + ' · ' + Storage.human(this.npuBytes))
            .width('100%').height(40).fontColor(AppColors.danger).backgroundColor(AppColors.primarySoft)
            .onClick(() => this.removeNpu(false))
        }
        Text($r('app.string.ui_store_models_note')).fontSize(13).fontColor(AppColors.sub).lineHeight(19).width('100%')
        if (this.navigation.embedded) {
          Button($r('app.string.ui_st_change')).width('100%').height(44).fontColor(AppColors.primary)
            .backgroundColor(AppColors.primarySoft)
            .onClick(() => { this.open = false; this.navigation.next('transcript'); })
        }
      }.width('100%').padding({ top: 10, bottom: 32, left: 20, right: 20 })
    } else if (this.sheetId === 'safety') {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Text($r('app.string.ui_store_safety')).fontSize(20).fontWeight(600).fontColor(AppColors.text).layoutWeight(1)
          Text(Storage.human(this.sizes[3])).fontSize(14).fontColor(AppColors.sub)
        }.width('100%')
        Text($r('app.string.ui_st_safety_note')).fontSize(15).lineHeight(22).fontColor(AppColors.text).width('100%')
        Text(this.removable < 0 ? $r('app.string.ui_store_blocked') : this.removable === 0 ? $r('app.string.ui_st_no_safety') : $r('app.string.ui_store_safety_info'))
          .fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
        Button($r('app.string.ui_st_remove_safety')).width('100%').height(44).enabled(this.removable > 0)
          .backgroundColor(AppColors.dangerSoft).fontColor(AppColors.danger).onClick(() => this.removeSafety())
        Button($r('app.string.ui_cancel')).width('100%').height(44).backgroundColor(AppColors.cardSoft).fontColor(AppColors.text)
          .onClick(() => { this.open = false; })
      }.width('100%').padding({ top: 10, bottom: 32, left: 20, right: 20 })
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
      SettingsBar({ inset: true, title: UiLanguage.text($r('app.string.ui_storage')), onBack: () => this.navigation.close() })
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
            Row({ space: 18 }) {
              Text($r('app.string.ui_backup')).fontSize(14).fontColor(AppColors.primary).height(36)
                .onClick(() => { this.navigation.next('DataPage'); })
              if (this.navigation.embedded && Modules.route('push')) {
                Text($r('app.string.ui_push')).fontSize(14).fontColor(AppColors.primary).height(36)
                  .onClick(() => { this.navigation.next('push'); })
              }
            }.width('100%')
          }.padding(16).alignItems(HorizontalAlign.Start).width('100%').borderRadius(22).backgroundColor(AppColors.card)
        }.width('100%').padding({ bottom: 30 + this.bottomPad })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
    }.padding({ left: 16, right: 16 }).width('100%').height('100%').backgroundColor(AppColors.bg)
      .bindSheet($$this.open, this.sheet(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: true, backgroundColor: AppColors.card,
      })
  }
}
