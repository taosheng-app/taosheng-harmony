import { AppColors } from './AppUi';
import { AppMotion } from './AppMotion';

/** 等宽分段选项卡，选中态只跟随实际设置或页面状态。 */
@Component
export struct SettingsTabs {
  @Prop titles: ResourceStr[] = [];
  @Prop selected: number = 0;
  onSelect: (index: number) => void = (_index: number) => {};

  build() {
    Row({ space: 2 }) {
      ForEach(this.titles, (title: ResourceStr, i: number) => {
        Text(title).fontSize(14).minFontSize(11).maxFontSize(14).lineHeight(20)
          .fontWeight(this.selected === i ? 600 : 500).fontColor(this.selected === i ? AppColors.onSelected : AppColors.sub)
          .textAlign(TextAlign.Center).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .backgroundColor(this.selected === i ? AppColors.selected : Color.Transparent)
          .height(34).layoutWeight(1).borderRadius(18).clickEffect(AppMotion.press())
          .accessibilitySelected(this.selected === i)
          .onClick(() => { if (this.selected !== i) this.onSelect(i); })
      })
    }.width('100%').backgroundColor(AppColors.cardSoft).padding(3).borderRadius(20)
  }
}
