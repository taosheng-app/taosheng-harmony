import { AppColors, SectionCard } from './AppUi';
import { UiLanguage } from '../i18n/UiLanguage';
import { FeedbackMessage, FeedbackTicket, unread } from '../core/feedback/FeedbackData';
import { feedbackTime, feedbackTitle, ticketStatus } from '../core/feedback/FeedbackText';

@Component
export struct FeedbackList {
  @Prop tickets: FeedbackTicket[];
  onOpen: (id: string) => void = () => {};

  build() {
    Column({ space: 8 }) {
      Text(this.tickets.some((t: FeedbackTicket): boolean => t.messages[0].from === 'team') ?
        $r('app.string.ui_fb_inbox') : $r('app.string.ui_fb_mine'))
        .fontSize(14).fontColor(AppColors.sub).width('100%').padding({ left: 4 })
      if (this.tickets.length === 0) {
        Text($r('app.string.ui_fb_empty')).fontSize(13).lineHeight(20).fontColor(AppColors.faint)
          .width('100%').padding({ left: 4, right: 4 })
      } else {
        Column() {
          ForEach(this.tickets, (ticket: FeedbackTicket, index: number) => {
            if (index !== 0) {
              Divider().color(AppColors.hairline)
            }
            Row({ space: 10 }) {
              Circle().width(7).height(7).fill(unread(ticket) ? AppColors.primary : Color.Transparent)
              Column({ space: 6 }) {
                Text(feedbackTitle(ticket)).fontColor(AppColors.text).fontSize(15).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Text(feedbackTime(ticket.updatedAt) + ' · ' + UiLanguage.text(ticketStatus(ticket)))
                  .fontSize(12).fontColor(unread(ticket) ? AppColors.primary : AppColors.faint).width('100%')
              }.layoutWeight(1)
              Text('›').fontSize(19).fontColor(AppColors.faint)
            }.width('100%').padding({ top: 14, bottom: 14 }).onClick(() => { this.onOpen(ticket.id); })
          }, (ticket: FeedbackTicket, index: number): string =>
            ticket.id + '-' + ticket.updatedAt + '-' + String(unread(ticket)) + '-' + index)
        }.width('100%').padding({ left: 12, right: 16 }).borderRadius(22).backgroundColor(AppColors.card)
      }
    }.width('100%')
  }
}

@Component
export struct FeedbackThread {
  @Prop ticket: FeedbackTicket;

  @Builder
  message(item: FeedbackMessage) {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Text(item.from === 'team' ? $r('app.string.ui_fb_team') : $r('app.string.ui_speaker_me'))
          .fontWeight(FontWeight.Medium).fontSize(13).fontColor(item.from === 'team' ? AppColors.primary : AppColors.text)
        Blank()
        Text(feedbackTime(item.at)).fontSize(12).fontColor(AppColors.faint)
      }.width('100%')
      if (item.text !== '') {
        Text(item.text).fontSize(15).fontColor(AppColors.text).lineHeight(23).width('100%').copyOption(CopyOptions.LocalDevice)
      }
      if (item.hasDiagnostics || item.screenshots > 0) {
        Row({ space: 12 }) {
          if (item.hasDiagnostics) {
            Text($r('app.string.ui_fb_report')).fontSize(12).fontColor(AppColors.sub)
          }
          if (item.screenshots > 0) {
            Text(UiLanguage.text($r('app.string.ui_fb_shots'), [String(item.screenshots)]))
              .fontSize(12).fontColor(AppColors.sub)
          }
        }.width('100%')
      }
    }.width('100%')
  }

  build() {
    SectionCard({ title: this.ticket.id, hint: ticketStatus(this.ticket) }) {
      Column({ space: 13 }) {
        ForEach(this.ticket.messages, (item: FeedbackMessage, index: number) => {
          if (index !== 0) {
            Divider().color(AppColors.hairline)
          }
          this.message(item)
        }, (item: FeedbackMessage, index: number): string =>
          item.id + '-' + index + '-' + item.at + '-' + item.screenshots + '-' + String(item.hasDiagnostics))
      }.width('100%')
    }
  }
}
