import { AppFlags, Settings } from '../../core/Settings';
import { Access, Feature } from '../../core/access/Access';
import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { SectionCard, AppColors } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { RecorderHub, RecorderState, RecordingChoice } from '../../core/devices/RecorderHub';
import { SavedRecorder, RecorderPeer, TAG, BEAN, SONI } from '../../core/devices/Discovery';
import { AsrRouter } from '../../core/AsrRouter';
import { cardStatus, cardSummary, cardDescription, cardDate, cardSize } from './RecorderText';

@Component
export struct RecorderSection {
  @StorageProp('cardRevision') @Watch('sync') revision: number = 0;
  @State private data: RecorderState = new RecorderState();
  @State private expanded: boolean = false;
  @State private hidden: string[] = AppFlags.hiddenRecorderKinds.slice();
  private readonly families: string[] = [BEAN, SONI, TAG];
  @State private limit: number = 12;
  @State private more: boolean = false;
  @State private message: string = '';
  private hub: RecorderHub = RecorderHub.use(getContext() as common.UIAbilityContext);

  aboutToAppear(): void { this.sync(); }
  aboutToDisappear(): void { this.hub.stopScan(); }

  private sync(): void {
    const view = this.hub.view;
    if (view.connected !== this.data.connected || !view.checked) this.limit = 12;
    this.more = view.recordings.length > this.limit;
    // Only expose the visible rows to ArkUI. The driver owns the complete directory.
    const next = new RecorderState();
    next.connected = view.connected;
    next.remembered = view.remembered.slice();
    next.nearby = view.nearby.slice();
    next.recordings = view.recordings.slice(0, this.limit);
    next.checked = view.checked;
    next.info = view.info;
    next.action = view.action;
    next.liveState = view.liveState;
    next.name = view.name;
    next.error = view.error;
    next.bytes = view.bytes;
    next.total = view.total;
    next.readOnly = view.readOnly;
    this.data = next;
    this.message = cardStatus(view);
  }

