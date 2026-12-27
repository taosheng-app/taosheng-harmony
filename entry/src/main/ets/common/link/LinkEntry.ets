import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors, AppMetrics } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentLink } from '../../core/link/AgentLink';
import { LinkState, emptyLinkState } from '../../core/link/LinkState';
import { MINUTE_MS } from '../../core/link/LinkRules';

@Component
export struct LinkEntry {
  @StorageProp('agentLinkRefresh') @Watch('sync') seq: number = 0;
  @State view: LinkState = emptyLinkState();

  aboutToAppear(): void {
    try {
      AgentLink.get(getContext(this) as common.UIAbilityContext);
      this.sync();
    } catch (_) {}
  }

  private sync(): void {
    try { this.view = AgentLink.current()?.state() ?? emptyLinkState(); }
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

  @Builder
  glyph() {
    Stack() {
      Row().width(19).height(2.2).rotate({ angle: -38 }).borderRadius(2)
        .backgroundColor(AppColors.primary).opacity(this.view.opening ? 1 : 0.35)
      Circle({ width: 9.2, height: 9.2 }).fill(AppColors.primary).offset({ x: -7.2, y: 5.6 })
      Circle({ width: 9.2, height: 9.2 }).fill(AppColors.card).stroke(AppColors.primary).strokeWidth(2.2)
        .offset({ x: 7.2, y: -5.6 })
    }.width(40).height(40).backgroundColor(AppColors.primarySoft).borderRadius(12)
  }

  build() {
    Row() {
      this.glyph()
      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Text($r('app.string.ui_al_title')).fontSize(16).lineHeight(22).fontWeight(600).fontColor(AppColors.text).maxLines(1)
          if (this.status()) {
            Text(this.status()).fontSize(12).lineHeight(16).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontColor(this.alert() ? AppColors.amber : (this.view.opening ? AppColors.primary : AppColors.faint))
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .backgroundColor(this.alert() ? AppColors.amberSoft : (this.view.opening ? AppColors.primarySoft : Color.Transparent))
              .borderRadius(30).flexShrink(1)
          }
        }.width('100%').justifyContent(FlexAlign.SpaceBetween)
        Text($r('app.string.ui_al_pitch')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
      }.layoutWeight(1).margin({ left: 12, right: 10 })
      Text('›').fontSize(16).fontColor(AppColors.faint)
    }.width('100%').backgroundColor(AppColors.card).borderRadius(AppMetrics.cardRadius)
      .padding({ left: 18, right: 18, top: 16, bottom: 16 })
      .onClick(() => {
        router.pushUrl({ url: 'pages/AgentLinkPage', params: { source: 'account' } });
      })
  }
}
