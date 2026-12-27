import { common } from '@kit.AbilityKit';
import { SettingsTabs } from '../../common/SettingsTabs';
import { AppColors, SectionCard } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AppFlags, Settings } from '../../core/Settings';
import { Backup } from '../../core/Backup';
import { BackupCatalog } from '../../core/backup/BackupCatalog';
import { LocalSecrets } from '../../core/LocalSecrets';
import { Nutstore } from '../../core/Nutstore';

@Component
export struct BackupAction {
  @Prop title: ResourceStr = '';
  @Prop detail: ResourceStr = '';
  @Prop action: ResourceStr = '';
  onTap: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(this.title).width('100%').fontColor(AppColors.text).fontSize(15).fontWeight(500)
        if (this.detail !== '') {
          Text(this.detail).width('100%').fontColor(AppColors.sub).fontSize(12).lineHeight(18)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text(this.action).fontSize(13).fontWeight(500).fontColor(AppColors.primary)
        .textAlign(TextAlign.Center).constraintSize({ maxWidth: '38%' })
        .backgroundColor(AppColors.cardSoft).borderRadius(18)
        .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    }.width('100%').constraintSize({ minHeight: 44 }).onClick(this.onTap)
  }
}

@Component
export struct BackupPasswordForm {
  @Link encrypted: boolean;
  @Link locked: boolean;
  @State editing: boolean = false;
  @State disabling: boolean = false;
  @State first: string = '';
  @State repeat: string = '';
  @State message: string = '';
  @State saving: boolean = false;

  private clear(): void {
    this.first = '';
    this.repeat = '';
    this.editing = false;
    this.disabling = false;
    this.message = '';
  }

  private async save(): Promise<void> {
    if (this.saving) return;
    if (Backup.busy()) {
      this.message = UiLanguage.text($r('app.string.ui_bk_wait'));
      return;
    }
    if (!this.disabling && (!this.first.trim() || this.first !== this.repeat)) {
      this.message = UiLanguage.text($r('app.string.ui_bk_unequal'));
      return;
    }
    this.saving = true;
    const success = await Settings.saveBackupPassphrase(getContext() as common.UIAbilityContext,
      this.disabling ? '' : this.first);
    this.saving = false;
    if (!success) {
      this.message = UiLanguage.text($r('app.string.ui_bk_lock_error'));
      return;
    }
    this.locked = false;
    this.encrypted = AppFlags.backupPassphrase.length > 0;
    this.clear();
    if (this.encrypted) this.message = UiLanguage.text($r('app.string.ui_bk_future'));
  }

  build() {
    SectionCard({ title: $r('app.string.ui_bk_lock_title'),
      hint: this.locked ? '' : (this.encrypted ? $r('app.string.ui_bk_locked') : $r('app.string.ui_bk_plain')) }) {
      Text(this.locked ? $r('app.string.ui_bk_locked_out') :
        (this.encrypted || this.editing ? $r('app.string.ui_bk_lock_help') : $r('app.string.ui_bk_unlock_help')))
        .fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
      if (this.editing) {
        TextInput({ placeholder: $r('app.string.ui_bk_new'), text: this.first })
          .type(InputType.Password).fontSize(15).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
          .onChange((value: string) => { this.first = value; })
        TextInput({ placeholder: $r('app.string.ui_bk_repeat'), text: this.repeat })
          .type(InputType.Password).fontSize(15).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
          .onChange((value: string) => { this.repeat = value; })
      }
      if (this.disabling) {
        Text($r('app.string.ui_bk_stop_help')).fontSize(13).lineHeight(19).fontColor(AppColors.danger).width('100%')
      }
      if (this.message.length > 0) {
        Text(this.message).fontSize(13).width('100%').fontColor(AppColors.sub)
      }
      if (this.editing || this.disabling) {
        Row({ space: 12 }) {
          Button($r('app.string.ui_cancel')).fontColor(AppColors.sub).backgroundColor(AppColors.cardSoft)
            .layoutWeight(1).fontSize(14).onClick(() => { this.clear(); })
          Button(this.disabling ? $r('app.string.ui_bk_stop') : $r('app.string.ui_save'))
            .layoutWeight(1).fontSize(14).fontColor(AppColors.onAccent)
            .backgroundColor(this.disabling ? AppColors.danger : AppColors.primary).onClick(() => { this.save(); })
        }.width('100%').enabled(!this.saving)
      } else {
        Row({ space: 10 }) {
          Button(this.encrypted ? $r('app.string.ui_bk_change') : $r('app.string.ui_bk_set'))
            .fontSize(14).fontColor(AppColors.primary).backgroundColor(AppColors.cardSoft).layoutWeight(1)
            .onClick(() => { this.clear(); this.editing = true; })
          if (this.encrypted) {
            Button($r('app.string.ui_bk_stop')).fontSize(14).fontColor(AppColors.danger).layoutWeight(1)
              .backgroundColor(AppColors.cardSoft).onClick(() => { this.clear(); this.disabling = true; })
          }
        }.width('100%')
      }
    }
  }
}

