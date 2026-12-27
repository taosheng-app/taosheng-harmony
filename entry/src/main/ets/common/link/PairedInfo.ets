import { AppColors } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct PairedInfo {
  @Prop agent: boolean = false;
  @Prop remaining: number = 0;
  @Prop busy: boolean = false;
  @Prop hint: string = '';
  @Prop warning: boolean = false;

  build() {
    Column({ space: 3 }) {
      Row({ space: 6 }) {
        Text(this.agent ? $r('app.string.ui_al_title') : $r('app.string.ui_wx_title'))
          .fontSize(16).fontWeight(600).fontColor(AppColors.text)
        Text(this.busy ? UiLanguage.text($r('app.string.ui_al_opening')) : this.remaining > 0 ?
          UiLanguage.text($r('app.string.ui_wx_remaining'), [String(Math.ceil(this.remaining / 60000))]) :
          UiLanguage.text($r('app.string.ui_fb_closed')))
          .fontSize(12).fontColor(this.remaining > 0 ? AppColors.primary : AppColors.sub).flexShrink(1)
      }.width('100%')
      Text(this.hint).fontSize(12).lineHeight(17).width('100%').fontColor(this.warning ? AppColors.danger : AppColors.sub)
    }.layoutWeight(1)
  }
}

@Component
export struct ConnectionAction {
  @Prop active: boolean = false;
  @Prop paired: boolean = true;
  action: () => void = () => {};

  build() {
    Button(!this.paired ? $r('app.string.ui_wx_go') : this.active ? $r('app.string.ui_wx_end_now') :
      $r('app.string.ui_wx_quick')).height(32).padding({ left: 12, right: 12 }).fontSize(13).fontWeight(600)
      .fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft).onClick(() => this.action())
  }
}
