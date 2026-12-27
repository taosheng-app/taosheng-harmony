import { AppColors, SectionCard } from '../AppUi';
import { Listing, StoreView, emptyStore } from '../../core/official/Checkout';
import { listingValue } from '../../core/official/OfficialText';

@Component
export struct StoreCard {
  @Prop view: StoreView = emptyStore();
  @Prop busy: boolean = false;
  @Prop current: string = '';
  @State selected: string = '';
  onBuy: (id: string) => void = () => {};
  onRedeem: () => void = () => {};

  private hasChoice(): boolean {
    return this.view.plans.concat(this.view.packs).some(row => row.product.id === this.selected);
  }

  @Builder
  tile(row: Listing) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(row.product.tierName || row.product.name || listingValue(row))
          .fontSize(15).fontWeight(600).fontColor(AppColors.text).layoutWeight(1)
        if (row.badge) {
          Text(row.badge).fontSize(11).fontColor(AppColors.primary)
        }
        if (row.price) {
          Text(row.price).fontSize(15).fontWeight(600).fontColor(AppColors.text)
        }
      }.width('100%')
      if (row.product.tierName || row.product.name) {
        Text(listingValue(row) + (row.period ? ' · ' + row.period : ''))
          .width('100%').fontColor(AppColors.sub).fontSize(13)
      }
      if (row.product.usageRow || row.product.usageLine) {
        Text(row.product.usageRow || row.product.usageLine || '').width('100%').fontSize(12)
          .lineHeight(17).fontColor(AppColors.sub)
      }
    }.width('100%').padding(14).borderRadius(14)
      .border({ width: 1, color: this.selected === row.product.id ? AppColors.primary : AppColors.line })
      .backgroundColor(this.selected === row.product.id ? AppColors.primarySoft : AppColors.card)
      .onClick(() => { if (this.view.native) this.selected = row.product.id; })
  }

  build() {
    SectionCard({ title: this.view.plans.length > 0 ? this.view.labels.planTitle || $r('app.string.ui_of_plan') :
      this.view.packs.length ? this.view.labels.packTitle || $r('app.string.ui_of_pack') : $r('app.string.ui_of_summary') }) {
      if (this.view.labels.planNote && this.view.plans.length) {
        Text(this.view.labels.planNote).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
      }
      ForEach(this.view.plans, (row: Listing) => {
        this.tile(row)
      })
      if (this.view.packs.length) {
        if (this.view.plans.length) {
          Text(this.view.labels.packTitle || $r('app.string.ui_of_pack')).fontSize(16).fontWeight(600).width('100%').fontColor(AppColors.text)
        }
        if (this.view.labels.packNote) {
          Text(this.view.labels.packNote).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        }
        ForEach(this.view.packs, (row: Listing) => {
          this.tile(row)
        })
      }
      Row({ space: 10 }) {
        if (this.view.redeem) {
          Button(this.view.labels.redeemLabel || $r('app.string.ui_of_redeem')).layoutWeight(1).height(44).fontSize(14)
            .backgroundColor(AppColors.fill).fontColor(AppColors.text).enabled(!this.busy).onClick(this.onRedeem)
        }
        if (this.view.miniProgram || this.view.web || this.view.native) {
          Button($r('app.string.ui_of_buy')).layoutWeight(1).height(44).fontSize(15)
            .backgroundColor(AppColors.action).fontColor(AppColors.onAction)
            .enabled(!this.busy && (!this.view.native || this.hasChoice()))
            .onClick(() => this.onBuy(this.view.native ? this.selected : ''))
        }
      }.width('100%')
      if (this.view.miniProgram || (this.view.web && this.view.labels.purchase?.note)) {
        Text(this.view.miniProgram ? $r('app.string.ui_of_mini_note') : this.view.labels.purchase?.note ?? '')
          .fontColor(AppColors.faint).fontSize(12).lineHeight(18).width('100%')
      }
      if (!this.view.miniProgram && this.view.labels.refundNote && this.view.labels.display?.showPurchase !== false) {
        Text(this.view.labels.refundNote).fontColor(AppColors.faint).fontSize(12).lineHeight(18).width('100%')
      }
      if (this.view.labels.rules) {
        ForEach(this.view.labels.rules, (line: string) => {
          Text(line).width('100%').fontSize(12).lineHeight(18).fontColor(AppColors.sub)
        })
      }
    }
  }
}
