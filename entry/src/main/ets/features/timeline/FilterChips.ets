import { AppColors } from '../../common/AppUi';
import { AppMotion } from '../../common/AppMotion';
import { TimelineFilter } from './TimelineEvents';

@Component
export struct FilterChips {
  @Prop options: TimelineFilter[] = [];
  @Prop current: string = 'all';
  onPick: (key: string) => void = (_key: string) => {};

  build() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.options, (o: TimelineFilter) => {
          Row({ space: 5 }) {
            if (o.key === 'media' || o.key.startsWith('p:')) {
              Circle({ width: 7, height: 7 })
                .fill(this.current === o.key ? AppColors.onSelected :
                  (o.key === 'media' ? AppColors.faint : AppColors.primary))
            }
            Text(o.label).fontSize(14).fontWeight(FontWeight.Medium)
              .fontColor(this.current === o.key ? AppColors.onSelected : AppColors.sub)
            if (o.key !== 'all') {
              Text(String(o.count)).fontSize(12)
                .fontColor(this.current === o.key ? AppColors.onSelected : AppColors.sub)
            }
          }
          .backgroundColor(this.current === o.key ? AppColors.selected : AppColors.card)
          .padding({ left: 12, right: 12, top: 7, bottom: 7 }).borderRadius(18)
          .animation(AppMotion.colorParam()).clickEffect(AppMotion.press())
          .accessibilityGroup(true).accessibilitySelected(this.current === o.key)
          .onClick(() => this.onPick(o.key))
        }, (o: TimelineFilter) => o.key + '_' + o.label + '_' + o.count)
      }.padding({ left: 2, right: 2, top: 1, bottom: 1 })
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
  }
}
