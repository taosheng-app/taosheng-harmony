import { AppColors } from '../../common/AppUi';
import { CategoryCount, categoryBackground, categoryColor } from './TimelineEvents';

/** Keep labels adjacent to short titles. Reserve space for two categories on long rows. */
@Component
export struct EventTitle {
  @Prop title: string = '';
  @Prop edited: boolean = false;
  @Prop starred: boolean = false;
  @Prop categories: CategoryCount[] = [];

  build() {
    Row({ space: 5 }) {
      Text(this.title).fontSize(15).lineHeight(21).fontWeight(600).fontColor(AppColors.text)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      if (this.starred) {
        Text('★').fontSize(12).fontColor(AppColors.primary)
      }
      if (this.edited) {
        Text($r('app.string.ui_tl_changed')).fontSize(12).fontColor(AppColors.primary).maxLines(1)
      }
      ForEach(this.categories.slice(0, 2), (c: CategoryCount) => {
        Text(c.count > 1 ? `${c.category} ${c.count}` : c.category)
          .fontSize(11).lineHeight(15).fontWeight(500).fontColor(categoryColor(c.category))
          .backgroundColor(categoryBackground(c.category))
          .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(9)
          .maxLines(1).constraintSize({ maxWidth: '24%' }).textOverflow({ overflow: TextOverflow.Ellipsis })
      }, (c: CategoryCount) => `${c.category}_${c.count}`)
      if (this.categories.length > 2) {
        Text('+' + String(this.categories.length - 2)).fontSize(12).fontColor(AppColors.faint)
      }
    }.width('100%').alignItems(VerticalAlign.Center)
  }
}
