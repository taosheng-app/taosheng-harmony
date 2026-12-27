import { AppColors } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { pushClock, topicLabel } from '../../core/push/PushContent';
import { Receipt } from '../../core/push/Receipts';
import { channelProblem } from './ChannelLabels';

@Component
export struct DeliveryRow {
  @Prop item: Receipt;
  @Prop name: string = '';

  build() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(this.item.topic === 'test' ? $r('app.string.ui_ch_push_test') : topicLabel(this.item.topic))
          .fontSize(14).fontWeight(500).fontColor(AppColors.text).layoutWeight(1)
        Text(this.item.day + ' · ' + pushClock(this.item.at)).fontColor(AppColors.faint).fontSize(12)
      }.width('100%')
      Text(this.item.error ? channelProblem(this.item.error) :
        UiLanguage.text($r('app.string.ui_ch_sent'), [String(this.item.count)]))
        .fontColor(this.item.error ? AppColors.danger : AppColors.sub).fontSize(13).width('100%')
      if (this.name) {
        Text(this.name).fontSize(12).fontColor(AppColors.faint).width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
