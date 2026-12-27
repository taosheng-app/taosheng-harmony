import { AppColors } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentLink } from '../../core/link/AgentLink';
import { linkFailure, scopeLabel } from '../../core/link/LinkText';

/** 配对记录与打开通道是两次独立决定。只有点击允许才会打开指定连接。 */
@Component
export struct LinkRequestHost {
  @StorageProp('agentLinkRefresh') @Watch('sync') seq: number = 0;
  @StorageProp('appForeground') @Watch('sync') foreground: boolean = true;
  @State heading: string = '';
  @State scope: string = '';
  @State resumed: boolean = false;
  @State busy: boolean = false;
  @State error: string = '';
  private expected: string = '';
  private linkId: string = '';
  private timer: number = -1;
  private attached: boolean = false;
  changed: (shown: boolean) => void = () => {};

  aboutToAppear(): void {
    this.attached = true;
    this.sync();
  }

  aboutToDisappear(): void {
    this.attached = false;
    this.hide();
  }

  private hide(): void {
    if (this.timer >= 0) clearTimeout(this.timer);
    this.timer = -1;
    this.linkId = '';
    this.expected = '';
    this.heading = '';
    this.error = '';
    this.changed(false);
  }

  private sync(): void {
    if (!this.attached || this.busy) return;
    const agent = AgentLink.current();
    if (!this.foreground || !agent) {
      this.hide();
      return;
    }
    try {
      const view = agent.state();
      const row = view.request;
      if (!row || !view.active || view.access !== 'member' || view.opening) {
        this.hide();
        return;
      }
      if (this.linkId !== row.id) this.error = '';
      this.linkId = row.id;
      this.expected = agent.review(row.id);
      this.resumed = !row.syncedUntil;
      this.heading = UiLanguage.text(this.resumed ? $r('app.string.ui_al_resuming') : $r('app.string.ui_al_request_new'), [row.name || UiLanguage.text($r('app.string.ui_al_agent'))]);
      this.scope = scopeLabel(view.selection);
      this.changed(true);
      if (this.timer >= 0) clearTimeout(this.timer);
      this.timer = setTimeout(() => { this.sync(); }, 15000);
    } catch (_) { this.hide(); }
  }

  private async answer(allow: boolean): Promise<void> {
    if (this.busy || !this.linkId || !this.foreground || !this.attached) return;
    const agent = AgentLink.current();
    if (!agent) { this.hide(); return; }
    const id = this.linkId;
    const expected = this.expected;
    this.busy = true;
    this.error = '';
    try {
      const view = agent.state();
      if (view.request?.id !== id || view.opening || view.access !== 'member') return;
      if (!allow) agent.dismiss(id);
      else await agent.open(id, expected);
    } catch (e) {
      this.error = linkFailure(e as Error, 0);
    } finally {
      this.busy = false;
      this.sync();
    }
  }

  build() {
    if (this.heading && this.foreground) {
      Stack({ alignContent: Alignment.Bottom }) {
        Column().width('100%').height('100%').backgroundColor('#52000000').onClick(() => {})
        Scroll() {
          Column({ space: 12 }) {
            Text(this.heading).fontSize(20).lineHeight(26).fontWeight(600).fontColor(AppColors.text).width('100%')
            Text(this.resumed ? $r('app.string.ui_al_continue') : $r('app.string.ui_al_fresh')).fontSize(15).lineHeight(21).fontColor(AppColors.sub).width('100%')
            Text(this.scope).fontColor(AppColors.sub).fontSize(13).lineHeight(18).width('100%')
            if (this.error) {
              Text(this.error).fontColor(AppColors.danger).fontSize(13).lineHeight(18).width('100%')
            }
            Row({ space: 10 }) {
              Button($r('app.string.ui_al_later')).layoutWeight(1).height(46).fontSize(15).backgroundColor(AppColors.fill)
                .fontColor(AppColors.text).enabled(!this.busy).onClick(() => { this.answer(false); })
              Button(this.busy ? $r('app.string.ui_al_opening') : $r('app.string.ui_al_permit')).layoutWeight(1.6).height(46).fontSize(15)
                .backgroundColor(AppColors.action).fontColor(AppColors.onAction).enabled(!this.busy)
                .onClick(() => { this.answer(true); })
            }.width('100%')
          }.width('100%').padding({ left: 20, right: 20, top: 25, bottom: 28 })
        }.width('100%').constraintSize({ maxHeight: '92%' }).backgroundColor(AppColors.card)
          .borderRadius({ topLeft: 28, topRight: 28 }).clip(true)
      }.width('100%').height('100%').hitTestBehavior(HitTestMode.Block)
    }
  }
}
