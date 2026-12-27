import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { LinkDay, LinkRange, LinkSelection, LinkShares, defaultRange, defaultShares, linkDay } from '../../core/link/LinkRules';
import { rangeName, sizeLabel } from '../../core/link/LinkText';

@Component
export struct LinkScopeCard {
  @Prop selection: LinkSelection = { range: defaultRange(), requested: defaultShares(), available: defaultShares() };
  @Prop days: LinkDay[] = [];
  @Prop busy: boolean = false;
  @State expanded: boolean = false;
  onUpdate: (shares: LinkShares, range: LinkRange) => void = () => {};

  private toggle(key: string, on: boolean): void {
    const current = this.selection.requested;
    const next: LinkShares = { transcript: current.transcript, places: current.places, sleep: current.sleep, screen: current.screen };
    if (key === 'words') next.transcript = on;
    if (key === 'places') next.places = on;
    if (key === 'sleep') next.sleep = on;
    if (key === 'screen') next.screen = on;
    this.onUpdate(next, this.selection.range);
  }

  private pick(span: string): void {
    if (span !== 'since') {
      this.expanded = false;
      this.onUpdate(this.selection.requested, { span: span, since: '' });
      return;
    }
    const date = this.selection.range.since;
    DatePickerDialog.show({
      start: new Date(1900, 0, 1), end: new Date(), selected: date ? new Date(date + 'T12:00:00') : new Date(),
      onAccept: (v: DatePickerResult) => {
        if (v.year === undefined || v.month === undefined || v.day === undefined) return;
        this.expanded = false;
        const since = linkDay(new Date(v.year, v.month, v.day, 12).getTime());
        this.onUpdate(this.selection.requested, { span: 'since', since: since });
      }
    });
  }

  private range(span: string): LinkRange {
    return { span: span, since: span === 'since' ? this.selection.range.since : '' };
  }

  @Builder
  rangeRow(span: string) {
    Row({ space: 8 }) {
      Text(this.selection.range.span === span ? '●' : '○').fontColor(AppColors.primary).fontSize(14)
      Text(rangeName(this.range(span))).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
      if (span !== 'since' || this.selection.range.since) {
        Text(sizeLabel(this.days, this.selection, this.range(span))).fontSize(12).fontColor(AppColors.sub)
      }
    }.constraintSize({ minHeight: 42 }).width('100%').enabled(!this.busy).onClick(() => { this.pick(span); })
  }

  @Builder
  option(key: string, label: Resource, available: boolean, selected: boolean, note: string = '') {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(label).fontSize(15).fontColor(AppColors.text).width('100%')
        if (note && available) {
          Text(note).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        }
      }.layoutWeight(1)
      if (available) {
        Toggle({ type: ToggleType.Switch, isOn: selected }).selectedColor(AppColors.primary)
          .accessibilityText(UiLanguage.text(label)).enabled(!this.busy).onChange((v: boolean) => {
            if (selected !== v) this.toggle(key, v);
          })
      } else {
        Text($r('app.string.ui_of_inactive')).fontSize(13).fontColor(AppColors.sub)
      }
    }.width('100%').constraintSize({ minHeight: 42 })
  }

  build() {
    SectionCard({ title: $r('app.string.ui_al_scope') }) {
      Text($r('app.string.ui_al_base')).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
      Row({ space: 10 }) {
        Text($r('app.string.ui_al_range')).fontColor(AppColors.text).fontSize(15).layoutWeight(1)
        Text(rangeName(this.selection.range)).fontColor(AppColors.primary).fontSize(14)
        Text(this.expanded ? '⌃' : '›').fontSize(19).fontColor(AppColors.sub)
      }.width('100%').constraintSize({ minHeight: 44 }).enabled(!this.busy)
        .onClick(() => { this.expanded = !this.expanded; })
      if (this.expanded) {
        Column({ space: 1 }) {
          ForEach(['month', 'quarter', 'half', 'all', 'since'], (span: string) => {
            this.rangeRow(span)
          })
        }.width('100%').backgroundColor(AppColors.cardSoft).borderRadius(14).padding({ left: 12, right: 12 })
      }
      this.option('words', $r('app.string.ui_imp_origin'), true, this.selection.requested.transcript, UiLanguage.text($r('app.string.ui_al_people')))
      this.option('places', $r('app.string.ui_location'), this.selection.available.places, this.selection.requested.places)
      this.option('sleep', $r('app.string.ui_al_sleep'), this.selection.available.sleep, this.selection.requested.sleep)
      if (this.selection.available.screen) {
        this.option('screen', $r('app.string.ui_sc_src'), true, this.selection.requested.screen)
      }
      if (sizeLabel(this.days, this.selection, this.selection.range)) {
        Text(UiLanguage.text($r('app.string.ui_al_local_size'), [sizeLabel(this.days, this.selection, this.selection.range)]))
          .fontColor(AppColors.sub).fontSize(12).lineHeight(18).width('100%')
      }
      Text($r('app.string.ui_al_scope_stop')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
    }
  }
}
