import { Modules, Part } from '../core/modules/Modules';
import { UiLanguage } from '../i18n/UiLanguage';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { common } from '@kit.AbilityKit';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { BuildInfo, ChangeItem, HOMEPAGE_URL } from '../core/BuildInfo';
import { CrashLog } from '../core/CrashLog';
import { Deliver } from '../core/Deliver';
import { Diagnostics } from '../core/Diagnostics';
import { Settings } from '../core/Settings';

interface AbilityLine {
  icon: string;
  text: Resource;
}

const ABILITIES: AbilityLine[] = [
  { icon: '🎙', text: $r('app.string.ui_ab_cap1') },
  { icon: '📴', text: $r('app.string.ui_ab_cap2') },
  { icon: '🧑‍🤝‍🧑', text: $r('app.string.ui_ab_cap3') },
  { icon: '✅', text: $r('app.string.ui_ab_cap4') },
  { icon: '💬', text: $r('app.string.ui_ab_cap6') },
  { icon: '🌙', text: $r('app.string.ui_ab_cap5') },
  { icon: '☁️', text: $r('app.string.ui_ab_cap7') },
  { icon: '📍', text: $r('app.string.ui_ab_cap8') },
];

@Component
export struct AboutPanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  @State changelogAll: boolean = false;
  @State msg: string = '';
  @State unreadCrash: boolean = false;
  @State crashCount: number = 0;
  @State busy: boolean = false;

  aboutToAppear(): void {
    const ctx = getContext() as common.UIAbilityContext;
    Settings.load(ctx);
    this.crashCount = CrashLog.list(ctx).length;
    this.unreadCrash = CrashLog.unread(ctx) !== null;
  }

  private async openUrl(url: string): Promise<void> {
    const ctx = getContext() as common.UIAbilityContext;
    try {
      await ctx.openLink(url);
    } catch (e) {
      const ok: boolean = await Deliver.copyText(url);
      this.msg = ok ? UiLanguage.text($r('app.string.ui_ab_link')) : UiLanguage.text($r('app.string.ui_ab_no_link'), [url]);
    }
  }

  private async exportDiag(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.msg = UiLanguage.text($r('app.string.ui_ab_exporting'));
    const ctx = getContext() as common.UIAbilityContext;
    try {
      this.msg = await Diagnostics.export(ctx);
      this.unreadCrash = CrashLog.unread(ctx) !== null;
    } catch (_) {
      this.msg = UiLanguage.text($r('app.string.ui_ab_failed'));
    } finally {
      this.busy = false;
    }
  }

  private async copyEnv(): Promise<void> {
    const ctx = getContext() as common.UIAbilityContext;
    const ok: boolean = await Deliver.copyText(Diagnostics.summaryLine(ctx));
    this.msg = UiLanguage.text(ok ? $r('app.string.ui_ab_copied') : $r('app.string.ui_copy_failed'));
  }

  private changes(): ChangeItem[] {
    const current: ChangeItem = {
      date: BuildInfo.changes()[0].date,
      build: BuildInfo.version(),
      title: UiLanguage.text($r('app.string.ui_ab_hmos')),
      points: [UiLanguage.text($r('app.string.ui_up_note1')), UiLanguage.text($r('app.string.ui_up_note2')),
        UiLanguage.text($r('app.string.ui_up_note3'))]
    };
    return this.changelogAll ? [current].concat(BuildInfo.changes().slice(1)) : [current];
  }

  @Builder
  changeBlock(item: ChangeItem) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(item.build).fontSize(10).fontColor(AppColors.primary)
          .backgroundColor(AppColors.primarySoft).padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(6)
        Text(item.date).fontSize(10).fontColor(AppColors.faint)
        Text(item.title).fontSize(12).fontColor(AppColors.text).layoutWeight(1).maxLines(1)
      }.width('100%')
      ForEach(item.points, (p: string) => {
        Row({ space: 6 }) {
          Text('·').fontSize(12).fontColor(AppColors.faint)
          Text(p).fontSize(11).fontColor(AppColors.sub).layoutWeight(1).lineHeight(17)
        }.width('100%').alignItems(VerticalAlign.Top)
      }, (p: string) => p)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 10 }) {
      SettingsBar({ inset: true,
        title: UiLanguage.text($r('app.string.ui_about')),
        onBack: () => {
          this.navigation.close();
        }
      }).padding({ left: 16, right: 16 })
      Scroll() {
        Column({ space: AppMetrics.gap }) {
          Column({ space: 6 }) {
            Image($r('app.media.app_icon')).width(72).height(72).borderRadius(18).objectFit(ImageFit.Contain)
            Text($r('app.string.ui_app_title')).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
              .margin({ top: 6 })
            Text($r('app.string.ui_ab_slogan')).fontSize(12).fontColor(AppColors.sub)
            Text(UiLanguage.text($r('app.string.ui_up_version'), [BuildInfo.version(), String(BuildInfo.versionCode())])).fontSize(10).fontColor(AppColors.faint)
              .margin({ top: 2 })
          }
          .width('100%').padding({ top: 14, bottom: 6 })
          .alignItems(HorizontalAlign.Center)

          SectionCard({ title: $r('app.string.ui_ab_what') }) {
            Column({ space: 6 }) {
              Text($r('app.string.ui_ab_what_story')).fontSize(15).fontColor(AppColors.text).lineHeight(22)
              Text($r('app.string.ui_ab_what_local')).fontSize(15).fontColor(AppColors.sub).lineHeight(22)
            }.width('100%').alignItems(HorizontalAlign.Start)
          }

          SectionCard({ title: $r('app.string.ui_ab_cap') }) {
            Column({ space: 8 }) {
              ForEach(ABILITIES, (a: AbilityLine) => {
                Row({ space: 8 }) {
                  Text(a.icon).fontSize(15).width(24)
                  Text(a.text).fontSize(15).fontColor(AppColors.text).layoutWeight(1).lineHeight(22)
                }.width('100%').alignItems(VerticalAlign.Top)
              }, (a: AbilityLine) => a.icon)
            }.width('100%').alignItems(HorizontalAlign.Start)
          }

          SectionCard({ title: $r('app.string.ui_ab_privacy') }) {
            Column({ space: 6 }) {
              Text($r('app.string.ui_ab_local')).fontSize(14).lineHeight(21).fontColor(AppColors.text)
              Text($r('app.string.ui_ab_key'))
                .fontSize(11).fontColor(AppColors.sub).lineHeight(17)
              Text($r('app.string.ui_ab_logs'))
                .fontSize(11).fontColor(AppColors.sub).lineHeight(17)
            }.width('100%').alignItems(HorizontalAlign.Start)
          }

          SectionCard({ title: $r('app.string.ui_ab_notes') }) {
            Column({ space: 12 }) {
              ForEach(this.changes(), (c: ChangeItem, i: number) => {
                if (i > 0) {
                  Divider().color(AppColors.line)
                }
                this.changeBlock(c)
              }, (c: ChangeItem) => c.build)
              Row({ space: 6 }) {
                Text(this.changelogAll ? $r('app.string.ui_bk_fold') : $r('app.string.ui_ab_past'))
                  .fontSize(11).fontColor(AppColors.primary)
                  .onClick(() => {
                    this.changelogAll = !this.changelogAll;
                  })
                Blank()
              }.width('100%').padding({ top: 2 })
            }.width('100%').alignItems(HorizontalAlign.Start)
          }

          if (Modules.has(Part.Update)) {
            SectionCard({ title: $r('app.string.ui_update'), hint: $r('app.string.ui_up_gal') }) {
              Button($r('app.string.ui_up_check'))
                .height(44).fontSize(15).width('100%')
                .backgroundColor(AppColors.action).fontColor(AppColors.onAction)
                .onClick(() => { this.navigation.next('UpdatePage'); })
            }
          }

          SectionCard({ title: $r('app.string.ui_feedback'), hint: this.crashCount > 0 ?
            UiLanguage.text($r('app.string.ui_ab_crashes'), [String(this.crashCount)]) : $r('app.string.ui_ab_none') }) {
            Column({ space: 8 }) {
              if (this.unreadCrash) {
                Text($r('app.string.ui_ab_recent'))
                  .fontSize(11).fontColor(AppColors.danger).width('100%')
              }
              if (Modules.has(Part.Feedback)) {
                Button($r('app.string.ui_feedback')).height(44).fontSize(15).width('100%')
                  .backgroundColor(AppColors.action).fontColor(AppColors.onAction).onClick(() => {
                    this.navigation.next('FeedbackPage', this.unreadCrash ? 'crash' : 'settings');
                  })
              }
              Button(this.busy ? $r('app.string.ui_ab_exporting') : $r('app.string.ui_ab_export'))
                .height(34).fontSize(12).width('100%')
                .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(17)
                .onClick(() => {
                  this.exportDiag();
                })
              Button($r('app.string.ui_ab_env')).height(32).fontSize(11)
                .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).borderRadius(16)
                .onClick(() => {
                  this.copyEnv();
                })
              Text($r('app.string.ui_ab_intro'))
                .fontSize(10).fontColor(AppColors.faint).width('100%')
            }.width('100%').alignItems(HorizontalAlign.Start)
          }

          SectionCard({ title: $r('app.string.ui_ab_project') }) {
            Column({ space: 6 }) {
              Text($r('app.string.ui_ab_github'))
                .fontSize(11).fontColor(AppColors.sub).lineHeight(17)
              Row({ space: 8 }) {
                Text(HOMEPAGE_URL.replace('https://', '')).fontSize(12).fontColor(AppColors.primary)
                  .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .onClick(() => {
                    this.openUrl(HOMEPAGE_URL);
                  })
                Text($r('app.string.ui_ab_visit')).fontSize(11).fontColor(AppColors.primary)
                  .onClick(() => {
                    this.openUrl(HOMEPAGE_URL);
                  })
              }.width('100%')
            }.width('100%').alignItems(HorizontalAlign.Start)
          }

          Text($r('app.string.ui_settings_guide')).fontSize(14).fontColor(AppColors.primary)
            .padding(10).width('100%').textAlign(TextAlign.Center)
            .onClick(() => {
              AppStorage.setOrCreate<boolean>('showOnboarding', true);
              this.navigation.close();
            })
          if (this.msg !== '') {
            Text(this.msg).fontSize(10).fontColor(AppColors.primary).width('100%')
              .padding({ left: 4, right: 4 })
          }
          Text($r('app.string.ui_ab_hmos')).fontSize(10).fontColor(AppColors.faint)
            .width('100%').textAlign(TextAlign.Center).padding({ top: 6, bottom: 20 })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: this.bottomPad })
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Auto)
    }
    .width('100%').height('100%')
    .backgroundColor(AppColors.bg)
    .alignItems(HorizontalAlign.Start)
  }
}
