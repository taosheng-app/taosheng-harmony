import { BackupLocation } from '../../core/backup/BackupLocation';
import { ScreenArchive } from '../../core/screentime/ScreenArchive';
import { common } from '@kit.AbilityKit';
import { AppColors, AppHeader, AppMetrics, SectionCard } from '../AppUi';
import { ChannelForm } from './ChannelForm';
import { channelTint, channelProblem, kindName, summary } from './ChannelLabels';
import { DeliveryRow } from './DeliveryRow';
import { ChannelPlanEditor } from './ChannelPlanEditor';
import { FolderWatch } from '../../core/imports/FolderWatch';
import { CHANNEL_KINDS, ChannelPlan, defaults, PushChannel } from '../../core/push/ChannelRules';
import { isDocument } from '../../core/push/ChannelDiff';
import { ChannelRunner, historyDays, Preview, SendReport } from '../../core/push/ChannelRunner';
import { ChannelStore, newChannel } from '../../core/push/ChannelStore';
import { isoDay } from '../../core/push/PushSchedule';
import { Receipt, recent } from '../../core/push/Receipts';
import { enabledTopics } from '../../core/push/Subscription';
import { UiLanguage } from '../../i18n/UiLanguage';
import { PushFolder } from '../../platform/PushFolder';
import { RecordingFolders } from '../../platform/RecordingFolders';

export class ChannelNavigation {
  back?: () => void;
}

@Component
export struct ChannelEditor {
  nav: ChannelNavigation = new ChannelNavigation();
  initialKind: string = '';
  initialId: string = '';
  embedded: boolean = false;
  close: () => void = () => {};
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private hasScreenHistory: boolean = ScreenArchive.available(this.ctx.filesDir);
  private store: ChannelStore = new ChannelStore(this.ctx);
  private scroller: Scroller = new Scroller();
  private gone: boolean = false;
  private choices: number[] = [7, 30, 90, 365, 0];
  private temporaryUri: string = '';
  private baseline: string = '';

  /** 表单装载或切换通道时，系统控件也可能触发 onChange。只对真实改动询问。 */
  private hasEdits(): boolean {
    if (!this.dirty) return false;
    return this.cleared.length > 0 || Object.keys(this.edits).some((key: string): boolean => !!this.edits[key]) ||
      JSON.stringify(this.row) !== this.baseline;
  }
  @State row: PushChannel = newChannel('Webhook', '');
  @State edits: Record<string, string> = {};
  @State cleared: string[] = [];
  @State dirty: boolean = false;
  @State blocked: boolean = false;
  @State status: string = '';
  @State failed: boolean = false;
  @State job: string = '';
  @State view: string = '';
  @State day: string = isoDay(Date.now());
  @State samples: Preview[] = [];
  @State history: Receipt[] = [];
  @State limit: number = 7;

  aboutToAppear(): void {
    this.gone = false;
    try {
      this.nav.back = (): void => this.back();
      if (this.initialId) {
        const result = this.store.list().find(ch => ch.id === this.initialId);
        if (!result) throw new Error('changed');
        this.row = result;
        this.loadHistory();
      } else {
        const kind = this.initialKind;
        if (!CHANNEL_KINDS.includes(kind)) throw new Error('fields');
        this.row = newChannel(kind, kindName(kind));
        this.row.enabled = false;
      }
      this.baseline = JSON.stringify(this.row);
    } catch (_) {
      this.blocked = true;
      this.note(UiLanguage.text($r('app.string.ui_ch_readonly')), true);
    }
  }

  aboutToDisappear(): void {
    this.gone = true;
    this.nav.back = undefined;
    this.release(this.temporaryUri);
    this.edits = {};
    this.samples = [];
  }

  private back(): void {
    if (this.view !== '') {
      this.samples = [];
      this.view = '';
      this.top();
    } else if (this.hasEdits()) {
      this.confirm(UiLanguage.text($r('app.string.ui_ch_unsaved')), '', $r('app.string.ui_ok'), () => { this.close(); });
    } else {
      this.close();
    }
  }

