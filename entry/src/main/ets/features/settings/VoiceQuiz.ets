import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { Player } from '../../core/Player';
import { answerVoice, VoiceQuestion, voiceQuestions } from '../../core/VoiceQuestions';

@Component
export struct VoiceQuiz {
  onSave: () => void = () => {};
  onClose: () => void = () => {};
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private generation: number = 0;
  @State questions: VoiceQuestion[] = [];
  @State at: number = 0;
  @State loading: boolean = true;
  @State playing: boolean = false;
  @State heard: boolean = false;
  @State message: ResourceStr = '';

  aboutToAppear(): void {
    const ticket = ++this.generation;
    voiceQuestions(this.ctx, () => ticket === this.generation).then((rows: VoiceQuestion[]) => {
      if (ticket === this.generation) { this.questions = rows; this.loading = false; }
    }).catch(() => {
      if (ticket === this.generation) { this.loading = false; this.message = $r('app.string.ui_vp_stale'); }
    });
  }

  aboutToDisappear(): void {
    this.generation++;
    this.stop();
  }

  private stop(): void {
    if (this.playing && this.questions[this.at]?.path === Player.path) Player.stop();
    this.playing = false;
  }

  private async play(): Promise<void> {
    if (this.playing) { this.stop(); return; }
    const q = this.questions[this.at];
    if (!q) return;
    const ticket = ++this.generation;
    this.message = '';
    this.playing = true;
    try {
      const ok = await Player.play({ path: q.path, speed: 1,
        onEnded: () => { if (ticket === this.generation) { this.playing = false; this.heard = true; } },
        onNotice: () => { if (ticket === this.generation) { this.message = $r('app.string.ui_vp_stale'); this.playing = false; } }
      });
      if (ticket !== this.generation) {
        if (Player.path === q.path) Player.stop();
        return;
      }
      if (!ok) { this.playing = false; this.message = $r('app.string.ui_vp_stale'); return; }
      setTimeout(() => {
        if (this.playing && ticket === this.generation && Player.path === q.path) this.heard = true;
      }, 500);
    } catch (_) {
      if (ticket === this.generation) { this.message = $r('app.string.ui_vp_stale'); this.playing = false; }
    }
  }

  private answer(action: number): void {
    const q = this.questions[this.at];
    if (!q || (action !== 0 && !this.heard)) return;
    this.generation++;
    this.stop();
    this.heard = false;
    this.message = '';
    if (action !== 0) {
      let ok = false;
      try {
        ok = answerVoice(this.ctx, q, action === 1);
      } catch (_) {
        this.message = $r('app.string.ui_vp_stale');
        return;
      }
      this.message = ok ? $r('app.string.ui_vp_marked') : $r('app.string.ui_vp_recheck');
      if (ok) this.onSave();
    }
    this.at++;
  }

  build() {
    Column({ space: 16 }) {
      Text($r('app.string.ui_vp_review')).fontSize(19).lineHeight(25).fontWeight(600).fontColor(AppColors.text).width('100%')
      Text($r('app.string.ui_vp_mine_hint')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
      if (this.loading) {
        LoadingProgress().width(32).height(32)
      } else if (this.at < this.questions.length) {
        Text(`${this.at + 1} / ${this.questions.length}    ${this.questions[this.at].day}`)
          .fontSize(13).fontColor(AppColors.sub).width('100%')
        Text(this.questions[this.at].text).fontSize(17).lineHeight(24).fontColor(AppColors.text).width('100%')
          .maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis })
        Button(this.playing ? $r('app.string.ui_stop') : $r('app.string.ui_play')).fontSize(15).width('100%').fontColor(AppColors.primary)
          .backgroundColor(AppColors.primarySoft).onClick(() => { this.play(); })
        Row({ space: 8 }) {
          Button($r('app.string.ui_line_this_notme')).fontSize(14).layoutWeight(1).fontColor(AppColors.sub)
            .backgroundColor(AppColors.cardSoft).enabled(this.heard).onClick(() => this.answer(-1))
          Button($r('app.string.ui_vp_yes')).fontSize(14).layoutWeight(1).fontColor(AppColors.onAccent)
            .backgroundColor(AppColors.primary).enabled(this.heard).onClick(() => this.answer(1))
        }.width('100%')
        Text($r('app.string.ui_vp_next')).fontSize(15).fontColor(AppColors.primary).padding(8).onClick(() => this.answer(0))
      } else {
        Text($r('app.string.ui_vp_end')).fontSize(15).lineHeight(22).fontColor(AppColors.sub).width('100%')
      }
      if (this.message !== '') {
        Text(this.message).fontSize(14).fontColor(AppColors.primary).width('100%')
      }
      Button($r('app.string.ui_cancel')).width('100%').fontSize(14).fontColor(AppColors.sub).backgroundColor(AppColors.cardSoft)
        .onClick(this.onClose)
    }.width('100%').padding({ top: 20, left: 18, right: 18, bottom: 30 })
  }
}
