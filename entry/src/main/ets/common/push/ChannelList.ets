import { ScreenArchive } from '../../core/screentime/ScreenArchive';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { CHANNEL_KINDS, PushChannel } from '../../core/push/ChannelRules';
import { ChannelRunner } from '../../core/push/ChannelRunner';
import { ChannelStore } from '../../core/push/ChannelStore';
import { pushClock, topicLabel } from '../../core/push/PushContent';
import { Receipt, recent } from '../../core/push/Receipts';
import { channelProblem, kindName, summary } from './ChannelLabels';

@Component
export struct DeliveryRow {
  @Prop item: Receipt;
  @Prop name: string = '';

  build() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(this.item.topic === 'test' ? $r('app.string.ui_ch_push_test') : topicLabel(this.item.topic))
          .fontSize(14).fontWeight(500).fontColor(AppColors.text).layoutWeight(1)
        Text(this.item.day + ' · ' + pushClock(this.item.at)).fontColor(AppColors.faint).fontSize(12)
      }.width('100%')
      Text(this.item.error ? channelProblem(this.item.error) :
        UiLanguage.text($r('app.string.ui_ch_sent'), [String(this.item.count)]))
        .fontColor(this.item.error ? AppColors.danger : AppColors.sub).fontSize(13).width('100%')
      if (this.name) {
        Text(this.name).fontSize(12).fontColor(AppColors.faint).width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct ChannelList {
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private hasScreenHistory: boolean = ScreenArchive.available(this.ctx.filesDir);
  private store: ChannelStore = new ChannelStore(this.ctx);
  private kinds: string[] = CHANNEL_KINDS;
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
    this.adding = false;
    router.pushUrl({ url: 'pages/ChannelPage', params: { kind: kind, id: id } });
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
      SectionCard() {
        Row({ space: 6 }) {
          Text(UiLanguage.text($r('app.string.ui_ch_list'), [String(this.rows.length)])).layoutWeight(1)
            .fontColor(AppColors.text).fontWeight(600).fontSize(16)
          Button(this.adding ? $r('app.string.ui_cancel') : $r('app.string.ui_ch_add'))
            .height(36).fontSize(14).backgroundColor(this.adding ? AppColors.cardSoft : AppColors.action)
            .fontColor(this.adding ? AppColors.sub : AppColors.onAction).enabled(!this.warning)
            .onClick(() => { this.adding = !this.adding; })
        }.width('100%')
        if (this.warning) {
          Text(this.warning).fontSize(13).fontColor(AppColors.danger).width('100%')
        } else if (this.adding) {
          Text($r('app.string.ui_ch_choose')).fontSize(13).fontColor(AppColors.sub).width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.kinds, (kind: string) => {
              Button(kindName(kind)).fontSize(14).height(38).fontColor(AppColors.primary)
                .backgroundColor(AppColors.primarySoft).margin({ right: 6, bottom: 8 })
                .onClick(() => { this.open(kind, ''); })
            }, (kind: string) => kind)
          }.width('100%')
        } else if (!this.rows.length) {
          Text($r('app.string.ui_ch_none')).fontSize(13).fontColor(AppColors.faint).width('100%')
        }
        ForEach(this.rows, (row: PushChannel) => {
          Divider().color(AppColors.hairline)
          this.channel(row)
        }, (row: PushChannel) => row.id + row.revision + String(this.version))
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
