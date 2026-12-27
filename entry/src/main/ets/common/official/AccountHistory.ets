import { AppColors, SectionCard } from '../AppUi';
import { Usage, LedgerDay, LedgerItem } from '../../core/official/AccountLedger';
import { amount, serviceDate } from '../../core/official/Wallet';
import { points } from '../../core/official/OfficialText';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct UsageCard {
  @Prop days: Usage[] = [];
  @Prop note: string = '';
  onOpen: () => void = () => {};

  private total(group: string): number {
    let n = 0;
    for (const d of this.days) n += group === 'asr' ? d.asr : group === 'digest' ? d.digest : group === 'ask' ? d.ask : d.total;
    return n;
  }

  private highest(): number {
    let max = 1;
    for (const d of this.days) max = Math.max(max, d.total);
    return max;
  }

  @Builder
  cell(key: string, name: Resource, color: Resource) {
    Column({ space: 5 }) {
      Text(name).fontColor(color).fontSize(12).maxLines(1)
      Text(amount(this.total(key))).fontSize(16).fontColor(AppColors.text).fontWeight(600)
    }.layoutWeight(1)
  }

  build() {
    SectionCard({ title: $r('app.string.ui_of_usage'), hint: points(this.total('total')) }) {
      Row() {
        this.cell('asr', $r('app.string.ui_transcript'), AppColors.blue)
        this.cell('digest', $r('app.string.ui_settings_digest'), AppColors.primary)
        this.cell('ask', $r('app.string.ui_ask'), AppColors.violet)
      }.width('100%')
      if (this.total('total') === 0) {
        Text($r('app.string.ui_of_no_usage')).fontSize(13).fontColor(AppColors.sub).width('100%')
      } else {
        ForEach(this.days, (d: Usage) => {
          Row({ space: 10 }) {
            Text(d.date.slice(5)).fontSize(12).width(41).fontColor(AppColors.sub)
            Row() {
              Row().height(7).width((d.asr / this.highest() * 100) + '%').backgroundColor(AppColors.blue)
              Row().height(7).width((d.digest / this.highest() * 100) + '%').backgroundColor(AppColors.primary)
              Row().height(7).width((d.ask / this.highest() * 100) + '%').backgroundColor(AppColors.violet)
            }.layoutWeight(1).borderRadius(4).clip(true).backgroundColor(AppColors.fill)
            Text(amount(d.total)).fontSize(12).fontColor(AppColors.text).width(68).textAlign(TextAlign.End)
          }.width('100%')
        })
      }
      if (this.note) {
        Text(this.note).fontSize(12).lineHeight(18).fontColor(AppColors.faint).width('100%')
      }
      Text($r('app.string.ui_of_ledger')).width('100%').fontSize(14).fontColor(AppColors.primary).padding({ top: 4, bottom: 4 })
        .onClick(this.onOpen)
    }
  }
}

@Component
export struct AccountHistory {
  @Prop days: LedgerDay[] = [];
  @Prop busy: boolean = false;
  @Prop more: boolean = false;
  onNext: () => void = () => {};

  private parts(item: LedgerItem): string {
    const rows: string[] = [];
    if (item.at || item.lastAt) rows.push(serviceDate(item.at ?? item.lastAt ?? 0, true).slice(-5));
    const amounts = item.sources;
    if (amounts) {
      if (amounts['trial']) rows.push(UiLanguage.text($r('app.string.ui_of_trial')) + ' ' + amount(Math.abs(amounts['trial'])));
      if (amounts['subscription']) rows.push(UiLanguage.text($r('app.string.ui_of_member')) + ' ' + amount(Math.abs(amounts['subscription'])));
      if (amounts['pack']) rows.push(UiLanguage.text($r('app.string.ui_of_pack')) + ' ' + amount(Math.abs(amounts['pack'])));
    }
    if (item.unfinished) rows.push(UiLanguage.text($r('app.string.ui_of_pending_count'), [String(item.unfinished)]));
    return rows.join(' · ');
  }

  @Builder
  item(row: LedgerItem) {
    Row({ space: 8 }) {
      Column({ space: 4 }) {
        Text(row.title).fontSize(14).fontColor(AppColors.text)
        Text(this.parts(row)).fontSize(12).fontColor(AppColors.faint)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text((row.deltaMillicredits > 0 ? '+' : '') + amount(row.deltaMillicredits))
        .fontSize(15).fontWeight(600).fontColor(row.deltaMillicredits > 0 ? AppColors.primary : AppColors.text)
    }.width('100%')
  }

  build() {
    Column({ space: 12 }) {
      if (!this.busy && !this.days.length) {
        Text($r('app.string.ui_of_no_ledger')).fontSize(14).fontColor(AppColors.faint).margin({ top: 32 })
      }
      ForEach(this.days, (day: LedgerDay) => {
        SectionCard({ title: day.date, hint: UiLanguage.text($r('app.string.ui_of_spent'), [amount(day.usedMillicredits)]) }) {
          ForEach(day.credits, (row: LedgerItem) => {
            this.item(row)
          })
          ForEach(day.usage, (row: LedgerItem) => {
            this.item(row)
          })
        }
      })
      if (this.more) {
        Button($r('app.string.ui_of_more_days')).backgroundColor(AppColors.fill).fontColor(AppColors.text).enabled(!this.busy)
          .onClick(this.onNext)
      }
    }.width('100%')
  }
}
