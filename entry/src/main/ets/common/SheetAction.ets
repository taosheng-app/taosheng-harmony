import { UiLanguage } from '../i18n/UiLanguage';
import { AppColors } from './AppUi';

/** 全宽操作。与 Android 的 ActionButton 共用字号和内边距，放大文字时允许换行。 */
@Component
export struct SheetAction {
  @Prop label: ResourceStr = '';
  @Prop secondary: boolean = false;
  @Prop danger: boolean = false;
  @Prop available: boolean = true;
  run: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal }) {
      Text(this.label)
        .fontSize(15).lineHeight(21).fontWeight(FontWeight.Medium)
        .fontColor(this.danger ? AppColors.danger : (this.secondary ? AppColors.text : AppColors.onAction))
        .textAlign(TextAlign.Center)
        .padding({ left: 12, right: 12, top: 14, bottom: 14 })
    }
    .width('100%').constraintSize({ minHeight: 49 }).borderRadius(16)
    .backgroundColor(this.danger ? AppColors.dangerSoft : (this.secondary ? AppColors.fill : AppColors.action))
    .enabled(this.available)
    .accessibilityText(UiLanguage.resolve(this.label))
    .onClick(() => {
      if (this.available) {
        this.run();
      }
    })
  }
}
