import { AppColors } from './AppUi';

/** 选项只接收呈现文字和状态，配置和事后操作留在上层。 */
@Component
export struct OptionRow {
  @Prop title: string = '';
  @Prop note: string = '';
  @Prop ready: boolean = true;
  @Prop chosen: boolean = false;
  choose: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Stack() {
        Circle().width(18).height(18).fill(this.chosen ? AppColors.primary : AppColors.line)
        if (this.chosen) {
          Circle().width(7).height(7).fill(AppColors.onAccent)
        }
      }
      Column({ space: 3 }) {
        Text(this.title).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(this.ready ? AppColors.text : AppColors.faint)
          .width('100%').maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.note) {
          Text(this.note).fontSize(12).fontColor(AppColors.sub).width('100%')
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }
    .width('100%').constraintSize({ minHeight: 48 }).padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .backgroundColor(this.chosen ? AppColors.primarySoft : AppColors.cardSoft).borderRadius(16)
    .accessibilityGroup(true).accessibilitySelected(this.chosen)
    .enabled(this.ready)
    .onClick(() => {
      if (this.ready) {
        this.choose();
      }
    })
  }
}
