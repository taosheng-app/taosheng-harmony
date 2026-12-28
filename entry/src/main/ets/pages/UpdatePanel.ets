import { common } from '@kit.AbilityKit';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { BuildInfo } from '../core/BuildInfo';
import { AppUpdates } from '../core/update/AppUpdates';
import { emptyUpdate, UpdateCheck, UpdateState } from '../core/update/UpdatePolicy';
import { UiLanguage } from '../i18n/UiLanguage';

function stateText(state: UpdateState): Resource {
  switch (state) {
    case UpdateState.Idle: return $r('app.string.ui_up_manual');
    case UpdateState.Available: return $r('app.string.ui_up_ready');
    case UpdateState.Current: return $r('app.string.ui_up_current');
    case UpdateState.Offline: return $r('app.string.ui_up_network');
    case UpdateState.Foreground: return $r('app.string.ui_up_foreground');
    case UpdateState.Consent: return $r('app.string.ui_up_privacy');
    case UpdateState.Throttled: return $r('app.string.ui_up_busy');
    case UpdateState.Unsupported: return $r('app.string.ui_up_missing');
    case UpdateState.DialogShown: return $r('app.string.ui_up_opened');
    case UpdateState.DialogFailed: return $r('app.string.ui_up_dialog_error');
    default: return $r('app.string.ui_up_failed');
  }
}

function checkDate(at: number): string {
  const d = new Date(at);
  return String(d.getFullYear()) + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' +
    String(d.getDate()).padStart(2, '0') + ' ' + String(d.getHours()).padStart(2, '0') + ':' +
    String(d.getMinutes()).padStart(2, '0');
}

@Component
export struct UpdatePanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  @State check: UpdateCheck = emptyUpdate();
  @State dialog: UpdateState = UpdateState.Idle;
  @State automatic: boolean = false;
  @State checking: boolean = false;
  @State opening: boolean = false;
  @State saving: boolean = false;
  @State saveError: boolean = false;

  aboutToAppear(): void {
    this.automatic = AppUpdates.enabled(this.ctx);
    this.check = AppUpdates.last(this.ctx);
    if (this.automatic) this.refresh(false);
  }

  private async refresh(manual: boolean): Promise<void> {
    if (this.checking || this.opening) return;
    this.checking = true;
    this.dialog = UpdateState.Idle;
    try {
      this.check = await AppUpdates.check(this.ctx, manual);
    } finally {
      this.checking = false;
    }
  }

  private async open(): Promise<void> {
    if (this.checking || this.opening || this.check.state !== UpdateState.Available) return;
    this.opening = true;
    try {
      this.dialog = await AppUpdates.show(this.ctx);
    } finally {
      this.opening = false;
    }
  }

  private async toggle(value: boolean): Promise<void> {
    if (this.saving || this.automatic === value) return;
    this.saving = true;
    this.automatic = value;
    this.saveError = !await AppUpdates.enable(this.ctx, value);
    this.automatic = AppUpdates.enabled(this.ctx);
    this.saving = false;
    if (this.automatic && !this.saveError) this.refresh(false);
  }

  @Builder
  note(text: Resource) {
    Row({ space: 8 }) {
      Text('·').fontSize(16).fontColor(AppColors.primary)
      Text(text).fontSize(14).fontColor(AppColors.sub).lineHeight(21).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      SettingsBar({ inset: true, title: UiLanguage.text($r('app.string.ui_update')), onBack: () => { this.navigation.close(); } })
      Scroll() {
        Column({ space: AppMetrics.gap }) {
          SectionCard({ title: UiLanguage.text($r('app.string.ui_up_version'),
            [BuildInfo.version(), String(BuildInfo.versionCode())]) }) {
            Column({ space: 10 }) {
              Text(this.checking ? $r('app.string.ui_up_checking') : stateText(this.check.state))
                .fontSize(14).lineHeight(21).fontColor(this.check.state === UpdateState.Available ?
                  AppColors.primary : AppColors.sub).width('100%')
              if (this.check.checkedAt > 0 && !this.checking) {
                Text(UiLanguage.text($r('app.string.ui_imp_folder_when'), [checkDate(this.check.checkedAt)]))
                  .width('100%').fontSize(12).fontColor(AppColors.faint)
              }
              if (this.check.state === UpdateState.Available && !this.checking) {
                Text($r('app.string.ui_up_user')).fontColor(AppColors.sub).fontSize(13).lineHeight(20).width('100%')
                Button(this.opening ? $r('app.string.ui_up_opening') : $r('app.string.ui_up_open')).width('100%')
                  .height(46).fontSize(15).fontColor(AppColors.onAction).backgroundColor(AppColors.action)
                  .enabled(!this.opening).onClick(() => { this.open(); })
                if (this.dialog !== UpdateState.Idle) {
                  Text(stateText(this.dialog)).fontColor(this.dialog === UpdateState.DialogShown ? AppColors.sub :
                    AppColors.danger).fontSize(13).lineHeight(19).width('100%')
                }
              }
              Button($r('app.string.ui_up_check')).width('100%').height(44).fontSize(15)
                .backgroundColor(this.check.state === UpdateState.Available ? AppColors.fill : AppColors.action)
                .fontColor(this.check.state === UpdateState.Available ? AppColors.text : AppColors.onAction)
                .enabled(!this.opening && !this.checking).onClick(() => { this.refresh(true); })
            }.width('100%')
          }
          SectionCard() {
            Row({ space: 12 }) {
              Column({ space: 5 }) {
                Text($r('app.string.ui_up_auto')).fontSize(15).fontColor(AppColors.text).width('100%')
                Text(this.automatic ? $r('app.string.ui_up_auto_on') : $r('app.string.ui_up_auto_off'))
                  .fontSize(13).fontColor(AppColors.sub).lineHeight(20).width('100%')
                if (this.saveError) {
                  Text($r('app.string.ui_up_save_error')).fontSize(13).fontColor(AppColors.danger).width('100%')
                }
              }.layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.automatic }).selectedColor(AppColors.primary)
                .accessibilityText(UiLanguage.text($r('app.string.ui_up_auto'))).enabled(!this.saving)
                .onChange((value: boolean) => { this.toggle(value); })
            }.width('100%')
          }
          SectionCard({ title: $r('app.string.ui_up_notes'), hint: BuildInfo.version() }) {
            Column({ space: 8 }) {
              this.note($r('app.string.ui_up_note1'))
              this.note($r('app.string.ui_up_note2'))
              this.note($r('app.string.ui_up_note3'))
            }.width('100%')
          }
        }.width('100%').padding({ bottom: 32 + this.bottomPad })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 16, right: 16 }).backgroundColor(AppColors.bg)
  }
}
