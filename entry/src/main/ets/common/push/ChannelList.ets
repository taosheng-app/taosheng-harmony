import { ScreenArchive } from '../../core/screentime/ScreenArchive';
import { common } from '@kit.AbilityKit';
import { ChannelEditor, ChannelNavigation } from './ChannelEditor';
import { DeliveryRow } from './DeliveryRow';
import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { PushChannel } from '../../core/push/ChannelRules';
import { ChannelRunner } from '../../core/push/ChannelRunner';
import { ChannelStore } from '../../core/push/ChannelStore';
import { Receipt, recent } from '../../core/push/Receipts';
import { channelTint, channelProblem, kindName, summary } from './ChannelLabels';

@Component
export struct ChannelList {
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private hasScreenHistory: boolean = ScreenArchive.available(this.ctx.filesDir);
  private store: ChannelStore = new ChannelStore(this.ctx);
  private nav: ChannelNavigation = new ChannelNavigation();
  @State editing: string = '';
  @State kind: string = '';
  @StorageProp('channelHistoryAt') @Watch('refresh') version: number = 0;
  @State rows: PushChannel[] = [];
  @State receipts: Receipt[] = [];
  @State warning: string = '';
  @State adding: boolean = false;
  @State active: string[] = [];

  aboutToAppear(): void {
    this.refresh();
  }

  private refresh(): void {
    try {
      this.rows = this.store.list();
      this.active = this.rows.filter(ch => ChannelRunner.busy(ch.id)).map((ch: PushChannel): string => ch.id);
      const list: Receipt[] = [];
      for (const ch of this.rows) {
        try {
          list.push(...recent(this.ctx, ch.id).slice(0, 5));
        } catch (_) {}
      }
      this.receipts = list.sort((a: Receipt, b: Receipt): number => b.at - a.at).slice(0, 5);
      this.warning = '';
    } catch (_) {
      this.warning = UiLanguage.text($r('app.string.ui_ch_readonly'));
    }
  }

  private name(id: string): string {
    return this.rows.find(ch => ch.id === id)?.name ?? '';
  }

  private open(kind: string, id: string): void {
    this.editing = id;
    this.kind = kind;
    this.adding = true;
  }

  @Builder
  form() {
    ChannelEditor({ nav: this.nav, initialId: this.editing, initialKind: this.kind, embedded: true,
      close: () => { this.adding = false; this.refresh(); } })
  }

  private change(row: PushChannel): void {
    if (!row.enabled) {
      this.open(row.kind, row.id);
      return;
    }
    try {
      this.store.toggle(row.id, false);
      this.refresh();
    } catch (_) {
      this.warning = UiLanguage.text($r('app.string.ui_ch_failed'));
    }
  }

  @Builder
  channel(row: PushChannel) {
    Row({ space: 8 }) {
      Text(kindName(row.kind).substring(0, 1)).fontSize(15).fontWeight(600).fontColor(channelTint(row.kind))
        .width(36).height(36).textAlign(TextAlign.Center).borderRadius(18)
        .backgroundColor(channelTint(row.kind, '24')).onClick(() => { this.open(row.kind, row.id); })
      Column({ space: 5 }) {
        Text(row.name).fontSize(16).fontWeight(500).fontColor(AppColors.text).width('100%').maxLines(2)
        Text(summary(row, this.hasScreenHistory) + ' → ' + kindName(row.kind)).fontSize(12).fontColor(AppColors.sub).maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        if (this.active.includes(row.id)) {
          Text($r('app.string.ui_ch_sending')).fontSize(12).fontColor(AppColors.primary)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start).onClick(() => { this.open(row.kind, row.id); })
      Button(row.enabled ? $r('app.string.ui_pause') : $r('app.string.ui_provider_off'))
        .backgroundColor(row.enabled ? AppColors.primarySoft : AppColors.cardSoft).fontSize(12)
        .fontColor(row.enabled ? AppColors.primary : AppColors.sub).height(32)
        .onClick(() => { this.change(row); })
      Text('›').fontColor(AppColors.faint).fontSize(20).onClick(() => { this.open(row.kind, row.id); })
    }.width('100%').padding({ top: 4, bottom: 4 })
  }

  build() {
    Column({ space: 12 }) {
      Text($r('app.string.ui_ch_intro')).fontSize(13).fontColor(AppColors.sub).width('100%').lineHeight(20)
      Row({ space: 6 }) {
        Text(UiLanguage.text($r('app.string.ui_ch_list'), [String(this.rows.length)])).layoutWeight(1)
          .fontColor(AppColors.sub).fontWeight(500).fontSize(13)
        Button($r('app.string.ui_ch_add')).height(32).fontSize(13).backgroundColor(AppColors.primarySoft)
          .fontColor(AppColors.primary).enabled(!this.warning)
          .onClick(() => { this.open('PushPlus', ''); })
          .bindSheet($$this.adding, this.form(), {
            height: '89%', dragBar: true, showClose: false, backgroundColor: AppColors.card,
            onWillDismiss: (action: DismissSheetAction) => {
              if (this.nav.back) this.nav.back();
              else action.dismiss();
            },
            onDisappear: () => { this.nav.back = undefined; this.refresh(); }
          })
      }.width('100%')
      SectionCard() {
        if (this.warning) {
          Text(this.warning).fontSize(13).fontColor(AppColors.danger).width('100%')
        } else if (!this.rows.length) {
          Text($r('app.string.ui_ch_none')).fontSize(13).fontColor(AppColors.faint).width('100%')
        }
        ForEach(this.rows, (row: PushChannel, i: number) => {
          if (i > 0) {
            Divider().color(AppColors.hairline)
          }
          this.channel(row)
        }, (row: PushChannel, i: number) => row.id + row.revision + String(this.version) + '-' + i)
      }
      if (this.receipts.length) {
        SectionCard({ title: $r('app.string.ui_ch_recent') }) {
          ForEach(this.receipts, (item: Receipt) => {
            DeliveryRow({ item: item, name: this.name(item.id) })
          }, (item: Receipt, i: number) => item.id + item.topic + item.at + ':' + i + ':' + this.version)
        }
      }
    }.width('100%')
  }
}
