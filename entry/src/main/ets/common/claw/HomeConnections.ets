import { common } from '@kit.AbilityKit';
import { AppColors, AppMetrics } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentLink } from '../../core/link/AgentLink';
import { LinkState, emptyLinkState } from '../../core/link/LinkState';
import { QuickLink, LinkGlyph, canQuickOpen, quickHint } from '../link/QuickLink';
import { ClawService } from '../../core/claw/ClawService';
import { elapsed } from '../../core/claw/ClawAccess';
import { clawView, ClawView } from '../../core/claw/ClawSession';
import { WeChatGlyph } from './WeChatCard';

@Component
export struct HomeConnections {
  @Prop @Watch('sync') active: boolean = false;
  @StorageProp('appForeground') @Watch('sync') foreground: boolean = true;
  @StorageProp('officialAccountRefresh') @Watch('sync') wallet: number = 0;
  @StorageProp('wechatRefresh') @Watch('sync') change: number = 0;
  @StorageProp('agentLinkRefresh') @Watch('sync') links: number = 0;
  @State view: ClawView = clawView();
  @State link: LinkState = emptyLinkState();
  @State wechat: boolean = false;
  @State agent: boolean = false;
  @State busy: boolean = false;
  @State error: string = '';
  @State remaining: number = 0;
  private service?: ClawService;
  private timer: number = -1;

  aboutToAppear(): void {
    try { this.service = ClawService.get(getContext(this) as common.UIAbilityContext); } catch (_) {}
    this.sync();
  }

  aboutToDisappear(): void { clearTimeout(this.timer); }

  private sync(): void {
    clearTimeout(this.timer);
    if (!this.active || !this.foreground) return;
    const s = this.service;
    s?.refresh();
    this.view = s?.state() ?? clawView();
    this.wechat = this.view.bound && (!!this.view.latest || !!s?.allowed());
    this.remaining = this.view.latest ? Math.max(0, this.view.until - elapsed()) : 0;
    try {
      const state = AgentLink.current()?.state() ?? emptyLinkState();
      if (!!state.opening !== !!this.link.opening || state.access !== this.link.access) this.error = '';
      this.link = state;
      this.agent = canQuickOpen(state);
    } catch (_) { this.agent = false; }
    if (this.remaining || this.link.remaining) this.timer = setTimeout(() => this.sync(), 10000);
  }

  private hint(): string {
    if (this.view.message) return this.view.message;
    if (this.view.phase === 'checking') return UiLanguage.text($r('app.string.ui_wx_check_hint'));
    if (!this.view.latest) return UiLanguage.text($r('app.string.ui_wx_fast'));
    return this.view.latest === this.view.until ? UiLanguage.text($r('app.string.ui_wx_end_hint')) : UiLanguage.text($r('app.string.ui_wx_renew_hint'));
  }

  @Builder
  info(title: Resource, time: number, busy: boolean, hint: string, warn: boolean) {
    Column({ space: 3 }) {
      Row({ space: 6 }) {
        Text(title).fontSize(16).fontWeight(600).fontColor(AppColors.text)
        Text(busy ? UiLanguage.text($r('app.string.ui_al_opening')) : time > 0 ?
          UiLanguage.text($r('app.string.ui_wx_remaining'), [String(Math.ceil(time / 60000))]) : UiLanguage.text($r('app.string.ui_fb_closed')))
          .fontSize(12).fontColor(time > 0 ? AppColors.primary : AppColors.sub).flexShrink(1)
      }.width('100%')
      Text(hint).fontSize(12).lineHeight(17).width('100%').fontColor(warn ? AppColors.danger : AppColors.sub)
    }.layoutWeight(1)
  }

  build() {
    Column() {
      if (this.wechat || this.agent) {
        Column({ space: 12 }) {
          if (this.wechat) {
            Row({ space: 10 }) {
              WeChatGlyph({ active: this.remaining > 0 })
              this.info($r('app.string.ui_wx_title'), this.remaining, this.view.phase === 'checking', this.hint(), !!this.view.message)
              if (this.view.phase !== 'checking') {
                Toggle({ type: ToggleType.Switch, isOn: this.remaining > 0 }).selectedColor(AppColors.primary)
                  .accessibilityText(this.remaining ? $r('app.string.ui_wx_end_now') : $r('app.string.ui_wx_quick'))
                  .onChange((on: boolean) => {
                    if (on && !this.remaining) this.service?.resume();
                    else if (!on && this.remaining) this.service?.pause();
                  })
              }
            }.width('100%')
          }
          if (this.agent) {
            if (this.wechat) {
              Divider().color(AppColors.line)
            }
            Row({ space: 10 }) {
              LinkGlyph({ active: !!this.link.opening })
              this.info($r('app.string.ui_al_title'), this.link.remaining, this.busy, this.error || quickHint(this.link), !!this.error)
              QuickLink({ view: this.link, busy: $busy, error: $error })
            }.width('100%')
          }
        }.width('100%').padding({ top: 12, bottom: 12, left: 16, right: 16 })
        .backgroundColor(AppColors.card).borderRadius(AppMetrics.cardRadius).margin({ bottom: 12 })
      }
    }.width('100%')
  }
}