@Component
export struct BackupSchedule {
  @Prop connected: boolean = false;
  @Prop @Watch('refresh') cloud: boolean = false;
  @Prop @Watch('refresh') revision: number = 0;
  restore: () => void = () => {};
  @State auto: boolean = false;

  aboutToAppear(): void { this.refresh(); }

  private refresh(): void {
    this.auto = this.cloud ? AppFlags.cloudBackup : AppFlags.autoBackup;
    this.at = AppFlags.autoBackupAt;
    this.keep = AppFlags.backupKeep;
  }
  @State at: string = AppFlags.autoBackupAt;
  @State keep: number = AppFlags.backupKeep;

  private clock(): void {
    const parts = this.at.split(':');
    TimePickerDialog.show({
      selected: new Date(2000, 0, 1, Number(parts[0]), Number(parts[1])),
      useMilitaryTime: true,
      onAccept: (v: TimePickerResult) => {
        const time = String(v.hour).padStart(2, '0') + ':' + String(v.minute).padStart(2, '0');
        Settings.saveAutoBackupAt(getContext() as common.UIAbilityContext, time);
        this.at = AppFlags.autoBackupAt;
      }
    });
  }

  build() {
    Column({ space: 12 }) {
      SectionCard() {
        Row({ space: 12 }) {
          Text($r('app.string.ui_bk_every_night')).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.auto }).selectedColor(AppColors.primary)
            .enabled(!this.cloud || this.connected || this.auto)
            .onChange((on: boolean) => {
              if (this.cloud) Settings.saveCloudBackup(getContext() as common.UIAbilityContext, on);
              else Settings.saveAutoBackup(getContext() as common.UIAbilityContext, on);
              this.auto = on;
            })
        }.width('100%')
        Text(this.cloud ? $r('app.string.ui_bk_cloud_copy') : $r('app.string.ui_bk_local_auto'))
          .width('100%').fontColor(AppColors.sub).fontSize(12).lineHeight(18)
        if (this.auto) {
          BackupAction({ title: $r('app.string.ui_bk_time'), action: this.at, onTap: () => { this.clock(); } })
        }
        Divider().color(AppColors.line).strokeWidth(0.5)
        BackupAction({ title: this.cloud ? $r('app.string.ui_bk_cloud_restore') : $r('app.string.ui_bk_local_restore'),
          detail: $r('app.string.ui_bk_choose_point'), action: $r('app.string.ui_imp_now'), onTap: this.restore })
          .enabled(!this.cloud || this.connected)
      }
      SectionCard({ title: $r('app.string.ui_bk_keep') }) {
        if (this.cloud) {
          Text($r('app.string.ui_bk_history_cloud_help')).fontSize(13).fontColor(AppColors.sub).width('100%')
        } else {
          Row({ space: 6 }) {
            ForEach([3, 7, 30], (n: number) => {
              Button(UiLanguage.text($r('app.string.ui_bk_keep_n'), [String(n)]))
                .fontSize(13).fontColor(this.keep === n ? AppColors.onSelected : AppColors.sub)
                .backgroundColor(this.keep === n ? AppColors.selected : AppColors.cardSoft)
                .layoutWeight(1).height(36).onClick(() => {
                  Settings.saveBackupKeep(getContext() as common.UIAbilityContext, n);
                  this.keep = AppFlags.backupKeep;
                })
            }, (n: number) => String(n))
          }.width('100%')
        }
        Text($r('app.string.ui_bk_keep_help')).fontSize(12).fontColor(AppColors.sub).lineHeight(18).width('100%')
      }
    }.width('100%')
  }
}

@Component
export struct BackupCloud {
  @Prop connected: boolean = false;
  @State editing: boolean = false;
  @State preset: boolean = true;
  private readonly dav: string = 'https://dav.jianguoyun.com';
  @State url: string = '';
  @State account: string = '';
  @State password: string = '';
  @State hint: string = '';
  @State saved: boolean = false;
  onSaved: () => void = () => {};

  aboutToAppear(): void {
    this.preset = !this.connected || Nutstore.base === this.dav;
  }

