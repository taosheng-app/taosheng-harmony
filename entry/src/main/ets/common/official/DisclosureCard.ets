import { AppColors, SectionCard } from '../AppUi';
import { Disclosure, Processor } from '../../core/official/ServiceInfo';
import { trialScope } from '../../core/official/OfficialText';

@Component
export struct DisclosureCard {
  @Prop info: Disclosure = { revision: '', processors: [], trainingUse: '' };
  @Prop accepted: boolean = false;
  @Prop busy: boolean = false;
  onAgree: () => void = () => {};
  onRevoke: () => void = () => {};
  onUrl: (url: string) => void = () => {};

  build() {
    SectionCard({ title: $r('app.string.ui_of_privacy') }) {
      Text($r('app.string.ui_of_prompt')).fontSize(14).lineHeight(22).fontColor(AppColors.text).width('100%')
      Text($r('app.string.ui_of_identity')).fontSize(14).lineHeight(22).fontColor(AppColors.text).width('100%')
      if (this.info.revision) {
        Divider().color(AppColors.line)
        ForEach(this.info.processors, (row: Processor) => {
          Row({ space: 8 }) {
            Column({ space: 4 }) {
              if (row.name) {
                Text(row.name).fontSize(14).fontWeight(600).fontColor(AppColors.text)
              }
              Text(row.role === 'inference' ? $r('app.string.ui_of_inference') : row.role === 'relay' ? $r('app.string.ui_of_transfer') : row.role)
                .fontSize(14).fontColor(AppColors.text)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Text(row.country).fontSize(14).fontColor(AppColors.sub)
            if (row.privacyUrl) {
              Text($r('app.string.ui_of_policy')).fontSize(13).fontColor(AppColors.primary).onClick(() => this.onUrl(row.privacyUrl ?? ''))
            }
          }.width('100%')
        })
        Text(this.info.trainingUse === 'none' ? $r('app.string.ui_of_notrain') : $r('app.string.ui_of_unverified'))
          .width('100%').fontSize(13).lineHeight(19).fontColor(AppColors.sub)
        if (trialScope(this.info)) {
          Text(trialScope(this.info)).fontSize(13).fontColor(AppColors.sub).width('100%')
        }
      }
      if (this.accepted) {
        Text($r('app.string.ui_of_revoke_note')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        Button($r('app.string.ui_of_revoke')).fontSize(15).width('100%').height(44).enabled(!this.busy)
          .backgroundColor(AppColors.dangerSoft).fontColor(AppColors.danger).onClick(this.onRevoke)
      } else if (this.info.revision) {
        Button($r('app.string.ui_of_accept')).fontSize(15).width('100%').height(44).enabled(!this.busy)
          .backgroundColor(AppColors.action).fontColor(AppColors.onAction).onClick(this.onAgree)
      }
    }
  }
}
