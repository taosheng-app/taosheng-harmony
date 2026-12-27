import { router } from '@kit.ArkUI';
import { Nav } from './Nav';
import { AppColors } from './AppUi';
import { AppMotion } from './AppMotion';

/** 同一个详情既可在设置页签中显示，也可从通知或独立路由打开。 */
export class SettingsNavigation {
  back?: () => boolean;
  show?: () => void;
  hide?: () => void;
  close: () => void = () => { Nav.backOrHome(); };
  source: string = '';
  next: (target: string, source?: string) => void = (target: string, source: string = '') => {
    router.pushUrl({ url: 'pages/' + target, params: { source: source } });
  };
  overlay: (active: boolean) => void = (_active: boolean) => {};
  embedded: boolean = false;

  reset(): void {
    this.back = undefined;
    this.show = undefined;
    this.hide = undefined;
    this.overlay(false);
  }
}

@Component
export struct SettingsBar {
  @Prop inset: boolean = false;
  @Prop title: ResourceStr = '';
  @Prop label: ResourceStr = $r('app.string.ui_back_settings');
  @Prop actionText: string = '';
  onAction: () => void = () => {};
  onBack: () => void = () => {};

  build() {
    Row() {
      Text(this.label).fontSize(16).fontWeight(600).lineHeight(22).fontColor(AppColors.primary)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: this.inset ? 0 : 8, right: 8, top: 8, bottom: 8 }).constraintSize({ minWidth: this.inset ? 64 : 72, maxWidth: '35%' }).clickEffect(AppMotion.press())
        .onClick(() => this.onBack())
      Blank(0)
      Text(this.title).fontSize(16).lineHeight(22).fontWeight(600).fontColor(AppColors.text)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center).flexShrink(1)
      Blank(0)
      if (this.actionText) {
        Text(this.actionText).fontSize(14).lineHeight(20).textAlign(TextAlign.End).fontColor(AppColors.primary)
          .padding({ top: 9, bottom: 9 }).constraintSize({ minWidth: 64, maxWidth: '28%' })
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).onClick(() => this.onAction())
      } else {
        Row().width(64)
      }
    }
    .width('100%').padding({ left: this.inset ? 0 : 8, right: this.inset ? 0 : 16, top: 14, bottom: 2 }).alignItems(VerticalAlign.Center)
  }
}
