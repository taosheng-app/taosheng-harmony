import { AppColors } from '../../common/AppUi';
import { AppMotion } from '../../common/AppMotion';
import { SettingsIcon } from '../../common/SettingsIcons';

/** 状态通过 @Prop 传递，页面返回、余额更新和录音切换都能刷新同一行。 */
@Component
export struct SettingsMenuRow {
  glyph: string = '';
  tint: string = '';
  title: ResourceStr = '';
  @Prop value: ResourceStr = '';
  @Prop tone: string = '';
  divider: boolean = true;
  onOpen: () => void = () => {};

  private color(): Resource {
    if (this.tone === 'danger') return AppColors.danger;
    if (this.tone === 'warning') return AppColors.amber;
    return this.tone === 'info' ? AppColors.primary : AppColors.faint;
  }

  build() {
    Column() {
      Row() {
        SettingsIcon({ glyph: this.glyph, tint: this.tint, iconSize: 28 })
        Text(this.title).fontSize(15).lineHeight(21).fontColor(AppColors.text).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ left: 12 }).constraintSize({ maxWidth: '55%' })
        Row() {
          if (this.tone && this.value) {
            Circle().width(7).height(7).fill(this.color()).margin({ right: 6 }).flexShrink(0)
          }
          Text(this.value).fontSize(13).lineHeight(18).fontColor(this.color()).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.End).flexShrink(1)
        }.layoutWeight(1).margin({ left: 12 }).justifyContent(FlexAlign.End).alignItems(VerticalAlign.Center)
        Text('›').fontSize(16).lineHeight(22).fontColor(AppColors.faint).margin({ left: 8 })
      }
      .width('100%').constraintSize({ minHeight: 50 })
      .padding({ left: 14, right: 16 }).alignItems(VerticalAlign.Center)
      .accessibilityGroup(true).clickEffect(AppMotion.press()).onClick(() => this.onOpen())
      if (this.divider) {
        Row() {
          Divider().color(AppColors.line).strokeWidth('1px').layoutWeight(1)
        }.width('100%').padding({ left: 54 })
      }
    }.width('100%')
  }
}
