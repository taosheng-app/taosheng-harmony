import { AppColors, SectionCard } from '../AppUi';
import { Wallet, QueuedPlan, amount, blankWallet, serviceDate } from '../../core/official/Wallet';
import { points } from '../../core/official/OfficialText';
import { Binding } from '../../core/official/Toolbox';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct BalanceCard {
  @Prop wallet: Wallet = blankWallet();
  @Prop trial: number = 0;
  @Prop binding: Binding = { status: '' };
  @Prop busy: boolean = false;
  onClaim: () => void = () => {};
  onBind: () => void = () => {};
  onLedger: () => void = () => {};

  @Builder
  entry(title: ResourceStr, value: number, note: string) {
    Row({ space: 8 }) {
      Column({ space: 3 }) {
        Text(title).fontSize(14).fontColor(AppColors.text)
        if (note) {
          Text(note).fontSize(12).fontColor(AppColors.sub)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text(points(value)).fontSize(14).fontWeight(500).fontColor(AppColors.text)
    }.width('100%')
  }

  build() {
    SectionCard() {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text($r('app.string.ui_of_credits')).fontSize(13).lineHeight(18).fontWeight(500)
            .fontColor(AppColors.sub).layoutWeight(1)
          if (this.wallet.subscription) {
            Text(this.wallet.subscription).fontSize(12).fontWeight(600).fontColor(AppColors.primary)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 }).backgroundColor(AppColors.primarySoft).borderRadius(8)
          }
        }.width('100%')
        Row({ space: 5 }) {
          Text(this.wallet.revision < 0 ? '—' : amount(this.wallet.remaining))
            .fontSize(32).fontWeight(700).lineHeight(42).fontColor(AppColors.text)
            .maxLines(1).minFontSize(18).maxFontSize(32).flexShrink(1)
          Text($r('app.string.ui_balance_unit')).fontSize(16).fontWeight(600).lineHeight(22)
            .fontColor(AppColors.sub).margin({ bottom: 4 })
          Blank()
          Text($r('app.string.ui_of_details')).fontSize(13).fontColor(AppColors.primary).padding(5).onClick(this.onLedger)
        }.width('100%').alignItems(VerticalAlign.Bottom)
      }.width('100%')
      if (this.wallet.reminders.length) {
        Text(this.wallet.reminders.includes('expiringSoon') ? $r('app.string.ui_of_soon') : $r('app.string.ui_of_low'))
          .fontColor(AppColors.amber).fontSize(13).width('100%')
      }
      if (this.wallet.subscription) {
        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text(UiLanguage.text($r('app.string.ui_balance_period'), [this.wallet.subscription]))
              .fontSize(13).fontColor(AppColors.text).layoutWeight(1)
            Text(amount(this.wallet.current) + ' / ' + points(this.wallet.subscriptionTotal))
              .fontSize(13).fontColor(AppColors.sub)
          }.width('100%')
          Progress({ value: this.wallet.current, total: Math.max(1, this.wallet.subscriptionTotal), type: ProgressType.Linear })
            .color(AppColors.primary).backgroundColor(AppColors.fill).width('100%').style({ strokeWidth: 6 })
          Text(UiLanguage.text($r('app.string.ui_of_refresh'), [serviceDate(this.wallet.resetsAt)]) + ' · ' +
            UiLanguage.text($r('app.string.ui_of_expires'), [serviceDate(this.wallet.expiresAt)]))
            .fontSize(12).lineHeight(16).fontColor(AppColors.sub).width('100%')
        }.width('100%')
      }
      ForEach(this.wallet.queue, (row: QueuedPlan) => {
        Text((row.tierName ?? row.tier) + ' · ' + UiLanguage.text($r('app.string.ui_of_future'), [serviceDate(row.startsAt)]))
          .width('100%').fontSize(12).fontColor(AppColors.sub)
      })
      if (this.wallet.trial > 0) {
        this.entry($r('app.string.ui_of_trial'), this.wallet.trial, this.wallet.trialExpires ?
          UiLanguage.text($r('app.string.ui_of_expires'), [serviceDate(this.wallet.trialExpires, true)]) : '')
      }
      if (this.wallet.paid > 0) {
        this.entry($r('app.string.ui_of_pack'), this.wallet.paid, '')
      }
      if (this.trial > 0) {
        Button(UiLanguage.text($r('app.string.ui_of_claim'), [String(this.trial)])).width('100%').height(44)
          .fontSize(15).backgroundColor(AppColors.action).fontColor(AppColors.onAction)
          .enabled(!this.busy).onClick(this.onClaim)
      }
      if (this.binding.status && !this.binding.maskedOpenid) {
        Row({ space: 8 }) {
          Text(this.binding.giftCredits ? UiLanguage.text($r('app.string.ui_of_gift'), [String(this.binding.giftCredits)]) : $r('app.string.ui_of_mini'))
            .fontSize(13).fontColor(AppColors.text).layoutWeight(1)
          Button($r('app.string.ui_of_bind')).fontSize(13).fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft)
            .enabled(!this.busy).onClick(this.onBind)
        }.width('100%')
      }
    }
  }
}
