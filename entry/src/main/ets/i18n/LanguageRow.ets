import { common } from '@kit.AbilityKit';
import { AppColors } from '../common/AppUi';
import { AppMotion } from '../common/AppMotion';
import { SettingsGlyph, SettingsIcon, SettingsTints } from '../common/SettingsIcons';
import { SYSTEM_LANGUAGE, UI_LANGUAGES, UiLanguageOption } from './LocaleCatalog';
import { UiLanguage } from './UiLanguage';

/** 名称始终用该语言本身书写，便于选错语言后找回。引导和设置共用。 */
@Component
export struct LanguageRow {
  @Prop compact: boolean = false;
  @StorageProp('uiPreference') preference: string = SYSTEM_LANGUAGE;
  @State expanded: boolean = false;
  @State failed: boolean = false;

  private current(): ResourceStr {
    const option: UiLanguageOption | undefined = UI_LANGUAGES.find((item: UiLanguageOption) =>
      item.tag === this.preference);
    return option ? option.name : $r('app.string.ui_language_system');
  }

  @Builder
  option(tag: string, name: ResourceStr) {
    Row() {
      Text(name).fontSize(15).fontColor(this.preference === tag ? AppColors.primary : AppColors.text)
        .layoutWeight(1)
      Text(this.preference === tag ? '✓' : '').fontSize(17).fontColor(AppColors.primary)
    }
    .width('100%').constraintSize({ minHeight: 46 }).padding({ left: this.compact ? 12 : 54, right: 18 })
    .clickEffect(AppMotion.press())
    .onClick(() => {
      this.failed = !UiLanguage.select(getContext() as common.UIAbilityContext, tag);
      if (!this.failed) {
        this.expanded = false;
      }
    })
  }

  build() {
    Column() {
      Row() {
        SettingsIcon({ glyph: SettingsGlyph.Globe, tint: SettingsTints.push, iconSize: this.compact ? 21 : 28 })
        Text($r('app.string.ui_language')).fontSize(this.compact ? 13 : 15)
          .fontColor(this.compact ? AppColors.sub : AppColors.text)
          .margin({ left: this.compact ? 8 : 12 })
        Text(this.current()).fontSize(13).fontColor(AppColors.faint)
          .textAlign(TextAlign.End).layoutWeight(1).margin({ left: 10 })
        Text(this.expanded ? '⌃' : '⌄').fontSize(16).fontColor(AppColors.faint).margin({ left: 8 })
      }
      .width('100%').constraintSize({ minHeight: 50 })
      .padding({ left: this.compact ? 0 : 14, right: this.compact ? 0 : 16 })
      .clickEffect(AppMotion.press())
      .onClick(() => {
        this.expanded = !this.expanded;
        this.failed = false;
      })
      if (this.expanded) {
        this.option(SYSTEM_LANGUAGE, $r('app.string.ui_language_system'))
        ForEach(UI_LANGUAGES, (lang: UiLanguageOption) => {
          this.option(lang.tag, lang.name)
        }, (lang: UiLanguageOption) => lang.tag)
        Text(this.failed ? $r('app.string.ui_language_error') : $r('app.string.ui_language_help'))
          .width('100%').fontSize(12).lineHeight(17).fontColor(this.failed ? AppColors.danger : AppColors.sub)
          .padding({ left: this.compact ? 12 : 54, right: 16, bottom: 14 })
      }
      if (!this.compact) {
        Divider().color(AppColors.line).strokeWidth(0.5).margin({ left: 54 })
      }
    }.width('100%').margin({ bottom: this.compact ? 10 : 0 })
  }
}
