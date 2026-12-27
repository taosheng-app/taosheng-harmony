import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { SectionCard, AppColors } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { BEAN, SONI, SavedRecorder } from '../../core/devices/Discovery';
import { RecorderHub } from '../../core/devices/RecorderHub';
import { InputEntry } from '../../core/input/InputRules';
import { AudioInputs } from '../../platform/AudioInputs';
import { allAllowed, requestPermissions } from '../../platform/Permission';

function inputTitle(key: string, name: string): string {
  if (key === 'phone') return UiLanguage.text($r('app.string.ui_in_phone'));
  if (name) return name;
  switch (key) {
    case 'usb': return UiLanguage.text($r('app.string.ui_in_usb'));
    case 'wired': return UiLanguage.text($r('app.string.ui_in_wired'));
    case 'other': return UiLanguage.text($r('app.string.ui_in_other'));
    default: return UiLanguage.text($r('app.string.ui_in_bt'));
  }
}

@Component
export struct InputSection {
  @StorageProp('inputRevision') @Watch('sync') revision: number = 0;
  @StorageProp('cardRevision') @Watch('sync') cardRevision: number = 0;
  @State private recorders: SavedRecorder[] = [];
  @State private deviceState: string = '';
  private hub: RecorderHub = RecorderHub.use(getContext() as common.UIAbilityContext);
  @State private entries: InputEntry[] = [];
  @State private choice: string = 'auto';
  @State private using: string = '';
  @State private actual: string = '';
  @State private manage: boolean = false;
  @State private failed: boolean = false;
  @State private locked: boolean = false;
  @State private connected: string[] = [];
  @State private authorized: boolean = false;
  @State private removable: boolean = false;

  aboutToAppear(): void {
    AudioInputs.start(getContext(this) as common.UIAbilityContext);
    AudioInputs.refresh();
    this.sync();
  }

  private sync(): void {
    this.entries = AudioInputs.entries();
    this.deviceState = this.hub.view.liveState;
    this.recorders = this.hub.view.remembered.filter((row: SavedRecorder) => row.kind === BEAN || row.kind === SONI);
    this.choice = AudioInputs.choice;
    this.actual = AudioInputs.actual;
    this.locked = AudioInputs.readOnly;
    this.failed = AudioInputs.unavailable;
    this.using = this.actual ? UiLanguage.text($r('app.string.ui_in_using'), [inputTitle(this.actual, AudioInputs.actualName)]) :
      UiLanguage.text($r('app.string.ui_in_none'));
    this.connected = this.entries.filter((e: InputEntry): boolean => AudioInputs.connected(e.key))
      .map((e: InputEntry): string => e.key);
    this.removable = this.entries.some((e: InputEntry): boolean => this.forgettable(e.key));
    if (!this.removable || this.choice !== 'auto') this.manage = false;
    this.authorized = allAllowed(['ohos.permission.ACCESS_BLUETOOTH']);
  }

  private forgettable(key: string): boolean {
    return key.startsWith('bt:') && this.actual !== 'bt' && key !== this.actual && !this.connected.includes(key);
  }

  private change(key: string, action: string): void {
    if (!AudioInputs.change(key, action)) promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_in_remove_failed')) });
    else if (action === 'select') this.hub.preference();
    this.sync();
  }

