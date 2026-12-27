import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { AppColors, SectionCard } from '../../common/AppUi';
import { Player } from '../../core/Player';
import { dayKeyOf } from '../../core/CaptureStats';
import { Runtime } from '../../core/Runtime';
import { HeldClip, PlaybackReview } from '../../core/playback/PlaybackReview';
import { UiLanguage } from '../../i18n/UiLanguage';

@Component
export struct PlaybackReviewCard {
  @State private date: string = dayKeyOf(Date.now());
  @State private clips: HeldClip[] = [];
  @State private count: number = 6;
  @State private error: boolean = false;
  @State private playing: string = '';

  aboutToAppear(): void { this.load(); }
  aboutToDisappear(): void { this.stop(); }

  private load(): void {
    this.clips = [];
    this.error = false;
    try {
      this.clips = PlaybackReview.list(getContext(this) as common.UIAbilityContext, this.date);
    } catch (_) {
      this.error = true;
    }
  }

  private move(by: number): void {
    this.stop();
    const t = new Date(this.date + 'T12:00:00');
    t.setDate(t.getDate() + by);
    this.date = dayKeyOf(Math.min(Date.now(), t.getTime()));
    this.count = 6;
    this.load();
  }

  private clock(ms: number): string {
    const d = new Date(ms);
    return [d.getHours(), d.getMinutes(), d.getSeconds()].map((n: number): string =>
      (n < 10 ? '0' : '') + n).join(':');
  }

  private stop(): void {
    if (this.playing && this.playing === Player.path) Player.stop().catch(() => {});
    this.playing = '';
  }

  private async preview(c: HeldClip): Promise<void> {
    if (this.playing === c.path) {
      this.stop();
      return;
    }
    this.playing = c.path;
    const ok = await Player.play({ path: c.path, onEnded: () => {
      if (this.playing === c.path) this.playing = '';
    } });
    if (!ok && this.playing === c.path) {
      this.playing = '';
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_pl_playerr')) });
    }
  }

  private queue(c: HeldClip): void {
    this.stop();
    const ok = Runtime.asrHook && Runtime.asrHook('speaker:' + c.id);
    promptAction.showToast({ message: ok ? UiLanguage.text($r('app.string.ui_pl_pending')) : UiLanguage.text($r('app.string.ui_pl_changed')) });
    this.load();
  }

  build() {
    SectionCard({ title: $r('app.string.ui_pl_review'), hint: $r('app.string.ui_pl_review_info'), stacked: true }) {
      Row({ space: 8 }) {
        Button('‹').height(38).width(44).fontSize(23).backgroundColor(AppColors.fill)
          .fontColor(AppColors.text).accessibilityText($r('app.string.ui_pl_back')).onClick(() => this.move(-1))
        Text(this.date).fontSize(15).fontWeight(500).fontColor(AppColors.text).layoutWeight(1)
          .textAlign(TextAlign.Center).onClick(() => this.load())
        Button('›').height(38).width(44).fontSize(23).backgroundColor(AppColors.fill)
          .fontColor(AppColors.text).accessibilityText($r('app.string.ui_pl_next')).enabled(this.date < dayKeyOf(Date.now()))
          .onClick(() => this.move(1))
      }.width('100%')
      if (!this.clips.length) {
        Text(this.error ? $r('app.string.ui_pl_read_err') : $r('app.string.ui_pl_none')).fontSize(13).fontColor(AppColors.sub)
          .width('100%').onClick(() => this.load())
      }
      ForEach(this.clips.slice(0, this.count), (clip: HeldClip) => {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text(this.clock(clip.start)).fontSize(14).fontWeight(500).fontColor(AppColors.text)
            Text(UiLanguage.text($r('app.string.ui_redo_seconds'), [String(Math.ceil(clip.duration / 1000))]))
              .fontSize(12).fontColor(AppColors.sub)
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Button(this.playing === clip.path ? $r('app.string.ui_stop') : $r('app.string.ui_pl_preview'))
            .fontSize(13).height(38).fontColor(AppColors.text).backgroundColor(AppColors.fill)
            .onClick(() => { this.preview(clip); })
          Button($r('app.string.ui_pl_repair')).height(38).constraintSize({ maxWidth: '45%' }).fontSize(13)
            .fontColor(AppColors.primary).backgroundColor(AppColors.primarySoft).onClick(() => this.queue(clip))
        }.width('100%')
      }, (clip: HeldClip) => clip.id)
      if (this.count < this.clips.length) {
        Text($r('app.string.ui_imp_more')).fontSize(14).fontColor(AppColors.primary).padding(8)
          .onClick(() => { this.count += 12; })
      }
    }
  }
}
