import { common } from '@kit.AbilityKit';
import { SettingsTabs } from '../../common/SettingsTabs';
import { AppColors, SectionCard } from '../../common/AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AppFlags, Settings } from '../../core/Settings';
import { Backup } from '../../core/Backup';
import { CLOUD_KINDS, CloudProfile, CloudProfiles, endpointFor, newProfile, ObjectPreset, OBJECT_PRESETS } from '../../core/backup/CloudProfile';
import { RemoteArchive } from '../../core/backup/RemoteArchive';

@Component
export struct BackupCloud {
  @Prop connected: boolean = false;
  onSaved: () => void = () => {};
  private readonly ctx = getContext() as common.UIAbilityContext;
  private readonly profiles = new CloudProfiles(this.ctx);
  private readonly titles: ResourceStr[] = [$r('app.string.ui_bk_nutstore'), $r('app.string.ui_bk_webdav_custom'), $r('app.string.ui_st_s3')];
  private readonly names: ResourceStr[] = [$r('app.string.ui_bc_oss'), $r('app.string.ui_bc_cos'), $r('app.string.ui_bc_obs'), $r('app.string.ui_bc_kodo'), 'Cloudflare R2', 'AWS S3',
    'Backblaze B2', $r('app.string.ui_bc_minio'), $r('app.string.ui_store_custom')];
  private readonly notes: Resource[] = [$r('app.string.ui_bc_oss_hint'), $r('app.string.ui_bc_cos_hint'), $r('app.string.ui_bc_obs_hint'), $r('app.string.ui_bc_kodo_hint'),
    $r('app.string.ui_bc_r2_hint'), $r('app.string.ui_bc_aws_hint'), $r('app.string.ui_bc_b2_hint'), $r('app.string.ui_bc_minio_hint'), $r('app.string.ui_bc_custom_hint')];
  @State editing: boolean = true;
  @State form: CloudProfile = newProfile('nutstore');
  @State preset: number = 0;
  @State secret: string = '';
  @State extra: string = '';
  @State hint: string = '';
  @State saved: boolean = false;
  @State testing: boolean = false;

  aboutToAppear(): void {
    this.select(this.profiles.profile()?.kind ?? 'nutstore');
  }

  aboutToDisappear(): void {
    this.secret = '';
  }

  private select(kind: string, edit: boolean = false): void {
    const config = this.profiles.profile(kind);
    this.form = config ?? newProfile(kind);
    this.secret = '';
    this.extra = '';
    this.hint = '';
    this.saved = !!config;
    this.editing = edit || !config || kind !== this.profiles.profile()?.kind;
    if (kind === 's3') {
      if (!config) {
        this.form.prefix = 'resound/';
        this.pick(0);
      } else {
        this.preset = OBJECT_PRESETS.findIndex((p: ObjectPreset): boolean => p.id === this.form.preset);
        const host = this.form.endpoint.split('/')[2];
        this.extra = this.form.preset === 'r2' ? host.split('.')[0] : host.split(':')[0];
      }
    }
  }

  private pick(index: number): void {
    this.preset = index;
    const p = OBJECT_PRESETS[index];
    this.extra = '';
    this.secret = '';
    this.hint = '';
    this.saved = false;
    this.form.preset = p.id;
    this.form.region = p.regions[0] ?? '';
    this.form.pathStyle = p.pathStyle;
    this.form.endpoint = endpointFor(p, this.form.region, '');
    this.form.account = '';
    this.form.bucket = '';
  }

  private refill(): void {
    const p = OBJECT_PRESETS[this.preset];
    if (p.endpoint) this.form.endpoint = endpointFor(p, this.form.region, this.extra);
  }

  private save(): void {
    if (Backup.busy()) {
      this.hint = UiLanguage.text($r('app.string.ui_bk_wait'));
      return;
    }
    try {
      const changed = this.profiles.save(this.form, this.secret);
      const suspended = changed && AppFlags.cloudBackup;
      if (changed) {
        Settings.saveCloudBackup(this.ctx, false);
        Settings.saveLastCloudBackupAt(this.ctx, 0);
      }
      this.select(this.form.kind);
      this.hint = suspended ? UiLanguage.text($r('app.string.ui_bc_switch')) : UiLanguage.text($r('app.string.ui_bc_saved'));
      this.onSaved();
    } catch (e) {
      const code = (e as Error).message;
      this.hint = code === 'fields' ? UiLanguage.text($r('app.string.ui_bc_fail')) : code === 'secret' ? UiLanguage.text($r('app.string.ui_bc_missing_secret')) : UiLanguage.text($r('app.string.ui_bc_vault_fail'));
    }
  }

  private async verify(): Promise<void> {
    if (this.testing) return;
    this.testing = true;
    this.hint = '';
    try {
      const remote = RemoteArchive.open(this.ctx);
      if (!remote) throw new Error('auth');
      await remote.verify();
      this.hint = UiLanguage.text($r('app.string.ui_bc_test_good'));
    } catch (e) {
      this.hint = (e as Error).message === 'auth' ? UiLanguage.text($r('app.string.ui_bc_auth_fail')) : UiLanguage.text($r('app.string.ui_bc_service_fail'));
    } finally {
      this.testing = false;
    }
  }

  @Builder
  field(label: Resource, value: string, change: (v: string) => void, hide: boolean = false) {
    TextInput({ placeholder: label, text: value })
      .type(hide ? InputType.Password : InputType.Normal).enableAutoFill(false)
      .fontColor(AppColors.text).fontSize(14).backgroundColor(AppColors.cardSoft).accessibilityText(label)
      .onChange((v: string) => { change(v); this.hint = ''; })
  }