  private choosePreset(index: number): void {
    this.preset = index === 0;
    this.editing = true;
    this.hint = '';
    this.password = '';
    const cfg = LocalSecrets.load(getContext() as common.UIAbilityContext).nutstore;
    this.url = this.preset ? this.dav : (cfg.url === this.dav ? '' : cfg.url);
    this.saved = !!cfg.password && cfg.url === this.url;
    this.account = this.saved ? cfg.account : '';
  }

  private toggle(): void {
    this.editing = !this.editing;
    this.password = '';
    this.hint = '';
    if (this.editing) {
      const data = LocalSecrets.load(getContext() as common.UIAbilityContext).nutstore;
      this.preset = !data.url || data.url === this.dav;
      this.url = data.url || this.dav;
      this.account = data.account;
      this.saved = !!data.password;
    }
  }

  private save(): void {
    const ctx = getContext() as common.UIAbilityContext;
    const old = LocalSecrets.load(ctx).nutstore;
    const url = this.url.trim().replace(/\/+$/, '');
    const account = this.account.trim();
    const changed = old.url !== url || old.account !== account;
    const pass = this.password || (changed ? '' : old.password);
    if (Backup.busy()) {
      this.hint = UiLanguage.text($r('app.string.ui_bk_wait'));
      return;
    }
    this.hint = UiLanguage.text($r('app.string.ui_bk_webdav_error'));
    if (!/^https:\/\/[a-zA-Z0-9.-]+(?::[0-9]{1,5})?(?:\/[^@\\?#\s]*)?$/.test(url) ||
      !account || !pass || /[:\r\n]/.test(account)) return;
    try {
      if (changed) BackupCatalog.invalidate(ctx, true);
      if (!LocalSecrets.saveNutstore(ctx, url, account, pass,
        old.memoryRoot || '/dav/Resound-Memory/', old.backupRoot || '/dav/Resound-Backup/')) return;
      if (!Nutstore.reload(ctx)) return;
      if (changed) {
        Settings.saveLastCloudBackupAt(ctx, 0);
        Settings.saveCloudBackup(ctx, false);
        if ((old.url || old.account) && AppFlags.diaryCloudSync) Settings.saveDiaryCloudSync(ctx, false);
      }
      this.toggle();
      this.hint = UiLanguage.text($r('app.string.ui_bk_webdav_done'));
      this.onSaved();
    } catch (_) {
      this.password = '';
    }
  }

  build() {
    SectionCard({ title: $r('app.string.ui_bk_cloud_storage') }) {
      SettingsTabs({ titles: [$r('app.string.ui_bk_nutstore'), $r('app.string.ui_bk_webdav_custom')], selected: this.preset ? 0 : 1,
        onSelect: (index: number) => this.choosePreset(index) })
      BackupAction({ title: this.preset ? $r('app.string.ui_bk_nutstore') : $r('app.string.ui_bk_webdav_custom'),
        detail: this.connected ? Nutstore.base : $r('app.string.ui_bk_webdav_none'),
        action: this.editing ? $r('app.string.ui_cancel') : $r('app.string.ui_bk_edit'),
        onTap: () => { this.toggle(); } })
      if (this.editing) {
        Text($r('app.string.ui_bk_webdav_hint')).fontSize(12).fontColor(AppColors.sub).lineHeight(18).width('100%')
        if (!this.preset) {
          TextInput({ placeholder: $r('app.string.ui_bk_webdav_url'), text: this.url })
          .fontColor(AppColors.text).fontSize(14).backgroundColor(AppColors.cardSoft)
            .onChange((v: string) => { this.url = v; })
        }
        TextInput({ placeholder: $r('app.string.ui_bk_webdav_acct'), text: this.account })
          .fontColor(AppColors.text).fontSize(14).backgroundColor(AppColors.cardSoft)
          .onChange((v: string) => { this.account = v; })
        TextInput({ placeholder: this.saved ? $r('app.string.ui_bk_webdav_saved') : $r('app.string.ui_bk_webdav_pass'),
          text: this.password }).type(InputType.Password)
          .fontColor(AppColors.text).fontSize(14).backgroundColor(AppColors.cardSoft)
          .onChange((v: string) => { this.password = v; })
        Button($r('app.string.ui_save')).fontSize(14).width('100%')
          .fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
          .onClick(() => { this.save(); })
      }
      if (this.hint) {
        Text(this.hint).fontSize(12).fontColor(AppColors.sub).lineHeight(18).width('100%')
      }
    }
  }
}
