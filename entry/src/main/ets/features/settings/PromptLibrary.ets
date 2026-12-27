import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { Prompts } from '../../core/Prompts';
import { UiLanguage } from '../../i18n/UiLanguage';

export function templateTitle(id: string): Resource {
  switch (id) {
    case 'review': return $r('app.string.ui_review');
    case 'ask': return $r('app.string.ui_ask');
    case 'things': return $r('app.string.ui_pr_things');
    case 'night_week': return $r('app.string.ui_pr_week');
    case 'merge': return $r('app.string.ui_pr_merge');
    default: return $r('app.string.ui_pr_line');
  }
}

export function templateIntro(id: string): Resource {
  switch (id) {
    case 'review': return $r('app.string.ui_pr_review_intro');
    case 'ask': return $r('app.string.ui_pr_ask_intro');
    case 'things': return $r('app.string.ui_pr_things_intro');
    case 'night_week': return $r('app.string.ui_pr_week_intro');
    case 'merge': return $r('app.string.ui_pr_merge_intro');
    default: return $r('app.string.ui_pr_line_intro');
  }
}

@Component
export struct PromptLibrary {
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  @State custom: string[] = [];
  @State selected: string = '';
  @State draft: string = '';
  @State editing: boolean = false;
  @State notice: string = '';
  @State error: string = '';

  aboutToAppear(): void { this.refresh(); }

  private refresh(): void {
    this.custom = Prompts.IDS.filter((id: string): boolean => Prompts.customized(this.ctx, id));
  }

  private show(id: string): void {
    this.notice = '';
    this.error = '';
    this.selected = id;
    this.draft = Prompts.text(this.ctx, id);
    this.editing = true;
  }

  private save(): void {
    const issue = Prompts.save(this.ctx, this.selected, this.draft);
    if (issue) {
      this.error = issue;
      return;
    }
    this.refresh();
    this.notice = UiLanguage.text($r('app.string.ui_pr_saved'));
    this.editing = false;
  }

  @Builder
  form() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Text(templateTitle(this.selected)).fontWeight(600).fontSize(19).fontColor(AppColors.text).layoutWeight(1)
        Text($r('app.string.ui_cancel')).fontSize(15).fontColor(AppColors.primary).padding(6).onClick(() => { this.editing = false; })
      }.width('100%')
      Text($r('app.string.ui_pr_tip')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
      TextArea({ text: $$this.draft }).layoutWeight(1).width('100%').borderRadius(16)
        .fontSize(15).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
        .onChange(() => { this.error = ''; })
      if (this.error) {
        Text(this.error).fontSize(14).fontColor(AppColors.danger).width('100%')
      }
      Row({ space: 12 }) {
        Button($r('app.string.ui_pr_revert')).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft).layoutWeight(1)
          .onClick(() => { this.draft = Prompts.defaultText(this.ctx, this.selected); })
        Button($r('app.string.ui_save')).layoutWeight(1).fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
          .onClick(() => this.save())
      }.width('100%')
    }.width('100%').height('100%').padding({ top: 10, bottom: 28, left: 18, right: 18 })
  }

  build() {
    Column({ space: 12 }) {
      Text($r('app.string.ui_pr_info')).fontSize(14).lineHeight(20).width('100%').fontColor(AppColors.sub)
      Column() {
        ForEach(Prompts.IDS, (id: string, n: number) => {
          if (n) {
            Divider().strokeWidth(0.5).color(AppColors.line)
          }
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text(templateTitle(id)).fontSize(16).lineHeight(22).fontWeight(500).fontColor(AppColors.text)
              Text(templateIntro(id)).fontSize(13).lineHeight(18).fontColor(AppColors.sub)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            if (this.custom.includes(id)) {
              Text($r('app.string.ui_pr_user')).fontSize(12).fontColor(AppColors.primary)
            }
            Text('›').fontSize(18).fontColor(AppColors.faint)
          }.width('100%').padding({ top: 11, bottom: 11 }).onClick(() => this.show(id))
        }, (id: string) => id)
      }.padding({ left: 16, right: 16 }).width('100%').borderRadius(20).backgroundColor(AppColors.card)
      if (this.notice) {
        Text(this.notice).fontSize(13).lineHeight(18).fontColor(AppColors.primary).width('100%')
      }
    }.width('100%').bindSheet($$this.editing, this.form(), {
      height: SheetSize.LARGE, dragBar: true, showClose: false, backgroundColor: AppColors.card
    })
  }
}