  private select(key: string): void {
    if (key === this.choice) return;
    const row = this.recorders.find((item: SavedRecorder) => key === 'card:' + item.id);
    if (!row || row.kind !== SONI) {
      this.change(key, 'select');
      return;
    }
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_lc_choose'), [row.name]),
      message: UiLanguage.text($r('app.string.ui_lc_ask')),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_lc_ok'), action: () => {
        if (this.recorders.some((item: SavedRecorder) => item.id === row.id)) this.change(key, 'select');
      } }
    });
  }

  private remove(entry: InputEntry): void {
    AlertDialog.show({
      title: UiLanguage.text($r('app.string.ui_in_remove_title'), [inputTitle(entry.key, entry.name)]),
      message: UiLanguage.text($r('app.string.ui_in_remove_info')),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_imp_remove'), fontColor: AppColors.danger, action: () => this.change(entry.key, 'forget') }
    });
  }

  private async authorize(): Promise<void> {
    try {
      if (!await requestPermissions(['ohos.permission.ACCESS_BLUETOOTH'])) {
        promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_in_denied')) });
      }
    } catch (_) {
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_in_denied')) });
    }
    await AudioInputs.refresh();
    this.sync();
  }

  @Builder
  option(key: string, title: string, hint: string) {
    Row({ space: 12 }) {
      Text(this.choice === key ? '●' : '○').fontSize(19)
        .fontColor(this.choice === key ? AppColors.primary : AppColors.sub)
      Column({ space: 4 }) {
        Text(title).fontSize(15).fontColor(AppColors.text).fontWeight(500)
        Text(hint).fontSize(12).fontColor(AppColors.sub).lineHeight(18)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ top: 5, bottom: 5 })
      .accessibilityGroup(true).accessibilitySelected(this.choice === key)
      .onClick(() => this.select(key))
  }

  @Builder
  line(entry: InputEntry, index: number) {
    Row({ space: 8 }) {
      Text(String(index + 1)).fontSize(13).fontColor(AppColors.faint).width(16)
      Column({ space: 2 }) {
        Text(inputTitle(entry.key, entry.name)).fontSize(14).fontColor(AppColors.text)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.actual === entry.key ? $r('app.string.ui_in_active') : this.connected.includes(entry.key) ?
          $r('app.string.ui_of_ready') : $r('app.string.ui_in_offline')).fontSize(11)
          .fontColor(this.actual === entry.key ? AppColors.primary : AppColors.sub)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.manage && this.forgettable(entry.key)) {
        Button($r('app.string.ui_imp_remove')).fontSize(12).height(36).fontColor(AppColors.danger).backgroundColor(AppColors.fill)
          .onClick(() => this.remove(entry))
      } else {
        if (index > 0) {
          Text('↑').fontSize(17).width(36).height(40).textAlign(TextAlign.Center).fontColor(AppColors.primary)
            .accessibilityText($r('app.string.ui_provider_priority')).onClick(() => this.change(entry.key, 'up'))
        }
        Toggle({ type: ToggleType.Switch, isOn: entry.enabled }).selectedColor(AppColors.primary)
          .enabled(!this.locked).accessibilityText(inputTitle(entry.key, entry.name))
          .onChange((on: boolean) => { if (on !== entry.enabled) this.change(entry.key, 'toggle'); })
      }
    }.width('100%').constraintSize({ minHeight: 48 })
  }

  build() {
    SectionCard({ title: $r('app.string.ui_in_title'), hint: this.using, stacked: true }) {
      this.option('auto', UiLanguage.text($r('app.string.ui_mode_auto')), UiLanguage.text($r('app.string.ui_in_auto_tip')))
      Divider().color(AppColors.line)
      this.option('phone', UiLanguage.text($r('app.string.ui_in_only')), UiLanguage.text($r('app.string.ui_in_only_tip')))
      ForEach(this.recorders, (row: SavedRecorder) => {
        Divider().color(AppColors.line)
        this.option('card:' + row.id, UiLanguage.text(row.kind === SONI ? $r('app.string.ui_lc_test') : $r('app.string.ui_in_choose'), [row.name]),
          row.kind === SONI ? UiLanguage.text($r('app.string.ui_lc_soni')) : UiLanguage.text($r('app.string.ui_lc_bean')))
      }, (row: SavedRecorder) => row.id + '/' + row.name)
      if (this.deviceState === 'unconfirmed') {
        Text($r('app.string.ui_lc_unknown')).fontSize(13).lineHeight(18).fontColor(AppColors.danger).width('100%')
      } else if (this.choice.startsWith('card:') && this.deviceState) {
        Text(this.deviceState === 'active' ? $r('app.string.ui_lc_live') : this.deviceState === 'held' ? $r('app.string.ui_lc_paused') :
          this.deviceState === 'lost' ? $r('app.string.ui_lc_lost') : $r('app.string.ui_lc_wait'))
          .fontSize(13).lineHeight(18).fontColor(this.deviceState === 'active' ? AppColors.primary : AppColors.sub)
          .width('100%')
      }
      if (this.choice === 'auto') {
        Row() {
          Text($r('app.string.ui_in_pref')).fontSize(13).fontWeight(500).fontColor(AppColors.sub).layoutWeight(1)
          if (this.removable) {
            Text(this.manage ? $r('app.string.ui_done') : $r('app.string.ui_in_man')).fontSize(14).height(38).fontColor(AppColors.primary)
              .onClick(() => { this.manage = !this.manage; })
          }
        }.width('100%')
        ForEach(this.entries, (entry: InputEntry, i: number) => {
          this.line(entry, i)
        }, (entry: InputEntry, i: number) => i + '/' + entry.key + '/' + entry.enabled + '/' + entry.name)
        Row({ space: 8 }) {
          Text(String(this.entries.length + 1)).fontSize(13).fontColor(AppColors.faint).width(16)
          Text($r('app.string.ui_in_phone')).fontSize(14).fontColor(AppColors.text).layoutWeight(1)
          if (this.actual === 'phone') {
            Text($r('app.string.ui_in_active')).fontSize(12).fontColor(AppColors.primary)
          }
        }.width('100%').height(40)
        if (!this.authorized) {
          Text($r('app.string.ui_in_bt_note')).fontSize(12).lineHeight(18).fontColor(AppColors.sub)
          Button($r('app.string.ui_in_auth')).height(38).fontSize(13).backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
            .onClick(() => { this.authorize(); })
        }
      }
      if (this.locked || this.failed) {
        Text(this.locked ? $r('app.string.ui_in_readonly') : $r('app.string.ui_in_unavailable')).fontSize(13).fontColor(AppColors.danger)
          .onClick(() => { AudioInputs.refresh(); })
      } else if (this.actual && !this.choice.startsWith('card:')) {
        Text($r('app.string.ui_in_fallback')).fontSize(12).lineHeight(18).fontColor(AppColors.sub)
      }
    }
  }
}