  private confirm(title: string, message: string, button: Resource, yes: () => void): void {
    AlertDialog.show({
      title: title, message: message,
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: button, action: yes }
    });
  }

  private top(): void {
    setTimeout(() => { if (!this.gone) this.scroller.scrollEdge(Edge.Top); }, 25);
  }

  private note(message: string, error: boolean = false): void {
    if (this.gone) return;
    this.status = message;
    this.failed = error;
    this.top();
  }

  private loadHistory(): void {
    try {
      this.history = recent(this.ctx, this.row.id);
    } catch (_) {
      this.note(UiLanguage.text($r('app.string.ui_ch_state')), true);
    }
  }

  private backend(value: string): void {
    if (this.row.values['backend'] === value) return;
    const old = this.row;
    const next = JSON.parse(JSON.stringify(old)) as PushChannel;
    next.values = defaults(old.kind, value);
    next.values['folder'] = old.values['folder'];
    next.saved = [];
    this.cleared = Array.from(new Set(this.cleared.concat(old.saved)));
    this.edits = {};
    this.row = next;
    this.dirty = true;
  }

  private async release(uri: string): Promise<void> {
    if (!uri) return;
    try {
      if (BackupLocation.current(this.ctx) !== uri && !this.store.usesFolder(uri) && !FolderWatch.all(this.ctx).some(f => f.uri === uri)) await PushFolder.revoke(uri);
    } catch (_) {}
  }

  private async chooseFolder(): Promise<void> {
    if (this.job) return;
    this.job = 'folder';
    let uri = '';
    try {
      uri = await RecordingFolders.pick(this.ctx);
      if (!uri || this.gone) return;
      if (BackupLocation.current(this.ctx) === uri || FolderWatch.all(this.ctx).some(f => f.uri === uri)) {
        this.note(UiLanguage.text($r('app.string.ui_ch_folder_used')), true);
        return;
      }
      await PushFolder.persist(uri);
      if (this.gone) {
        await this.release(uri);
        return;
      }
      const old = this.temporaryUri;
      this.temporaryUri = uri;
      const next = JSON.parse(JSON.stringify(this.row)) as PushChannel;
      next.values['treeUri'] = uri;
      this.row = next;
      this.dirty = true;
      this.status = '';
      if (old !== uri) await this.release(old);
    } catch (_) {
      await this.release(uri);
      this.note(channelProblem('authority'), true);
    } finally {
      if (!this.gone) this.job = '';
    }
  }

  private save(): void {
    if (this.job || this.blocked || this.gone) return;
    try {
      if (!enabledTopics(this.row.plan, this.hasScreenHistory).length && this.row.enabled) throw new Error('subscription');
      this.store.prepare(this.row, this.edits, this.cleared);
      if (this.row.enabled && (this.dirty || !this.row.revision)) {
        this.confirm(UiLanguage.text($r('app.string.ui_ch_ask_on'), [this.row.name]),
          summary(this.row, this.hasScreenHistory) + '\n\n' + UiLanguage.text($r('app.string.ui_ch_ask_detail')),
          $r('app.string.ui_save'), () => { this.apply(); });
      } else {
        this.apply();
      }
    } catch (e) {
      this.note(channelProblem((e as Error).message, this.row.kind), true);
    }
  }

  private apply(): void {
    if (this.gone) return;
    try {
      const old = this.store.list().find(ch => ch.id === this.row.id);
      const uri = old?.values['treeUri'] ?? '';
      this.row = this.store.save(this.row, this.edits, this.cleared);
      this.baseline = JSON.stringify(this.row);
      this.temporaryUri = '';
      this.edits = {};
      this.cleared = [];
      this.dirty = false;
      this.view = '';
      this.samples = [];
      this.release(uri);
      AppStorage.setOrCreate<number>('channelHistoryAt', Date.now());
      this.note(UiLanguage.text(this.row.enabled ? $r('app.string.ui_ch_saved') : $r('app.string.ui_ch_saved_off')));
    } catch (e) {
      this.note(channelProblem((e as Error).message, this.row.kind), true);
    }
  }

  private remove(): void {
    if (this.job || ChannelRunner.busy(this.row.id)) {
      this.note(channelProblem('busy'), true);
      return;
    }
    this.confirm(UiLanguage.text($r('app.string.ui_ch_remove')), UiLanguage.text($r('app.string.ui_ch_remove_more')),
      $r('app.string.ui_delete'), () => {
        try {
          if (ChannelRunner.busy(this.row.id)) throw new Error('busy');
          const old = this.store.list().find(ch => ch.id === this.row.id);
          this.store.remove(this.row.id);
          AppStorage.setOrCreate<number>('channelHistoryAt', Date.now());
          this.release(old?.values['treeUri'] ?? '');
          this.close();
        } catch (e) {
          this.note(channelProblem((e as Error).message), true);
        }
      });
  }

  private pause(): void {
    try {
      this.store.toggle(this.row.id, false);
      const changed = this.store.list().find(ch => ch.id === this.row.id);
      if (changed) this.row = changed;
      this.note(UiLanguage.text($r('app.string.ui_ch_paused')));
      AppStorage.setOrCreate<number>('channelHistoryAt', Date.now());
    } catch (_) { this.note(channelProblem('changed'), true); }
  }

  private pickDay(): void {
    if (this.job) return;
    const limit = this.row.plan.sub.rangeDays;
    DatePickerDialog.show({
      start: limit ? new Date(isoDay(Date.now(), 1 - limit) + 'T00:00:00') : new Date(1970, 0, 1),
      end: new Date(), selected: new Date(this.day + 'T12:00:00'),
      onAccept: (v: DatePickerResult) => {
        if (v.year === undefined || v.month === undefined || v.day === undefined) return;
        this.day = isoDay(new Date(v.year, v.month, v.day).getTime());
        this.preview();
      }
    });
  }

  private async preview(): Promise<void> {
    if (this.job) return;
    this.job = 'preview';
    this.status = '';
    this.samples = [];
    try {
      const result = await ChannelRunner.preview(this.ctx, this.row, this.day);
      if (!this.gone) {
        this.samples = result;
        this.view = 'preview';
        this.top();
      }
    } catch (e) {
      this.note(channelProblem((e as Error).message), true);
    } finally {
      if (!this.gone) this.job = '';
    }
  }

  private send(mode: string): void {
    if (this.job || this.dirty || !this.row.revision || (!this.row.enabled && mode !== 'test')) {
      this.note(UiLanguage.text($r('app.string.ui_ch_blocked')), true);
      return;
    }
    if (mode === 'test') {
      this.execute(mode);
    } else if (mode === 'history') {
      try {
        const days = historyDays(this.ctx, this.row, this.limit, Date.now());
        if (!days.length) {
          this.note(UiLanguage.text($r('app.string.ui_ch_preview_empty')));
          return;
        }
        this.confirm(UiLanguage.text($r('app.string.ui_ch_backfill_ask'), [this.row.name, String(days.length)]),
          summary(this.row, this.hasScreenHistory) + '\n\n' + UiLanguage.text($r('app.string.ui_ch_backfill_hint')),
          $r('app.string.ui_ch_backfill'), () => { this.execute(mode); });
      } catch (_) { this.note(channelProblem('fields'), true); }
    } else {
      this.confirm(UiLanguage.text($r('app.string.ui_ch_send_q'), [this.row.name]),
        this.day + '\n' + summary(this.row, this.hasScreenHistory) + '\n\n' + UiLanguage.text($r('app.string.ui_ch_send_hint')),
        $r('app.string.ui_ch_send'), () => { this.execute(mode); });
    }
  }

  private async execute(mode: string): Promise<void> {
    if (this.gone || this.job || this.dirty) return;
    this.job = mode;
    this.note(UiLanguage.text($r('app.string.ui_ch_sending')));
    try {
      let result: SendReport;
      if (mode === 'test') result = await ChannelRunner.test(this.ctx, this.row);
      else if (mode === 'history') result = await ChannelRunner.backfill(this.ctx, this.row, this.limit);
      else result = await ChannelRunner.manual(this.ctx, this.row, this.day);
      if (this.gone) return;
      if (!this.row.enabled && mode !== 'test') {
        this.note(UiLanguage.text($r('app.string.ui_ch_paused')));
      } else if (result.error) {
        this.note(UiLanguage.text($r('app.string.ui_ch_attempt'), [String(result.completed), String(result.failures)]) +
          '\n' + channelProblem(result.error), true);
      } else {
        this.note(result.completed ? UiLanguage.text($r('app.string.ui_ch_sent'), [String(result.completed)]) :
          UiLanguage.text($r('app.string.ui_ch_preview_empty')));
      }
      this.loadHistory();
    } catch (e) {
      this.note(channelProblem((e as Error).message), true);
    } finally {
      if (!this.gone) this.job = '';
    }
  }

  @Builder
  presentation() {
    SectionCard({ title: $r('app.string.ui_ch_preview'), hint: $r('app.string.ui_ch_preview_hint'), stacked: true }) {
      Row({ space: 8 }) {
        Text($r('app.string.ui_ch_preview_day')).layoutWeight(1).fontSize(15).fontColor(AppColors.text)
        Button(this.day).height(34).fontSize(14).backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
          .onClick(() => { this.pickDay(); })
      }.width('100%')
      if (!this.samples.length) {
        Text($r('app.string.ui_ch_preview_empty')).fontSize(14).fontColor(AppColors.sub).width('100%')
      } else if (this.dirty || !this.row.enabled || !this.row.revision) {
        Text($r('app.string.ui_ch_blocked')).fontSize(13).fontColor(AppColors.sub).width('100%')
      } else {
        Button($r('app.string.ui_ch_send')).width('100%').fontSize(15).height(44).backgroundColor(AppColors.action)
          .fontColor(AppColors.onAction).onClick(() => { this.send('manual'); })
      }
    }
    ForEach(this.samples, (item: Preview) => {
      SectionCard({ title: item.title }) {
        if (item.topic === 'audio') {
          Text(UiLanguage.text($r('app.string.ui_ch_audio_amount'),
            [String(item.count), (item.bytes / 1048576).toFixed(1)])).fontColor(AppColors.sub).fontSize(14).width('100%')
        } else {
          Text(item.content).fontSize(14).lineHeight(22).fontColor(AppColors.text).width('100%').privacySensitive(true)
        }
      }
    }, (item: Preview) => this.day + ':' + item.topic)
  }

  @Builder
  past() {
    SectionCard({ title: $r('app.string.ui_ch_backfill'), hint: $r('app.string.ui_ch_backfill_hint'), stacked: true }) {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.choices, (days: number) => {
          Button(days ? UiLanguage.text($r('app.string.ui_store_day_count'), [String(days)]) :
            UiLanguage.text($r('app.string.ui_all'))).fontSize(13).height(32)
            .backgroundColor(this.limit === days ? AppColors.primary : AppColors.cardSoft)
            .fontColor(this.limit === days ? AppColors.onAccent : AppColors.sub)
            .margin({ right: 6, bottom: 6 }).onClick(() => { this.limit = days; })
        }, (days: number) => String(days))
      }.width('100%')
      Button($r('app.string.ui_ch_backfill')).width('100%').height(40).fontSize(14)
        .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).onClick(() => { this.send('history'); })
    }
  }

  private switchTo(kind: string): void {
    if (this.row.revision || this.job || this.row.kind === kind || !CHANNEL_KINDS.includes(kind)) return;
    const change = (): void => {
      const prior = this.temporaryUri;
      this.temporaryUri = '';
      this.edits = {};
      this.cleared = [];
      this.samples = [];
      this.status = '';
      this.dirty = false;
      this.row = newChannel(kind, kindName(kind));
      this.row.enabled = false;
      this.baseline = JSON.stringify(this.row);
      this.release(prior);
    };
    if (this.hasEdits()) this.confirm(UiLanguage.text($r('app.string.ui_ch_unsaved')), UiLanguage.text($r('app.string.ui_ps_cover')), $r('app.string.ui_ok'), change);
    else change();
  }

  @Builder
  kinds(title: Resource, start: number, end: number) {
    Column({ space: 10 }) {
      Text(title).fontSize(12).lineHeight(18).fontWeight(500).fontColor(AppColors.sub).width('100%')
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        ForEach(CHANNEL_KINDS.slice(start, end), (kind: string) => {
          Column() {
            Column({ space: 6 }) {
              Text(kindName(kind).substring(0, 1)).fontSize(14).fontWeight(600).fontColor(Color.White)
                .width(30).height(30).textAlign(TextAlign.Center).borderRadius(15)
                .backgroundColor(channelTint(kind, this.row.kind === kind ? 'FF' : 'D9'))
              Text(kindName(kind)).fontSize(12).minFontSize(10).maxFontSize(12).fontWeight(500)
                .fontColor(this.row.kind === kind ? AppColors.text : AppColors.sub).maxLines(1)
            }.width('100%').height(76).justifyContent(FlexAlign.Center).borderRadius(14)
              .backgroundColor(this.row.kind === kind ? channelTint(kind, '24') : AppColors.fill)
              .border({ width: 1.5, color: this.row.kind === kind ? channelTint(kind) : Color.Transparent })
              .accessibilitySelected(this.row.kind === kind).accessibilityGroup(true).accessibilityText(kindName(kind)).onClick(() => this.switchTo(kind))
          }.width('33.33%').padding({ left: 3, right: 3, bottom: 8 })
        }, (kind: string) => kind)
      }.width('100%')
    }.width('100%')
  }

  @Builder
  editor() {
    if (!this.row.revision) {
      this.kinds($r('app.string.ui_ps_messages'), 0, 6)
      this.kinds($r('app.string.ui_ps_stores'), 6, 11)
      this.kinds($r('app.string.ui_store_custom'), 11, 12)
    }
    ChannelForm({ row: $row, edits: $edits, cleared: $cleared, dirty: $dirty,
      choose: () => { this.chooseFolder(); }, backend: (v: string) => { this.backend(v); } })
    SectionCard() {
      if (this.row.revision && !this.dirty) {
        Text($r('app.string.ui_ch_no_private')).fontSize(13).fontColor(AppColors.sub).width('100%')
        Button($r('app.string.ui_ch_connect')).width('100%').height(40).fontSize(14)
          .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).onClick(() => { this.send('test'); })
      }
      Button($r('app.string.ui_ch_preview')).width('100%').height(40).fontSize(14)
        .fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft).onClick(() => { this.preview(); })
    }
    ChannelPlanEditor({ hasScreenHistory: this.hasScreenHistory, plan: this.row.plan, kind: this.row.kind, changed: (value: ChannelPlan) => {
      this.row.plan = value;
      this.day = isoDay(Date.now());
      this.dirty = true;
    } })
    Button($r('app.string.ui_ch_save')).width('100%').height(46).fontSize(16)
      .fontColor(AppColors.onAction).backgroundColor(AppColors.action).onClick(() => { this.save(); })
    if (this.row.revision && this.row.enabled && isDocument(this.row.kind) && !this.dirty) {
      this.past()
    }
    if (this.row.revision) {
      SectionCard({ title: $r('app.string.ui_ch_history') }) {
        if (!this.history.length) {
          Text($r('app.string.ui_ch_empty')).fontSize(13).fontColor(AppColors.sub).width('100%')
        }
        ForEach(this.history.slice(0, 10), (item: Receipt) => {
          DeliveryRow({ item: item })
        }, (item: Receipt, i: number) => item.topic + item.at + ':' + i)
        if (this.history.length > 10) {
          Text($r('app.string.ui_imp_more')).fontSize(14).fontColor(AppColors.primary).width('100%')
            .onClick(() => { this.view = 'history'; this.top(); })
        }
      }
      Text($r('app.string.ui_delete')).fontSize(14).fontColor(AppColors.danger).width('100%')
        .padding(12).textAlign(TextAlign.Center).onClick(() => { this.remove(); })
    }
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      if (this.embedded && !this.view && !this.row.revision && !this.blocked) {
        Row() {
          Text($r('app.string.ui_ps_add_title')).fontSize(20).lineHeight(28).fontWeight(600)
            .fontColor(AppColors.text).layoutWeight(1)
          Text($r('app.string.ui_cancel')).fontSize(14).fontColor(AppColors.sub)
            .padding(8).onClick(() => this.back())
          Button($r('app.string.ui_save')).height(32).fontSize(14).backgroundColor(AppColors.primarySoft)
            .fontColor(AppColors.primary).enabled(!this.job).onClick(() => this.save())
        }.width('100%').padding({ left: 3, right: 3, bottom: 8 })
      } else {
        AppHeader({ title: this.view === 'preview' ? UiLanguage.text($r('app.string.ui_ch_preview')) :
        this.view === 'history' ? UiLanguage.text($r('app.string.ui_ch_history')) :
          this.row.revision ? kindName(this.row.kind) : UiLanguage.text($r('app.string.ui_ps_add_title')),
        actionText: this.blocked || this.job || this.view ? '' : UiLanguage.text($r('app.string.ui_save')),
        onBack: () => { this.back(); }, onAction: () => { this.save(); } })
      }
      if (this.job && this.job !== 'test' && this.job !== 'preview' && this.job !== 'folder' && this.row.enabled) {
        Button($r('app.string.ui_pause')).height(36).fontSize(14).backgroundColor(AppColors.card)
          .fontColor(AppColors.primary).onClick(() => { this.pause(); })
      }
      Scroll(this.scroller) {
        Column({ space: AppMetrics.gap }) {
          if (this.status) {
            Text(this.status).fontSize(14).fontColor(this.failed ? AppColors.danger : AppColors.primary)
              .lineHeight(21).width('100%')
          }
          if (!this.blocked) {
            if (this.view === 'preview') {
              this.presentation()
            } else if (this.view === 'history') {
              SectionCard({ title: this.row.name }) {
                ForEach(this.history, (item: Receipt) => {
                  DeliveryRow({ item: item })
                }, (item: Receipt, i: number) => item.topic + item.at + ':' + i)
              }
            } else {
              this.editor()
            }
          }
        }.width('100%').padding({ bottom: 44 }).enabled(!this.job)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }.width('100%').height('100%').padding(this.embedded ? 16 : AppMetrics.pagePadding).backgroundColor(this.embedded ? AppColors.card : AppColors.bg)
  }
}
