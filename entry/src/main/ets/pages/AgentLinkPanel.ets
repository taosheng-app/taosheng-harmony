import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { AgentCard } from '../common/link/AgentCard';
import { LinkScopeCard } from '../common/link/LinkScopeCard';
import { AgentLink } from '../core/link/AgentLink';
import { AgentView, LinkState, emptyLinkState, linkSizes } from '../core/link/LinkState';
import { LinkDay, LinkShares, LinkRange, MINUTE_MS } from '../core/link/LinkRules';
import { copyPairing, linkError, linkFailure, scopeLabel, question } from '../core/link/LinkText';
import { UiLanguage } from '../i18n/UiLanguage';

@Component
export struct AgentLinkPanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private agent?: AgentLink;
  private active: boolean = false;
  private scroll: Scroller = new Scroller();
  private exampleTimer: number = -1;
  private fromAccount: boolean = false;
  private visible: boolean = false;
  private firstShow: boolean = true;
  @StorageProp('agentLinkRefresh') @Watch('sync') seq: number = 0;
  @StorageProp('appForeground') @Watch('returned') foreground: boolean = true;
  @State view: LinkState = emptyLinkState();
  @State days: LinkDay[] = [];
  @State busy: boolean = false;
  @State copied: boolean = false;
  @State error: string = '';
  @State example: number = 0;

  aboutToAppear(): void {
    this.navigation.show = (): void => this.onRouteShow();
    this.firstShow = !this.navigation.embedded;
    this.navigation.hide = (): void => this.onRouteHide();
    this.active = true;
    this.visible = true;
    const params = this.navigation.embedded ? undefined : router.getParams() as Record<string, string>;
    this.fromAccount = this.navigation.embedded || params?.['source'] === 'account';
    this.run('refresh');
    this.exampleTimer = setInterval(() => {
      if (this.active && this.visible && this.foreground && !this.view.agents.length && !this.view.pending) {
        this.example = (this.example + 1) % 3;
      }
    }, 4800);
  }

  private onRouteShow(): void {
    this.visible = true;
    if (!this.firstShow) this.returned();
    this.firstShow = false;
  }

  private onRouteHide(): void { this.visible = false; }

  aboutToDisappear(): void {
    this.active = false;
    if (this.exampleTimer >= 0) clearInterval(this.exampleTimer);
    this.exampleTimer = -1;
  }

  private returned(): void {
    if (this.active && this.visible && this.foreground) this.run('refresh');
  }

  private sync(): void {
    if (!this.agent || !this.active) return;
    try {
      this.view = this.agent.state();
      if (!this.view.pending) this.copied = false;
    } catch (_) { this.error = UiLanguage.text($r('app.string.ui_al_storage')); }
  }

  private async run(action: string, id: string = '', expected: string = ''): Promise<void> {
    if (this.busy || !this.active) return;
    this.busy = true;
    this.error = '';
    try {
      const agent = AgentLink.get(this.ctx);
      this.agent = agent;
      if (action === 'refresh') {
        await agent.refresh();
        if (!this.days.length && agent.state().active) {
          linkSizes(this.ctx, (): boolean => this.active).then((result: LinkDay[]) => {
            if (this.active) this.days = result;
          }).catch(() => {});
        }
      } else if (action === 'pair') await agent.prepare(expected);
      else if (action === 'open') await agent.open(id, expected);
      else if (action === 'remove') await agent.disconnect(id);
      if (action !== 'refresh' && this.active) this.scroll.scrollEdge(Edge.Top);
    } catch (e) {
      this.error = linkFailure(e as Error, this.view.maxLinks);
    } finally {
      this.busy = false;
      this.sync();
    }
  }

  private stop(): void {
    try {
      this.agent?.close();
      this.error = '';
    } catch (_) { this.error = UiLanguage.text($r('app.string.ui_al_storage')); }
    this.sync();
  }

  private select(shares: LinkShares, range: LinkRange): void {
    try {
      this.agent?.select(shares, range);
      this.error = '';
    } catch (_) { this.error = UiLanguage.text($r('app.string.ui_al_storage')); }
    this.sync();
  }

  private async copy(): Promise<void> {
    if (!this.agent || !this.view.pending || this.busy) return;
    this.error = '';
    try {
      await copyPairing(this.ctx, this.agent);
      if (this.active) this.copied = true;
    } catch (_) { this.error = UiLanguage.text($r('app.string.ui_al_copy_error')); }
  }

  private ask(action: string, id: string = '', name: string = ''): void {
    const removing = action === 'remove';
    if (!this.agent) return;
    this.sync();
    const expected = this.agent.review(id);
    const requested = this.view.selection.requested;
    const title = removing ? UiLanguage.text($r('app.string.ui_card_disconnect')) : (requested.transcript ? UiLanguage.text($r('app.string.ui_al_confirm_words')) : UiLanguage.text($r('app.string.ui_al_review')));
    const text = removing ? UiLanguage.text($r('app.string.ui_al_forget'), [name || UiLanguage.text($r('app.string.ui_al_agent'))]) :
      scopeLabel(this.view.selection) + '\n\n' + UiLanguage.text($r('app.string.ui_al_base')) + '\n' + UiLanguage.text($r('app.string.ui_al_risk')) + '\n\n' +
        (action === 'pair' ? UiLanguage.text($r('app.string.ui_al_confirm_text')) : (name ? name + ' · ' + UiLanguage.text($r('app.string.ui_al_request')) : UiLanguage.text($r('app.string.ui_al_open_all'))));
    AlertDialog.show({
      title: title, message: text,
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: removing ? $r('app.string.ui_card_disconnect') : (action === 'pair' ? $r('app.string.ui_al_confirm') : $r('app.string.ui_al_open')),
        action: () => { if (this.foreground && this.visible) this.run(action, id, expected); } }
    });
  }

  private current(row: AgentView): AgentView {
    return this.view.agents.find((a: AgentView): boolean => a.id === row.id) ?? row;
  }

  private account(): void {
    if (this.fromAccount) this.navigation.close();
    else router.pushUrl({ url: 'pages/OfficialPage' });
  }

  @Builder
  action(label: ResourceStr, tap: () => void) {
    Button(label).width('100%').height(46).fontSize(15).backgroundColor(AppColors.action)
      .fontColor(AppColors.onAction).enabled(!this.busy).onClick(tap)
  }

  @Builder
  note(label: ResourceStr) {
    Text(label).fontColor(AppColors.sub).fontSize(14).lineHeight(21).width('100%')
  }

  @Builder
  intro() {
    SectionCard() {
      Text(this.view.pending ? UiLanguage.text($r('app.string.ui_al_wait')) : question(this.example))
        .fontWeight(600).fontSize(21).lineHeight(30).fontColor(AppColors.text).width('100%').textAlign(TextAlign.Center)
      Text($r('app.string.ui_al_intro')).fontColor(AppColors.sub).fontSize(14).lineHeight(21).width('100%').textAlign(TextAlign.Center)
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center }) {
        ForEach(['Claude', 'ChatGPT', 'Codex', 'WorkBuddy', 'Grok Bot', 'Muse'], (name: string) => {
          Text(name).fontSize(13).fontColor(AppColors.sub).padding({ left: 8, right: 8, top: 5, bottom: 5 })
        })
      }.width('100%')
    }
  }

  @Builder
  waiting() {
    SectionCard({ title: $r('app.string.ui_al_wait') }) {
      this.note(UiLanguage.text($r('app.string.ui_al_pair_note'), [String(Math.ceil(this.view.remaining / MINUTE_MS))]))
      this.note('1. ' + UiLanguage.text($r('app.string.ui_al_step_one')))
      this.note('2. ' + UiLanguage.text($r('app.string.ui_al_step_two')))
      this.note($r('app.string.ui_al_private'))
      if (this.copied) {
        Text($r('app.string.ui_al_copied')).fontSize(14).lineHeight(21).fontColor(AppColors.success).width('100%')
      }
      this.action($r('app.string.ui_al_copy'), () => { this.copy(); })
      Button($r('app.string.ui_cancel')).width('100%').height(42).backgroundColor(AppColors.fill).fontColor(AppColors.text)
        .onClick(() => { this.stop(); })
    }
  }

  @Builder
  channel() {
    SectionCard({ title: $r('app.string.ui_al_delivery') }) {
      if (this.view.opening) {
        Row({ space: 8 }) {
          Circle().width(9).height(9).fill(this.view.online ? AppColors.success : AppColors.amber)
          Text(this.view.online ? $r('app.string.ui_al_connected_live') : $r('app.string.ui_card_wait')).fontSize(16).fontWeight(600).fontColor(AppColors.text)
          Blank()
          Text(UiLanguage.text($r('app.string.ui_al_open_until'), [String(Math.ceil(this.view.remaining / MINUTE_MS))]))
            .fontSize(13).fontColor(AppColors.sub)
        }.width('100%')
        this.note($r('app.string.ui_al_minutes'))
        Button($r('app.string.ui_al_close')).width('100%').height(44).fontSize(15).backgroundColor(AppColors.dangerSoft)
          .fontColor(AppColors.danger).onClick(() => { this.stop(); })
      } else {
        Text($r('app.string.ui_al_closed')).fontSize(17).fontWeight(600).fontColor(AppColors.text).width('100%')
        this.note($r('app.string.ui_al_closed_desc'))
        if (this.view.access === 'member') {
          if (this.view.request) {
            Text(UiLanguage.text($r('app.string.ui_al_update'), [this.view.request.name || UiLanguage.text($r('app.string.ui_al_agent'))]))
              .fontColor(AppColors.primary).fontSize(14).width('100%')
            this.action($r('app.string.ui_al_open_one'), () => {
              if (this.view.request) this.ask('open', this.view.request.id, this.view.request.name || UiLanguage.text($r('app.string.ui_al_agent')));
            })
          }
          this.action(this.view.agents.length === 1 ? $r('app.string.ui_al_open') : $r('app.string.ui_al_open_all'), () => { this.ask('open'); })
        }
      }
    }
  }

  @Builder
  access() {
    SectionCard({ title: $r('app.string.ui_of_title') }) {
      if (this.busy) {
        this.note($r('app.string.ui_al_check'))
      } else if (!this.view.active || this.view.access === 'none' || this.view.access === 'expired') {
        this.note(this.view.access === 'expired' ? $r('app.string.ui_al_expired') : $r('app.string.ui_al_none'))
        this.action($r('app.string.ui_al_auth'), () => { this.account(); })
      } else {
        this.note($r('app.string.ui_al_permission'))
        this.action($r('app.string.ui_try_again'), () => { this.run('refresh'); })
      }
    }
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      SettingsBar({ inset: true, title: UiLanguage.text($r('app.string.ui_al_title')), onBack: () => { this.navigation.close(); }, actionText: UiLanguage.text($r('app.string.ui_refresh')),
        onAction: () => { this.run('refresh'); } })
      Scroll(this.scroll) {
        Column({ space: AppMetrics.gap }) {
          if (this.error || this.view.problem) {
            Text(this.error || linkError(this.view.problem, this.view.maxLinks))
              .width('100%').fontSize(14).lineHeight(21).fontColor(AppColors.danger)
          }
          if (this.view.pending) {
            this.waiting()
          } else if (!this.view.agents.length) {
            this.intro()
          } else {
            this.channel()
          }
          if (!this.view.active || this.view.access !== 'member') {
            this.access()
          }
          if (this.view.agents.length) {
            Text($r('app.string.ui_al_agents')).fontSize(15).fontWeight(600).fontColor(AppColors.text).width('100%').padding({ left: 4 })
            ForEach(this.view.agents, (row: AgentView) => {
              AgentCard({ row: this.current(row), opened: !!this.view.opening && (!this.view.opening.link || this.view.opening.link === row.id),
                canOpen: this.view.access === 'member' && !this.view.pending, busy: this.busy,
                onOpen: () => { this.ask('open', row.id, this.current(row).name || UiLanguage.text($r('app.string.ui_al_agent'))); },
                onRemove: () => { this.ask('remove', row.id, this.current(row).name); } })
            }, (row: AgentView): string => row.id)
          }
          if (this.view.active) {
            LinkScopeCard({ selection: this.view.selection, days: this.days, busy: this.busy,
              onUpdate: (shares: LinkShares, range: LinkRange) => { this.select(shares, range); } })
          }
          if (this.view.access === 'member' && !this.view.pending && !this.view.opening) {
            if (this.view.agents.length < this.view.maxLinks) {
              this.action(this.view.agents.length ? $r('app.string.ui_al_add') : $r('app.string.ui_al_connect'), () => { this.ask('pair'); })
            } else {
              this.note(linkError('link_limit', this.view.maxLinks))
            }
          }
          this.note($r('app.string.ui_al_reason'))
        }.width('100%').padding({ bottom: 44 + this.bottomPad })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 16, right: 16 }).backgroundColor(AppColors.bg)
  }
}
