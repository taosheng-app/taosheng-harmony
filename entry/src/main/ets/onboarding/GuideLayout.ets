import { AppColors, AppMetrics } from '../common/AppUi';

@Component
export struct GuideLayout {
  @BuilderParam content: () => void;
  @BuilderParam actions: () => void;

  build() {
    Column() {
      Scroll() {
        Column() {
          this.content()
        }
        .width('100%').padding({ left: 24, right: 24, top: 20, bottom: 28 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      Column() {
        this.actions()
      }.width('100%').padding({ left: 24, right: 24, top: 4, bottom: 20 })
    }.width('100%').height('100%')
  }
}

@Component
export struct GuideCard {
  @Prop inset: number = 6;
  @BuilderParam content: () => void;

  build() {
    Column() {
      this.content()
    }
    .width('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: 18, right: 18, top: this.inset, bottom: this.inset })
    .borderRadius(AppMetrics.cardRadius).backgroundColor(AppColors.card)
    .border({ width: 0.5, color: AppColors.hairline })
    .shadow({ radius: 10, color: AppColors.shadow, offsetY: 3 })
  }
}

@Builder
export function guideHeading(title: ResourceStr, description: ResourceStr) {
  Column({ space: 8 }) {
    Text(title).fontSize(20).lineHeight(26).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
    Text(description).fontSize(15).lineHeight(21).fontColor(AppColors.sub)
  }.width('100%').alignItems(HorizontalAlign.Start)
}

@Builder
export function guideReason(icon: string, title: ResourceStr, description: ResourceStr) {
  Row({ space: 14 }) {
    Text(icon).fontSize(16).lineHeight(22)
    Column({ space: 2 }) {
      Text(title).fontSize(15).lineHeight(21).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
      Text(description).fontSize(12).lineHeight(16).fontColor(AppColors.sub)
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
  }.width('100%').alignItems(VerticalAlign.Top).padding({ top: 12, bottom: 12 })
}