  private pair(peer: RecorderPeer): void {
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_card_alert'), [peer.name]),
      message: peer.kind === TAG ? UiLanguage.text($r('app.string.ui_card_pair_tip')) : UiLanguage.text($r('app.string.ui_card_other_tip')),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_card_connect'), action: () => { this.hub.pair(peer); } }
    });
  }

  private forget(row: SavedRecorder): void {
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_card_forget_title'), [row.name]),
      message: row.kind === TAG ? UiLanguage.text($r('app.string.ui_card_unpair_tip')) : UiLanguage.text($r('app.string.ui_card_forget_tip')),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_card_forget'), fontColor: AppColors.danger, action: () => { this.hub.forget(row.id); } }
    });
  }

  private duringInput(warning: Resource, run: () => void): void {
    if (!this.hub.usingInput()) {
      run();
      return;
    }
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_lc_pause')), message: UiLanguage.text(warning),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_continue'), action: run }
    });
  }

  private ask(row: SavedRecorder, auto: boolean, picked?: RecordingChoice): void {
    if (auto && row.auto) {
      this.hub.automatic(row.id, '');
      return;
    }
    const source = AsrRouter.current();
    if (!source || !AsrRouter.ready(getContext(this), source)) {
      promptAction.showToast({ message: $r('app.string.ui_cr_err_service') });
      return;
    }
    let message = UiLanguage.text(auto ? $r('app.string.ui_card_auto_offer') : $r('app.string.ui_card_offer'), [AsrRouter.label(source)]);
    if (!auto && this.hub.usingInput()) message += '\n\n' + UiLanguage.text($r('app.string.ui_lc_switch'));
    if (AsrRouter.isCloud(source)) message += '\n\n' + UiLanguage.text($r('app.string.ui_card_cloud'));
    if (row.kind === TAG) message += '\n\n' + UiLanguage.text($r('app.string.ui_card_tag_warn'));
    AlertDialog.show({
      title: auto ? UiLanguage.text($r('app.string.ui_card_auto')) : picked ? picked.audio.name : UiLanguage.text($r('app.string.ui_card_sync')),
      message: message,
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: {
        value: auto ? $r('app.string.ui_oc_select') : picked?.done ? $r('app.string.ui_card_reack') : $r('app.string.ui_card_copy'),
        action: () => {
          if (auto) this.hub.automatic(row.id, source);
          else if (row.id === this.hub.view.connected) this.hub.sync(source, picked?.audio);
        }
      }
    });
  }

  @Builder
  action(title: Resource, tap: () => void, danger: boolean = false) {
    Text(title).fontSize(14).fontWeight(500).fontColor(danger ? AppColors.danger : AppColors.primary)
      .constraintSize({ minHeight: 42 }).padding({ left: 3, right: 3 })
      .onClick(() => tap())
  }

  @Builder
  progressRow() {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(this.message).fontSize(13).fontColor(this.data.error ? AppColors.danger : AppColors.sub)
        if (this.data.action === 'sync' && this.data.name) {
          Text(this.data.name).fontSize(12).fontColor(AppColors.sub).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.data.bytes >= 0 && this.data.total > 0) {
            Progress({ value: Math.min(100, this.data.bytes * 100 / this.data.total), total: 100,
              type: ProgressType.Linear }).width('100%').color(AppColors.primary)
            Text(cardSize(this.data.bytes) + ' / ' + cardSize(this.data.total)).fontSize(12).fontColor(AppColors.sub)
          }
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (['scan', 'connect', 'pair', 'sync', 'auto'].includes(this.data.action)) {
        this.action(this.data.action === 'scan' ? $r('app.string.ui_card_stop') : $r('app.string.ui_cancel'), () => this.hub.cancel())
      }
    }.width('100%')
  }

  @Builder
  fileRow(row: SavedRecorder, item: RecordingChoice) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(item.audio.name).fontSize(14).fontColor(AppColors.text).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(cardDescription(item.audio)).fontSize(12).fontColor(AppColors.sub).lineHeight(17)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (item.done && row.kind !== TAG) {
        Text($r('app.string.ui_card_done')).fontSize(13).fontColor(AppColors.sub)
      } else {
        this.action(item.done ? $r('app.string.ui_card_reack') : $r('app.string.ui_card_copy'), () => this.ask(row, false, item))
      }
    }.width('100%').constraintSize({ minHeight: 50 })
  }

  @Builder
  saved(row: SavedRecorder) {
    Divider().color(AppColors.line)
    Row({ space: 8 }) {
      Column({ space: 4 }) {
        Text(row.name).fontSize(15).fontWeight(500).fontColor(AppColors.text)
        Text(this.data.connected === row.id ? cardSummary(this.data.info) : UiLanguage.text($r('app.string.ui_in_offline')))
          .fontSize(12).fontColor(this.data.connected === row.id ? AppColors.primary : AppColors.sub).lineHeight(18)
        if (row.lastSync > 0) {
          Text(UiLanguage.text($r('app.string.ui_card_last'), [cardDate(row.lastSync)])).fontSize(12).fontColor(AppColors.sub)
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (!this.data.action && !this.data.readOnly) {
        if (this.data.connected === row.id) {
          this.action($r('app.string.ui_card_disconnect'), () => this.duringInput($r('app.string.ui_lc_warn'), () => { this.hub.disconnect(); }))
        } else {
          this.action($r('app.string.ui_card_connect'), () => this.duringInput($r('app.string.ui_lc_warn'), () => { this.hub.connect(row.id); }))
        }
      }
    }.width('100%')
    if (!this.data.action && !this.data.readOnly) {
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text($r('app.string.ui_card_auto')).fontSize(14).fontColor(AppColors.text)
          if (row.auto) {
            Text(!this.hub.authorized(row) ? UiLanguage.text($r('app.string.ui_card_resume')) :
              UiLanguage.text($r('app.string.ui_card_auto_detail'), [AsrRouter.label(row.autoSource ?? '')]))
              .fontSize(12).fontColor(AppColors.sub).lineHeight(17)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: row.auto })
          .selectedColor(AppColors.primary).hitTestBehavior(HitTestMode.None)
      }.width('100%').constraintSize({ minHeight: 44 }).accessibilityGroup(true)
        .accessibilitySelected(row.auto).onClick(() => this.ask(row, true))
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween }) {
        if (this.data.connected === row.id) {
          this.action($r('app.string.ui_card_sync'), () => this.ask(row, false))
          this.action($r('app.string.ui_imp_pick'), () => this.duringInput($r('app.string.ui_lc_switch'), () => { this.hub.list(); }))
          this.action($r('app.string.ui_card_refresh'), () => this.duringInput($r('app.string.ui_lc_refresh'), () => { this.hub.refresh(); }))
        }
        if (row.kind !== TAG || this.data.connected === row.id) {
          this.action($r('app.string.ui_card_forget'), () => this.forget(row), true)
        }
      }.width('100%')
      if (this.data.connected === row.id && this.data.checked) {
        if (!this.data.recordings.length) {
          Text($r('app.string.ui_card_empty_list')).fontSize(13).fontColor(AppColors.sub).width('100%')
        } else {
          if (row.kind === TAG) {
            Text($r('app.string.ui_card_tag_warn')).fontSize(12).fontColor(AppColors.sub).width('100%').lineHeight(18)
          }
          ForEach(this.data.recordings, (item: RecordingChoice) => {
            this.fileRow(row, item)
          }, (item: RecordingChoice) => row.id + '/' + item.audio.name + '/' + item.audio.revision + '/' + item.done)
          if (this.more) {
            this.action($r('app.string.ui_imp_more'), () => { this.limit += 24; this.sync(); })
          }
        }
      }
    }
  }

  private visiblePeers(): RecorderPeer[] {
    return this.data.nearby.filter((p: RecorderPeer) => !this.hidden.includes(p.kind));
  }

  private enabledCount(): number {
    return this.families.filter((kind: string) => !this.hidden.includes(kind)).length;
  }

  @Builder
  supported() {
    Row() {
      Text(UiLanguage.text($r('app.string.ui_dev_supported'), [String(this.enabledCount())]))
        .fontSize(14).fontColor(AppColors.primary)
      Text(this.expanded ? '⌄' : '›').fontSize(17).fontColor(AppColors.primary).margin({ left: 6 })
    }.width('100%').height(40).onClick(() => { this.expanded = !this.expanded; })
    if (this.expanded) {
      Column({ space: 6 }) {
        Text($r('app.string.ui_dev_filter')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
        ForEach(this.families, (kind: string) => {
          Row() {
            Text(kind === BEAN ? 'D3200' : kind === SONI ? 'SoniCloud QS668 / CB08' : 'DayoTag')
              .fontSize(15).fontColor(AppColors.text).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: !this.hidden.includes(kind) }).selectedColor(AppColors.primary)
              .onChange((on: boolean) => {
                if (on !== this.hidden.includes(kind)) return;
                this.hidden = on ? this.hidden.filter((k: string) => k !== kind) : this.hidden.concat([kind]);
                Settings.saveHiddenRecorderKinds(getContext() as common.UIAbilityContext, this.hidden);
              })
          }.width('100%').height(44)
        }, (kind: string) => kind)
      }.width('100%').backgroundColor(AppColors.card).padding(16).borderRadius(20)
    }
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text($r('app.string.ui_dev_equipment')).fontSize(13).fontWeight(500).fontColor(AppColors.sub).layoutWeight(1)
        if (Access.canUse(Feature.Recorder) && !this.data.action && !this.data.readOnly) {
          this.action($r('app.string.ui_search'), () => {
            if (this.enabledCount() === 0) this.expanded = true;
            else this.hub.scan(this.hidden);
          })
        }
      }.width('100%')
      SectionCard({ stacked: true }) {
        if (!this.message && !this.data.action && !this.data.readOnly && !this.data.remembered.length && !this.visiblePeers().length) {
          Text(this.enabledCount() ? $r('app.string.ui_dev_find_here') : $r('app.string.ui_dev_none')).fontSize(14).fontColor(AppColors.sub).lineHeight(21).width('100%')
        }
        if (this.message) {
          this.progressRow()
        }
        ForEach(this.data.remembered, (row: SavedRecorder) => {
          this.saved(row)
        }, (row: SavedRecorder) => row.id + '/' + row.auto + '/' + row.lastSync)
        if (!this.data.action && !this.data.readOnly) {
          if (this.visiblePeers().length) {
            Text($r('app.string.ui_card_choose')).fontSize(13).fontColor(AppColors.sub).width('100%')
            ForEach(this.visiblePeers(), (peer: RecorderPeer) => {
              Row({ space: 10 }) {
                Text(peer.name).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
                Text(peer.rssi + ' dBm').fontSize(12).fontColor(AppColors.sub)
                this.action($r('app.string.ui_card_connect'), () => this.pair(peer))
              }.width('100%')
            }, (peer: RecorderPeer) => peer.handle + '/' + peer.rssi + '/' + peer.name)
          }
        }
      }
      if (!this.data.action && !this.data.readOnly) {
        Text($r('app.string.ui_dev_after')).fontSize(13).fontColor(AppColors.sub).lineHeight(19).width('100%')
        this.supported()
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
