import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentView, AgentWeek } from '../../core/link/LinkState';
import { agentLine, progressText, weekName } from '../../core/link/LinkText';

@Component
export struct AgentCard {
  @Prop row: AgentView = { id: '', name: '', pairedAt: 0, lastReadAt: 0, syncedUntil: 0 };
  @Prop opened: boolean = false;
  @Prop canOpen: boolean = false;
  @Prop busy: boolean = false;
  @State expanded: boolean = false;
  onOpen: () => void = () => {};
  onRemove: () => void = () => {};

  private usable(): boolean {
    const weeks = this.row.progress?.weeks ?? [];
    return weeks.length > 0 && weeks.slice(0, 2).every((week: AgentWeek): boolean => week.stage === 'done');
  }

  @Builder
  weeks() {
    Text(progressText(this.row)).fontColor(AppColors.text).fontSize(14).width('100%')
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(this.row.progress?.weeks ?? [], (week: AgentWeek) => {
        Stack({ alignContent: Alignment.Start }) {
          Row().width('100%').height(19).backgroundColor(AppColors.fill)
          Row().width((week.fraction * 100) + '%').height(19).backgroundColor(AppColors.primary)
        }.width(18).height(19).borderRadius(5).clip(true).margin({ right: 5, bottom: 5 })
          .accessibilityText(weekName(week) + ' ' + String(Math.floor(week.fraction * 100)) + '%')
      }, (w: AgentWeek): string => w.from + '-' + w.stage + '-' + w.fraction)
    }.width('100%')
    if (this.usable()) {
      Text($r('app.string.ui_al_usable')).fontColor(AppColors.success).fontSize(13).width('100%')
    }
  }

  build() {
    SectionCard() {
      Row({ space: 12 }) {
        Column({ space: 5 }) {
          Text(this.row.name || $r('app.string.ui_al_agent')).fontWeight(600).fontSize(17).fontColor(AppColors.text)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          Text(agentLine(this.row)).fontColor(AppColors.sub).fontSize(13).lineHeight(18).width('100%')
        }.layoutWeight(1)
        if (this.opened) {
          Circle().width(9).height(9).fill(AppColors.success)
        }
        Text(this.expanded ? '⌃' : '›').fontSize(22).fontColor(AppColors.sub)
      }.width('100%').constraintSize({ minHeight: 44 }).accessibilityText(UiLanguage.text($r('app.string.ui_al_manage')) + ' ' + this.row.name)
        .onClick(() => { this.expanded = !this.expanded; })
      if (this.row.progress) {
        this.weeks()
      }
      if (this.expanded) {
        if (this.canOpen) {
          Button($r('app.string.ui_al_open_one')).width('100%').height(44).fontSize(15).backgroundColor(AppColors.action)
            .fontColor(AppColors.onAction).enabled(!this.busy).onClick(this.onOpen)
        }
        Button($r('app.string.ui_card_disconnect')).width('100%').height(44).fontSize(15).backgroundColor(AppColors.dangerSoft)
          .fontColor(AppColors.danger).enabled(!this.busy).onClick(this.onRemove)
      }
    }
  }
}
