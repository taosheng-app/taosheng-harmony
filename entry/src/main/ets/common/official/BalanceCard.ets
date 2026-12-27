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
      Row() {
        Text($r('app.string.ui_of_credits')).fontSize(14).fontColor(AppColors.sub).layoutWeight(1)
        Text($r('app.string.ui_of_details')).fontSize(13).fontColor(AppColors.primary).padding(5).onClick(this.onLedger)
      }.width('100%')
      Text(amount(this.wallet.remaining)).fontSize(38).fontWeight(700).fontColor(AppColors.text)
        .width('100%').maxLines(1).minFontSize(20).maxFontSize(38)
      if (this.wallet.reminders.length) {
        Text(this.wallet.reminders.includes('expiringSoon') ? $r('app.string.ui_of_soon') : $r('app.string.ui_of_low'))
          .fontColor(AppColors.amber).fontSize(13).width('100%')
      }
      Divider().color(AppColors.line)
      if (this.wallet.subscription) {
        this.entry(this.wallet.subscription, this.wallet.current,
          UiLanguage.text($r('app.string.ui_of_refresh'), [serviceDate(this.wallet.resetsAt)]) + ' · ' +
          UiLanguage.text($r('app.string.ui_of_expires'), [serviceDate(this.wallet.expiresAt)]))
        Progress({ value: this.wallet.current, total: Math.max(1, this.wallet.subscriptionTotal), type: ProgressType.Linear })
          .color(AppColors.primary).backgroundColor(AppColors.fill).width('100%')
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
