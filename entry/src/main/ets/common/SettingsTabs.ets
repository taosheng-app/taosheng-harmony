import { AppColors } from './AppUi';
import { AppMotion } from './AppMotion';

/** 等宽分段选项卡，选中态只跟随实际设置或页面状态。 */
@Component
export struct SettingsTabs {
  @Prop titles: ResourceStr[] = [];
  @Prop neutral: boolean = false;
  @Prop selected: number = 0;
  onSelect: (index: number) => void = (_index: number) => {};

  build() {
    Row({ space: 2 }) {
      ForEach(this.titles, (title: ResourceStr, i: number) => {
        Text(title).fontSize(14).minFontSize(11).maxFontSize(14).lineHeight(20)
          .fontWeight(this.selected === i ? 600 : 500).fontColor(this.selected === i ? (this.neutral ? AppColors.text : AppColors.onSelected) : AppColors.sub)
          .textAlign(TextAlign.Center).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .backgroundColor(this.selected === i ? (this.neutral ? AppColors.trackThumb : AppColors.selected) : Color.Transparent)
          .height(34).layoutWeight(1).borderRadius(18).clickEffect(AppMotion.press())
          .accessibilitySelected(this.selected === i)
          .onClick(() => { if (this.selected !== i) this.onSelect(i); })
      })
    }.width('100%').backgroundColor(this.neutral ? AppColors.track : AppColors.cardSoft).padding(3).borderRadius(20)
  }
}

/** 内容宽度分段，长译文或大字号可横向滚动。 */
@Component
export struct CompactSegments {
  @Prop detached: boolean = false;
  @Prop titles: ResourceStr[] = [];
  @Prop selected: number = 0;
  onSelect: (index: number) => void = (_index: number) => {};

  build() {
    Scroll() {
      Row({ space: this.detached ? 8 : 0 }) {
        ForEach(this.titles, (title: ResourceStr, i: number) => {
          Text(title).fontSize(14).lineHeight(20).maxLines(1)
            .padding(this.detached ? { left: 16, right: 16, top: 8, bottom: 8 } : { left: 14, right: 14, top: 7, bottom: 7 })
            .fontColor(this.selected === i ? (this.detached ? AppColors.onSelected : AppColors.text) : AppColors.sub)
            .backgroundColor(this.detached ? (this.selected === i ? AppColors.selected : AppColors.fill) :
              (this.selected === i ? AppColors.trackThumb : Color.Transparent))
            .borderRadius(24).clickEffect(AppMotion.press())
            .accessibilitySelected(this.selected === i)
            .onClick(() => { if (this.selected !== i) this.onSelect(i); })
        })
      }.padding(this.detached ? 0 : 3).borderRadius(26).backgroundColor(this.detached ? Color.Transparent : AppColors.track)
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
  }
}
