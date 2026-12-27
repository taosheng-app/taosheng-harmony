import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { ConnectionAction, PairedInfo } from './PairedInfo';
import { AppColors, AppMetrics } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentLink } from '../../core/link/AgentLink';
import { LinkState, emptyLinkState } from '../../core/link/LinkState';
import { QuickLink, LinkGlyph, canQuickOpen, quickHint } from './QuickLink';
import { MINUTE_MS } from '../../core/link/LinkRules';

@Component
export struct LinkEntry {
  onOpen?: () => void;
  @StorageProp('agentLinkRefresh') @Watch('sync') seq: number = 0;
  @State view: LinkState = emptyLinkState();

  aboutToAppear(): void {
    try {
      AgentLink.get(getContext(this) as common.UIAbilityContext);
      this.sync();
    } catch (_) {}
  }

  private sync(): void {
    try {
      const state = AgentLink.current()?.state() ?? emptyLinkState();
      if (!!state.opening !== !!this.view.opening || state.access !== this.view.access) this.error = '';
      this.view = state;
    }
    catch (_) { this.view = emptyLinkState(); }
  }

  private status(): string {
    if (!this.view.active) return '';
    if (this.view.access === 'expired' && this.view.agents.length) return UiLanguage.text($r('app.string.ui_imp_folder_paused'));
    if (this.view.access === 'expired' || this.view.access === 'none') return UiLanguage.text($r('app.string.ui_of_member'));
    if (this.view.request) return UiLanguage.text($r('app.string.ui_al_short_update'), [this.view.request.name || UiLanguage.text($r('app.string.ui_al_agent'))]);
    if (this.view.pending) return UiLanguage.text($r('app.string.ui_al_await'));
    if (this.view.opening) return UiLanguage.text($r('app.string.ui_al_text_open'), [String(Math.ceil(this.view.remaining / MINUTE_MS))]);
    if (this.view.agents.length) return UiLanguage.text($r('app.string.ui_al_connected'), [String(this.view.agents.length)]);
    return this.view.access === 'unknown' ? '' : UiLanguage.text($r('app.string.ui_in_offline'));
  }

  private alert(): boolean {
    return !!this.view.request || (this.view.access === 'expired' && this.view.agents.length > 0);
  }

  @State busy: boolean = false;
  @State error: string = '';

  private open(): void {
    if (this.onOpen) this.onOpen();
    else router.pushUrl({ url: 'pages/AgentLinkPage', params: { source: 'account' } });
  }

  build() {
    Row({ space: canQuickOpen(this.view) ? 10 : 12 }) {
      LinkGlyph({ active: !!this.view.opening })
      if (canQuickOpen(this.view)) {
        PairedInfo({ agent: true, remaining: this.view.remaining, busy: this.busy, hint: this.error || quickHint(this.view),
          warning: !!this.error })
        QuickLink({ view: this.view, busy: $busy, error: $error })
      } else {
        Column({ space: 4 }) {
          Row({ space: 8 }) {
            Text($r('app.string.ui_al_title')).fontSize(16).lineHeight(22).fontWeight(600).fontColor(AppColors.text).maxLines(1)
            if (this.view.active && this.view.access === 'member' && !this.view.pending && !this.view.agents.length) {
              ConnectionAction({ paired: false, action: () => this.open() })
            } else if (this.status()) {
              Text(this.status()).fontSize(12).lineHeight(16).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontColor(this.alert() ? AppColors.amber : (this.view.opening ? AppColors.primary : AppColors.faint))
                .padding({ left: 9, right: 9, top: 3, bottom: 3 })
                .backgroundColor(this.alert() ? AppColors.amberSoft : (this.view.opening ? AppColors.primarySoft : Color.Transparent))
                .borderRadius(30).flexShrink(1)
            }
          }.width('100%').justifyContent(FlexAlign.SpaceBetween)
          Text(this.error || quickHint(this.view)).fontSize(13).lineHeight(18)
            .fontColor(this.error ? AppColors.danger : AppColors.sub).width('100%')
        }.layoutWeight(1)
        Text('›').fontSize(16).fontColor(AppColors.faint)
      }
    }.width('100%').backgroundColor(AppColors.card).borderRadius(AppMetrics.cardRadius)
      .justifyContent(FlexAlign.Start)
      .padding(canQuickOpen(this.view) ? { left: 16, right: 16, top: 12, bottom: 12 } : { left: 18, right: 18, top: 16, bottom: 16 })
      .onClick(() => this.open())
  }
}
