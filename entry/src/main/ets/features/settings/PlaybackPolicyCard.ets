import { common } from '@kit.AbilityKit';
import { AppColors, SectionCard } from '../../common/AppUi';
import { PlaybackStore } from '../../core/PlaybackStore';
import { PLAYBACK_PAUSE, PLAYBACK_TEXT, PLAYBACK_SKIP, PLAYBACK_OPTIONS } from '../../core/playback/PlaybackRules';
import { Settings, AppFlags } from '../../core/Settings';

export function playbackTitle(mode: string): Resource {
  if (mode === PLAYBACK_PAUSE) return $r('app.string.ui_pl_pause');
  if (mode === PLAYBACK_SKIP) return $r('app.string.ui_pl_skip');
  if (mode === PLAYBACK_TEXT) return $r('app.string.ui_pl_text');
  return $r('app.string.ui_as_usual');
}

@Component
export struct PlaybackPolicyCard {
  @State selected: string = AppFlags.playback;
  @State info: Resource = $r('app.string.ui_pl_off');
  @StorageProp('playbackPaused') paused: boolean = false;
  @StorageProp('playbackSwitchFailed') failed: boolean = false;
  private timer: number = -1;

  aboutToAppear(): void {
    this.update();
    this.timer = setInterval(() => { this.update(); }, 1000);
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) clearInterval(this.timer);
    this.timer = -1;
  }

  private update(): void {
    const r = PlaybackStore.reading;
    this.info = r.kind ? $r('app.string.ui_pl_on') : r.muted ? $r('app.string.ui_pl_mute') : r.route === 'other' ? $r('app.string.ui_pl_other') : $r('app.string.ui_pl_off');
  }

  private pick(mode: string): void {
    if (this.selected === mode) return;
    Settings.savePlayback(getContext(this) as common.UIAbilityContext, mode);
    this.selected = AppFlags.playback;
    PlaybackStore.refresh();
    this.update();
  }

  private details(): Resource {
    if (this.selected === PLAYBACK_PAUSE) return $r('app.string.ui_pl_pause_info');
    if (this.selected === PLAYBACK_SKIP) return $r('app.string.ui_pl_skip_info');
    if (this.selected === PLAYBACK_TEXT) return $r('app.string.ui_pl_text_info');
    return $r('app.string.ui_pl_all_info');
  }

  @Builder
  cell(on: boolean, active: boolean) {
    Text(on ? '✓' : '—').fontSize(16).fontWeight(500)
      .fontColor(!on ? AppColors.faint : active ? AppColors.primary : AppColors.sub)
      .textAlign(TextAlign.Center).layoutWeight(1)
  }

  build() {
    SectionCard({ title: $r('app.string.ui_pl_title_choice'), hint: $r('app.string.ui_pl_hint'), stacked: true }) {
      Row() {
        Text($r('app.string.ui_pl_method')).fontSize(12).fontColor(AppColors.sub).layoutWeight(2.1)
        Text($r('app.string.ui_store_audio')).fontSize(12).textAlign(TextAlign.Center).fontColor(AppColors.sub).layoutWeight(1)
        Text($r('app.string.ui_transcript')).fontSize(12).textAlign(TextAlign.Center).fontColor(AppColors.sub).layoutWeight(1)
        Text($r('app.string.ui_settings_digest')).fontSize(12).textAlign(TextAlign.Center).fontColor(AppColors.sub).layoutWeight(1)
      }.width('100%').padding({ left: 8, right: 8 })
      ForEach(PLAYBACK_OPTIONS, (mode: string, index: number) => {
        Row() {
          Text(this.selected === mode ? '●' : '○').fontSize(17).width(20)
            .fontColor(this.selected === mode ? AppColors.primary : AppColors.faint)
          Text(playbackTitle(mode)).fontSize(14).lineHeight(19).fontWeight(500).layoutWeight(2.1)
            .fontColor(this.selected === mode ? AppColors.primary : AppColors.text)
          this.cell(index >= 1, this.selected === mode)
          this.cell(index >= 2, this.selected === mode)
          this.cell(index >= 3, this.selected === mode)
        }.width('100%').padding(8).constraintSize({ minHeight: 46 }).borderRadius(14)
          .backgroundColor(this.selected === mode ? AppColors.primarySoft : AppColors.fill)
          .accessibilityGroup(true).accessibilityText(playbackTitle(mode))
          .accessibilitySelected(this.selected === mode).onClick(() => this.pick(mode))
      }, (mode: string) => mode)
      Text(this.details()).fontSize(13).lineHeight(20).fontColor(AppColors.text).width('100%')
      Divider().color(AppColors.line)
      Text(this.failed ? $r('app.string.ui_pl_failed') : this.paused ? $r('app.string.ui_pl_held') : this.info)
        .fontSize(13).fontColor(this.failed ? AppColors.danger : AppColors.primary).width('100%')
      Text($r('app.string.ui_pl_system')).fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
    }
  }
}
