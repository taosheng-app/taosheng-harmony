import { LengthMetrics } from '@kit.ArkUI';
import { Modules, Part } from '../core/modules/Modules';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { CompactSegments } from '../common/SettingsTabs';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { Backup } from '../core/Backup';
import { BackupEntry, BackupHistory } from '../core/BackupHistory';
import { RestorePending } from '../core/RestorePending';
import { removeSession, RestorePreview } from '../core/backup/RestorePreview';
import { CloudProfiles } from '../core/backup/CloudProfile';
import { Settings, AppFlags } from '../core/Settings';
import { AppRestart } from '../core/AppRestart';
import { coopTick } from '../core/Coop';
import { UiLanguage } from '../i18n/UiLanguage';
import { BackupFolderCard } from '../features/backup/BackupFolderCard';
import { BackupLocation } from '../core/backup/BackupLocation';
import { FolderArchive } from '../core/backup/FolderArchive';
import { BackupCloud } from '../features/backup/BackupCloud';
import { BackupAction, BackupPasswordForm, BackupSchedule } from '../features/backup/BackupOptions';
import { RestoreDetails, restoreIssue } from '../features/backup/RestoreDetails';

@Component
export struct BackupPanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  private ctx: common.UIAbilityContext = getContext() as common.UIAbilityContext;
  private alive: boolean = false;
  private source: string = '';
  private picked: string = '';
  private verifiedPassword: string = '';
  private preview?: RestorePreview;
  private remoteRevision: number = 0;
  @State entries: BackupEntry[] = [];
  @State count: number = 6;
  @State busy: boolean = false;
  @State message: string = '';
  @State status: string = '';
  @State encrypted: boolean = false;
  @State locked: boolean = true;
  @State connected: boolean = false;
  @State last: number = 0;
  @State cloud: boolean = false;
  @State folder: string = '';
  @State versions: BackupEntry[] = [];
  @State revision: number = 0;
  private listScroller: Scroller = new Scroller();
  @State @Watch('overlayChanged') panel: string = '';

  private overlayChanged(): void {
    this.navigation.overlay(this.panel !== '');
  }
  @State dialog: string = '';
  @State portable: boolean = true;
  @State pass: string = '';
  @State remember: boolean = false;
  @State secrets: boolean = false;
  @State confirm: boolean = false;
  @State pending: boolean = false;
  @State restarting: boolean = false;

  aboutToAppear(): void {
    this.navigation.back = (): boolean => this.handleBack();
    this.alive = true;
    this.navigation.show = (): void => { if (!this.busy && !this.panel) this.refresh(); };
    Settings.loadBackupPassword(this.ctx);
    this.locked = AppFlags.backupLocked;
    this.encrypted = !!AppFlags.backupPassphrase;
    this.pending = RestorePending.hasPending(this.ctx);
    if (this.pending) this.panel = 'restart';
    const result = RestorePending.lastRestoreStatus(this.ctx);
    if (result.kind === 'done') {
      this.status = UiLanguage.text($r('app.string.ui_bk_restore_done'),
        [BackupHistory.stamp(result.at), String(result.applied)]);
    } else if (result.kind === 'failed') {
      this.status = UiLanguage.text($r('app.string.ui_bk_restore_failed'));
    }
    this.refresh();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.remoteRevision++;
    if (!this.busy) this.reset();
  }

  private refresh(): void {
    this.connected = this.cloud && !!new CloudProfiles(this.ctx).profile();
    try { this.folder = BackupLocation.current(this.ctx); }
    catch (_) { this.folder = ''; this.message = UiLanguage.text($r('app.string.ui_bf_issue')); }
    this.entries = this.cloud ? (this.connected ? BackupHistory.readIndex(this.ctx) : []) : BackupHistory.listLocal(this.ctx);
    this.last = this.cloud ? (this.connected ? AppFlags.lastCloudBackupAt : 0) : AppFlags.lastBackupAt;
    if (this.entries.length > 0 && this.entries[0].at > this.last) this.last = this.entries[0].at;
  }

  private chooseDestination(cloud: boolean): void {
    if (this.busy || this.panel !== '' || this.cloud === cloud) return;
    this.cloud = cloud;
    this.message = '';
    this.count = 6;
    this.revision++;
    this.refresh();
    this.listScroller.scrollEdge(Edge.Top);
  }

  private async pull(): Promise<void> {
    if (!this.connected || this.busy) return;
    const revision = ++this.remoteRevision;
    this.busy = true;
    try {
      const n = await BackupHistory.pullIndex(this.ctx);
      if (!this.alive || revision !== this.remoteRevision) return;
      this.refresh();
      this.message = n < 0 ? UiLanguage.text($r('app.string.ui_bk_webdav_fail')) : '';
    } catch (_) {
      this.message = UiLanguage.text($r('app.string.ui_bk_webdav_fail'));
    } finally {
      this.busy = false;
    }
  }

  private async run(): Promise<void> {
    if (this.busy || this.pending || this.locked) return;
    this.busy = true;
    this.message = UiLanguage.text($r('app.string.ui_bk_work'));
    try {
      await coopTick();
      const result = await Backup.run(this.ctx, this.cloud);
      if (result.folderIssue) {
        this.message = UiLanguage.text($r('app.string.ui_bf_missing'));
      } else if (result.ok && !this.cloud && result.folderSaved) {
        this.message = UiLanguage.text($r('app.string.ui_bf_success'));
      } else if (!result.ok) {
        this.message = UiLanguage.text(result.bytes > 0 ? $r('app.string.ui_bk_local_only') :
          $r('app.string.ui_bk_failed'));
      } else if (result.unchanged) {
        this.message = UiLanguage.text($r('app.string.ui_bk_unchanged'));
      } else {
        this.message = UiLanguage.text(result.remotePath ? $r('app.string.ui_bk_cloud_done') :
          $r('app.string.ui_bk_local_done'), [BackupHistory.human(result.bytes)]);
      }
      this.refresh();
    } catch (_) {
      this.message = UiLanguage.text($r('app.string.ui_bk_failed'));
    } finally {
      this.busy = false;
    }
  }

  private requestExport(portable: boolean): void {
    if (this.busy || this.pending || this.locked) return;
    this.portable = portable;
    if (this.encrypted) this.saveFile();
    else this.panel = 'export';
  }

  private async saveFile(): Promise<void> {
    if (this.busy || this.locked) return;
    this.panel = '';
    this.busy = true;
    this.message = '';
    const date = BackupHistory.stamp(Date.now()).substring(0, 10);
    const name = (this.portable ? 'resound-' : 'resound-harmony-') + date +
      (!this.portable && this.encrypted ? '.zip.enc' : '.zip');
    try {
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [name];
      const target = new picker.DocumentViewPicker(this.ctx);
      const uris = await target.save(opts);
      if (!this.alive || !uris[0]) return;
      this.message = UiLanguage.text($r('app.string.ui_bk_work_export'));
      await coopTick();
      const result = await Backup.exportPackage(this.ctx, uris[0], this.portable);
      this.message = result.ok ? UiLanguage.text($r('app.string.ui_bk_export_done'),
        [name, BackupHistory.human(result.bytes)]) : UiLanguage.text($r('app.string.ui_bk_export_fail'));
    } catch (_) {
      this.message = UiLanguage.text($r('app.string.ui_bk_export_fail'));
    } finally {
      this.busy = false;
    }
  }

  private reset(): void {
    if (this.picked) removeSession(this.ctx, this.picked);
    if (this.preview) removeSession(this.ctx, this.preview.root);
    this.picked = '';
    this.preview = undefined;
    this.source = '';
    this.pass = '';
    this.verifiedPassword = '';
    this.secrets = false;
    this.confirm = false;
    this.remember = false;
    this.dialog = '';
    this.panel = '';
  }

  private async select(name: string = '', portable: boolean = false): Promise<void> {
    if (this.busy || this.pending) return;
    this.reset();
    this.message = '';
    this.busy = true;
    try {
      if (name) {
        this.message = UiLanguage.text($r('app.string.ui_bk_check'));
        this.source = portable ? await BackupHistory.folderCopy(this.ctx, name) :
          await BackupHistory.fetch(this.ctx, name, this.cloud);
        if ((this.cloud || portable) && this.source) this.picked = this.source.substring(0, this.source.lastIndexOf('/'));
      } else {
        const opts = new picker.DocumentSelectOptions();
        opts.maxSelectNumber = 1;
        opts.fileSuffixFilters = ['.zip', '.enc'];
        const pickerView = new picker.DocumentViewPicker(this.ctx);
        const uris = await pickerView.select(opts);
        if (!this.alive || !uris[0]) return;
        this.message = UiLanguage.text($r('app.string.ui_bk_check'));
        this.source = await BackupHistory.copyPickedToLocal(this.ctx, uris[0]);
        this.picked = this.source.substring(0, this.source.lastIndexOf('/'));
      }
      if (!this.source) throw new Error('unavailable');
      await this.inspect();
    } catch (_) {
      this.reset();
      this.message = UiLanguage.text($r('app.string.ui_bk_read_fail'));
    } finally {
      this.busy = false;
      if (!this.alive) this.reset();
    }
  }

  private async inspect(): Promise<void> {
    if (!this.alive || !this.source) return;
    this.dialog = UiLanguage.text($r('app.string.ui_bk_check'));
    this.busy = true;
    try {
      await coopTick();
      const supplied = this.pass.trim();
      const info = await BackupHistory.inspect(this.ctx, this.source, supplied, this.cloud);
      this.message = '';
      if (info.error === 'locked' || info.error === 'password') {
        this.panel = 'unlock';
        this.pass = '';
        this.dialog = restoreIssue(info.error);
      } else if (info.error) {
        this.reset();
        this.message = restoreIssue(info.error);
      } else {
        this.preview = info;
        this.verifiedPassword = info.encrypted && this.remember ? supplied : '';
        this.pass = '';
        this.dialog = '';
        this.panel = 'preview';
        if (this.picked) {
          removeSession(this.ctx, this.picked);
          this.picked = '';
        }
      }
    } finally {
      this.busy = false;
      if (!this.alive) this.reset();
    }
  }

  private async commitRestore(): Promise<void> {
    if (this.busy || !this.preview || this.pending) return;
    if (!this.confirm) {
      this.confirm = true;
      return;
    }
    this.busy = true;
    this.dialog = UiLanguage.text($r('app.string.ui_bk_staging'));
    try {
      const result = await BackupHistory.restore(this.ctx, this.preview, this.secrets);
      if (!result.ok) {
        this.reset();
        this.message = restoreIssue(result.err);
        return;
      }
      const save = this.verifiedPassword;
      this.reset();
      this.pending = true;
      this.panel = 'restart';
      if (save && !await Settings.saveBackupPassphrase(this.ctx, save)) {
        this.dialog = UiLanguage.text($r('app.string.ui_bk_save_later'));
      }
    } finally {
      this.busy = false;
      if (!this.alive) this.reset();
    }
  }

  private restart(): void {
    if (this.restarting || !this.pending) return;
    this.restarting = true;
    if (!AppRestart.restart(this.ctx)) {
      this.restarting = false;
      this.dialog = UiLanguage.text($r('app.string.ui_bk_restart_fail'));
    }
  }

  private handleBack(): boolean {
    if (this.busy || this.restarting) return true;
    if (!this.panel) return false;
    this.reset();
    return true;
  }

  private entryCount(): number {
    return this.panel === 'history' && !this.cloud && this.folder ?
      Math.max(this.entries.length, this.versions.length) : this.entries.length;
  }

  @Builder
  history() {
    SectionCard({ title: $r('app.string.ui_bk_history') }) {
      if (this.cloud && this.connected) {
        BackupAction({ title: $r('app.string.ui_bk_cloud'), action: $r('app.string.ui_refresh'),
          onTap: () => { this.pull(); } })
      }
      if (this.folder && !this.cloud && this.panel === 'history') {
        Text($r('app.string.ui_bf_browse')).fontSize(14).fontWeight(500).fontColor(AppColors.text).width('100%')
        if (!this.versions.length) {
          Text($r('app.string.ui_bk_empty')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        }
        ForEach(this.versions.slice(0, this.count), (item: BackupEntry) => {
          BackupAction({ title: BackupHistory.stamp(item.at),
            detail: UiLanguage.text($r('app.string.ui_bf_zip')) + ' · ' + BackupHistory.human(item.bytes),
            action: $r('app.string.ui_imp_now'), onTap: () => { this.select(item.name, true); } })
          Divider().color(AppColors.line).strokeWidth(0.5)
        }, (item: BackupEntry) => item.name)
        Text($r('app.string.ui_bf_points')).fontSize(14).fontWeight(500).fontColor(AppColors.text).width('100%')
      }
      if (!this.entries.length) {
        Text($r('app.string.ui_bk_empty')).fontColor(AppColors.sub).fontSize(13).width('100%').lineHeight(19)
      }
      ForEach(this.entries.slice(0, this.count), (item: BackupEntry) => {
        BackupAction({ title: item.at ? BackupHistory.stamp(item.at) : item.name,
          detail: UiLanguage.text(item.local ? $r('app.string.ui_bk_local') : $r('app.string.ui_bk_remote')) +
            ' · ' + UiLanguage.text(item.name.startsWith('resound-inc-') ? $r('app.string.ui_bk_inc') :
              $r('app.string.ui_bk_full')) + ' · ' + BackupHistory.human(item.bytes) + ' · ' +
            UiLanguage.text(item.name.endsWith('.enc') ? $r('app.string.ui_bk_locked') : $r('app.string.ui_bk_plain')),
          action: $r('app.string.ui_imp_now'), onTap: () => { this.select(item.name); } })
        Divider().color(AppColors.line).strokeWidth(0.5)
      }, (item: BackupEntry) => item.name + (item.local ? ':local' : ':remote'))
      if (this.entryCount() > 6) {
        Text(this.count < this.entryCount() ? $r('app.string.ui_imp_more') : $r('app.string.ui_bk_fold'))
          .fontSize(14).padding(10).fontColor(AppColors.primary).onClick(() => {
            this.count = this.count < this.entryCount() ? this.count + 12 : 6;
          })
      }
    }
  }

  @Builder
  transfer() {
    SectionCard() {
      Column({ space: 5 }) {
        Row({ space: 6 }) {
          Circle().width(8).height(8).fill(this.last > 0 ? AppColors.success : AppColors.faint)
          Text($r('app.string.ui_bk_recent_title')).fontSize(16).lineHeight(22).fontWeight(600).fontColor(AppColors.text)
        }
        Text(this.last > 0 ? BackupHistory.stamp(this.last) : UiLanguage.text($r('app.string.ui_bk_never')))
          .fontColor(AppColors.sub).fontSize(13).lineHeight(18)
      }.width('100%').alignItems(HorizontalAlign.Start)
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        Button($r('app.string.ui_bk_now')).fontSize(14).fontColor(AppColors.onAccent)
          .backgroundColor(AppColors.primary).height(38).padding({ left: 16, right: 16 }).onClick(() => { this.run(); })
          .enabled(!this.locked && (!this.cloud || this.connected))
        if (!this.cloud) {
          Button($r('app.string.ui_bk_share')).fontSize(14).fontColor(AppColors.primary)
            .backgroundColor(AppColors.primarySoft).height(38).padding({ left: 16, right: 16 })
            .onClick(() => { this.requestExport(true); }).enabled(!this.locked)
        }
      }.width('100%')
      if (this.cloud && !this.connected) {
        Text($r('app.string.ui_bk_cloud_config')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
      }
    }
    if (this.cloud) {
      BackupCloud({ connected: this.connected, onSaved: () => {
        this.revision++;
        this.remoteRevision++;
        this.message = '';
        this.refresh();
      } }).enabled(!this.busy && !this.pending)
    } else {
      BackupFolderCard({ uri: this.folder,
        onSaved: () => { this.message = ''; this.versions = []; this.revision++; this.refresh(); },
        exportFile: () => { this.requestExport(true); } })
    }
    BackupSchedule({ connected: this.connected, cloud: this.cloud, folder: !!this.folder, revision: this.revision,
      restore: () => { this.openHistory(); } })
  }

  private async openHistory(): Promise<void> {
    if (this.busy || this.panel) return;
    if (this.cloud && this.connected) await this.pull();
    if (!this.alive || (this.cloud && this.message !== '')) return;
    this.versions = [];
    if (!this.cloud && this.folder) {
      this.busy = true;
      try {
        const list = await FolderArchive.list(this.ctx);
        if (!this.alive) return;
        const versions: BackupEntry[] = [];
        for (const item of list) {
          versions.push({ name: item.name, at: item.at, bytes: item.bytes, local: true });
        }
        this.versions = versions;
        this.message = '';
      } catch (_) {
        this.message = UiLanguage.text($r('app.string.ui_bf_issue'));
      } finally {
        this.busy = false;
      }
    }
    if (!this.cloud && !this.entries.length && !this.versions.length) {
      this.select();
      return;
    }
    this.panel = 'history';
  }

  @Builder
  options() {
    SectionCard({ title: $r('app.string.ui_bk_more') }) {
      BackupAction({ title: $r('app.string.ui_bk_native'), detail: $r('app.string.ui_bk_native_help'),
        action: $r('app.string.ui_export'), onTap: () => { this.requestExport(false); } })
      Divider().color(AppColors.line).strokeWidth(0.5)
      BackupAction({ title: $r('app.string.ui_bk_audio'), detail: $r('app.string.ui_store_export_hint'),
        action: $r('app.string.ui_export'), onTap: () => { router.pushUrl({ url: 'pages/AudioExportPage' }); } })
      Text($r('app.string.ui_store_open')).fontSize(14).fontColor(AppColors.primary).width('100%').padding(8)
        .onClick(() => { this.navigation.next('StoragePage'); })
    }
  }

  private dialogTitle(): Resource {
    if (this.panel === 'history') return this.cloud ? $r('app.string.ui_bk_cloud_restore') : $r('app.string.ui_bk_local_restore');
    if (this.panel === 'unlock') return $r('app.string.ui_bk_unlock');
    if (this.panel === 'restart') return $r('app.string.ui_bk_ready');
    if (this.panel === 'export') return $r('app.string.ui_bk_plain');
    return $r('app.string.ui_bk_details');
  }

  @Builder
  restoreOverlay() {
    Column() {
      Blank()
      Column({ space: 14 }) {
        Text(this.dialogTitle()).fontSize(19).fontWeight(600).fontColor(AppColors.text).width('100%')
        Scroll() {
          Column({ space: 12 }) {
            if (this.panel === 'history') {
              this.history()
            } else if (this.panel === 'unlock') {
              TextInput({ placeholder: $r('app.string.ui_bk_lock_title'), text: this.pass }).type(InputType.Password)
                .fontColor(AppColors.text).backgroundColor(AppColors.cardSoft).fontSize(15)
                .onChange((value: string) => { this.pass = value; })
              Row({ space: 10 }) {
                Text($r('app.string.ui_bk_remember')).fontSize(13).fontColor(AppColors.sub).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.remember }).selectedColor(AppColors.primary)
                  .onChange((value: boolean) => { this.remember = value; })
              }.width('100%')
            } else if (this.panel === 'preview' && this.preview) {
              RestoreDetails({ data: this.preview, secrets: $secrets })
              if (this.confirm && !this.busy) {
                Text($r('app.string.ui_bk_proceed')).fontSize(15).fontWeight(600).fontColor(AppColors.danger).width('100%')
              }
            } else if (this.panel === 'restart') {
              Text($r('app.string.ui_bk_pending')).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
            } else if (this.panel === 'export') {
              Text($r('app.string.ui_bk_export_warn')).fontSize(14).lineHeight(21).fontColor(AppColors.sub).width('100%')
            }
            if (this.dialog !== '') {
              Text(this.dialog).fontSize(13).fontColor(AppColors.primary).width('100%').lineHeight(19)
            }
          }.width('100%')
        }.width('100%').constraintSize({ maxHeight: '65%' }).scrollBar(BarState.Auto)
        Row({ space: 12 }) {
          Button(this.pending ? $r('app.string.ui_bk_later') : $r('app.string.ui_cancel'))
            .fontSize(14).layoutWeight(1).backgroundColor(AppColors.cardSoft).fontColor(AppColors.sub)
            .onClick(() => { this.reset(); })
          if (this.panel === 'unlock') {
            Button($r('app.string.ui_imp_now')).fontSize(14).layoutWeight(1).fontColor(AppColors.onAccent)
              .backgroundColor(AppColors.primary).enabled(!!this.pass.trim()).onClick(() => { this.inspect(); })
          } else if (this.panel === 'restart') {
            Button(this.restarting ? $r('app.string.ui_bk_restart_busy') : $r('app.string.ui_bk_restart'))
              .fontSize(14).layoutWeight(1).fontColor(AppColors.onAccent)
              .backgroundColor(AppColors.primary).onClick(() => { this.restart(); })
          } else if (this.panel === 'export') {
            Button($r('app.string.ui_bk_plain_go')).fontSize(14).layoutWeight(1).fontColor(AppColors.onAccent)
              .backgroundColor(AppColors.primary).onClick(() => { this.saveFile(); })
          } else if (this.panel === 'preview') {
            Button(this.confirm ? $r('app.string.ui_bk_commit') : $r('app.string.ui_bk_restore'))
              .fontSize(14).layoutWeight(1).fontColor(AppColors.onAccent)
              .backgroundColor(this.confirm ? AppColors.danger : AppColors.primary).onClick(() => { this.commitRestore(); })
          }
        }.width('100%')
      }.width('100%').backgroundColor(AppColors.card).borderRadius({ topLeft: 28, topRight: 28 })
        .padding({ top: 22, left: 20, right: 20, bottom: 32 }).enabled(!this.busy && !this.restarting)
    }.width('100%').height('100%').backgroundColor('#66000000').onClick(() => {})
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column({ space: AppMetrics.gap }) {
        SettingsBar({ inset: true, title: UiLanguage.text($r('app.string.ui_backup')),
          onBack: () => { if (!this.handleBack()) this.navigation.close(); } })
        if (this.message !== '' && !this.panel) {
          Text(this.message).fontSize(13).fontColor(AppColors.primary).lineHeight(19).width('100%')
            .padding(12).backgroundColor(AppColors.card).borderRadius(16)
        }
        if (this.pending) {
          SectionCard({ title: $r('app.string.ui_bk_ready'), hint: $r('app.string.ui_bk_pending'), stacked: true }) {
            Button($r('app.string.ui_bk_restart')).fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
              .width('100%').onClick(() => { this.panel = 'restart'; this.restart(); })
          }
        } else {
          if (Modules.has(Part.BackupCloud)) {
            CompactSegments({ titles: [$r('app.string.ui_bk_local'), $r('app.string.ui_bk_remote')], selected: this.cloud ? 1 : 0,
              onSelect: (i: number) => this.chooseDestination(i === 1) }).enabled(!this.busy)
          }
          Scroll(this.listScroller) {
            Column({ space: AppMetrics.gap }) {
              if (this.status !== '') {
                Text(this.status).fontColor(AppColors.sub).width('100%').fontSize(13)
              }
              this.transfer()
              this.history()
              if (!this.cloud) {
                SectionCard({ title: $r('app.string.ui_bk_pick') }) {
                  BackupAction({ title: $r('app.string.ui_bk_pick'), detail: $r('app.string.ui_bk_pick_help'), action: $r('app.string.ui_choose'),
                    onTap: () => { this.select(); } })
                }
              }
              BackupPasswordForm({ encrypted: $encrypted, locked: $locked })
              if (!this.cloud) {
                this.options()
              }
            }.width('100%').padding({ bottom: 24 + this.bottomPad }).enabled(!this.busy && !this.panel)
          }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
        }
      }.width('100%').height('100%').padding({ left: 16, right: 16 }).backgroundColor(AppColors.bg)
      if (this.panel !== '') {
        this.restoreOverlay()
      }
    }.width('100%').height('100%').backgroundColor(AppColors.bg)
  }
}