  @Builder
  option(title: ResourceStr, selected: boolean, action: () => void) {
    Text(title).fontSize(13).fontColor(selected ? AppColors.onSelected : AppColors.sub)
      .backgroundColor(selected ? AppColors.selected : AppColors.cardSoft).borderRadius(18)
      .padding({ top: 8, bottom: 8, left: 12, right: 12 })
      .margin({ bottom: 6, right: 6 }).accessibilitySelected(selected).onClick(action)
  }

  @Builder
  info(value: ResourceStr) {
    Text(value).fontSize(12).fontColor(AppColors.sub).lineHeight(18).width('100%')
  }

  @Builder
  objects() {
    this.info($r('app.string.ui_bc_service'))
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(OBJECT_PRESETS, (p: ObjectPreset, i: number) => {
        this.option(this.names[i], this.preset === i, () => { if (this.preset !== i) this.pick(i); })
      }, (p: ObjectPreset) => p.id)
    }.width('100%')
    this.info($r('app.string.ui_bc_region'))
    if (OBJECT_PRESETS[this.preset].regions.length > 1) {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(OBJECT_PRESETS[this.preset].regions, (region: string) => {
          this.option(region, this.form.region === region, () => { this.form.region = region; this.refill(); })
        }, (region: string) => region)
      }.width('100%')
    }
    this.field($r('app.string.ui_bc_custom_region'), this.form.region, (v: string) => { this.form.region = v.trim(); this.refill(); })
    if (this.form.preset === 'r2' || this.form.preset === 'minio') {
      this.field(this.form.preset === 'r2' ? $r('app.string.ui_bc_r2_id') : $r('app.string.ui_bc_min_host'), this.extra,
        (v: string) => { this.extra = v.trim(); this.refill(); })
    }
    this.field($r('app.string.ui_bc_endpoint'), this.form.endpoint, (v: string) => { this.form.endpoint = v; })
    this.field($r('app.string.ui_bc_bucket'), this.form.bucket, (v: string) => { this.form.bucket = v; })
    this.field($r('app.string.ui_bc_prefix'), this.form.prefix, (v: string) => { this.form.prefix = v; })
    this.field($r('app.string.ui_bc_account'), this.form.account, (v: string) => { this.form.account = v; })
    this.field(this.saved ? $r('app.string.ui_bk_webdav_saved') : $r('app.string.ui_bc_secret'), this.secret, (v: string) => { this.secret = v; }, true)
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text($r('app.string.ui_bc_style')).fontSize(15).fontColor(AppColors.text)
        this.info(this.form.pathStyle ? $r('app.string.ui_bc_style_path') : $r('app.string.ui_bc_style_virtual'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.form.pathStyle }).selectedColor(AppColors.primary)
        .onChange((on: boolean) => { this.form.pathStyle = on; })
    }.width('100%')
    this.info(this.notes[this.preset])
    this.info($r('app.string.ui_bc_s3_hint'))
  }

  @Builder
  editor() {
    if (this.form.kind === 's3') {
      this.objects()
    } else {
      if (this.form.kind === 'webdav') {
        this.field($r('app.string.ui_bk_webdav_url'), this.form.endpoint, (v: string) => {
          if (this.form.endpoint !== v) this.form.prefix = '';
          this.form.endpoint = v;
        })
      }
      this.field(this.form.kind === 'nutstore' ? $r('app.string.ui_bc_email') : $r('app.string.ui_bc_dav_user'), this.form.account,
        (v: string) => { this.form.account = v; })
      this.field(this.saved ? $r('app.string.ui_bk_webdav_saved') :
        (this.form.kind === 'nutstore' ? $r('app.string.ui_bk_webdav_pass') : $r('app.string.ui_bc_dav_password')), this.secret,
        (v: string) => { this.secret = v; }, true)
      if (this.form.kind === 'webdav') {
        this.info($r('app.string.ui_bc_dav_hint'))
      }
    }
    Row({ space: 10 }) {
      Button($r('app.string.ui_save')).fontSize(14).fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
        .padding({ left: 22, right: 22 }).onClick(() => { this.save(); })
      if (this.connected) {
        Button($r('app.string.ui_cancel')).fontSize(14).fontColor(AppColors.primary).backgroundColor(AppColors.cardSoft)
          .onClick(() => { this.select(this.profiles.profile()?.kind ?? 'nutstore'); })
      }
    }.width('100%')
    this.info($r('app.string.ui_bc_secret_hint'))
  }

  build() {
    SectionCard({ title: $r('app.string.ui_bk_cloud_storage') }) {
      SettingsTabs({ titles: this.titles, selected: CLOUD_KINDS.indexOf(this.form.kind),
        onSelect: (index: number) => { this.select(CLOUD_KINDS[index]); } }).enabled(!this.testing)
      if (this.editing) {
        this.editor()
      } else {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text(this.titles[CLOUD_KINDS.indexOf(this.form.kind)]).fontSize(15).fontColor(AppColors.text)
            Text(this.form.kind === 's3' ? this.form.bucket + ' · ' + this.form.endpoint :
              (this.form.kind === 'nutstore' ? this.form.account : this.form.endpoint))
              .fontSize(12).fontColor(AppColors.sub).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Button(this.testing ? $r('app.string.ui_bc_testing') : $r('app.string.ui_bk_test')).fontSize(13).fontColor(AppColors.primary)
            .backgroundColor(AppColors.cardSoft).height(34).onClick(() => { this.verify(); })
          Button($r('app.string.ui_bc_change')).fontSize(13).fontColor(AppColors.primary)
            .backgroundColor(AppColors.cardSoft).height(34).onClick(() => { this.select(this.form.kind, true); })
        }.width('100%').enabled(!this.testing)
      }
      if (this.hint) {
        this.info(this.hint)
      }
    }
  }
}
