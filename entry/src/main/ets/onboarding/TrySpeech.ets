import { common } from '@kit.AbilityKit';
import { AppColors } from '../common/AppUi';
import { waveLoudness } from '../common/HomeWave';
import { SheetAction } from '../common/SheetAction';
import { Digest, DigestEvent, DigestResult } from '../core/Digest';
import { MemoryStore } from '../core/MemoryStore';
import { Pause } from '../core/Pause';
import { Providers } from '../core/Providers';
import { Quiet } from '../core/Quiet';
import { SegmentStore, TranscriptRow } from '../core/SegmentStore';
import { AppFlags } from '../core/Settings';
import { GuideCard, guideHeading, GuideLayout } from './GuideLayout';

@Component
struct SpeechLevel {
  @StorageProp('homeMicLevel') rms: number = 0;
  @StorageProp('recordRunning') running: boolean = false;

  build() {
    Row({ space: 6 }) {
      ForEach([0.5, 0.8, 1, 0.7, 0.9, 0.6, 0.4], (k: number) => {
        Text('').width(8).height(10 + 60 * (this.running ? waveLoudness(this.rms) : 0) * k)
          .borderRadius(4).backgroundColor(AppColors.primary)
          .animation({ duration: 80, curve: Curve.EaseOut })
      }, (k: number): string => k.toString())
    }.height(72).width('100%').justifyContent(FlexAlign.Center).margin({ top: 28, bottom: 20 })
  }
}

@Component
export struct TrySpeech {
  @Prop since: number = 0;
  next: () => void = () => {};
  @StorageProp('recordRunning') running: boolean = false;
  @StorageProp('sleepMonitorOn') sleeping: boolean = false;
  @State transcript: string = '';
  @State ready: boolean = false;
  @State organizing: boolean = false;
  @State title: string = '';
  @State summary: string = '';
  @State items: string[] = [];
  @State message: ResourceStr = '';
  @State preview: boolean = false;
  private row: TranscriptRow | undefined = undefined;
  private poll: number = -1;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.ready = Providers.ordered().length > 0;
    this.refresh();
    this.poll = setInterval(() => this.refresh(), 1100);
  }

  aboutToDisappear(): void {
    this.alive = false;
    if (this.poll >= 0) {
      clearInterval(this.poll);
      this.poll = -1;
    }
  }

  private waitingText(): ResourceStr {
    if (this.sleeping) {
      return $r('app.string.ui_trial_sleep');
    }
    if (Pause.active() || Quiet.active(Date.now()) !== null) {
      return $r('app.string.ui_trial_paused');
    }
    if (!this.running) {
      return AppFlags.autoStart ? $r('app.string.ui_trial_wait_mic') : $r('app.string.ui_trial_no_recording');
    }
    return $r('app.string.ui_trial_wait');
  }

  private refresh(): void {
    if (!this.alive || this.organizing) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const day: string = MemoryStore.today();
      const rows: TranscriptRow[] = SegmentStore.loadTranscripts(ctx, day);
      let candidate: TranscriptRow | undefined = undefined;
      for (let r of rows) {
        if (r.startMs >= this.since && r.text.trim() && (!candidate || r.startMs > candidate.startMs)) {
          candidate = r;
        }
      }
      if (!candidate) {
        return;
      }
      if (this.row?.id !== candidate.id || this.transcript !== candidate.text) {
        this.row = candidate;
        this.transcript = candidate.text;
        this.title = '';
        this.summary = '';
        this.items = [];
        this.message = '';
        // 重看引导时只预览新的一句，不能重算或覆盖用户之前的记录。
        this.preview = AppFlags.onboarded || rows.some((r: TranscriptRow) => r.startMs < this.since);
      }
    } catch (e) {
      this.message = $r('app.string.ui_trial_read_error');
    }
  }

  private async organize(): Promise<void> {
    const row: TranscriptRow | undefined = this.row;
    if (!row || !this.ready || this.organizing) {
      return;
    }
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.organizing = true;
    this.message = '';
    try {
      const result: DigestResult = this.preview ?
        await Digest.run(ctx, [row], row.day, [], [], [], false) : await MemoryStore.runDigest(ctx, row.day);
      if (!this.alive) {
        return;
      }
      const event: DigestEvent | undefined = result.events[result.events.length - 1];
      this.title = event?.title ?? '';
      this.summary = event?.summary ?? '';
      const entries: string[] = [];
      for (let item of result.items) {
        if (!item.rowId || item.rowId === row.id) {
          entries.push(item.content);
        }
      }
      this.items = entries;
      if (!event && !entries.length) {
        this.message = $r('app.string.ui_trial_no_event');
      }
    } catch (e) {
      if (this.alive) {
        this.message = $r('app.string.ui_trial_failed');
      }
    } finally {
      if (this.alive) {
        this.organizing = false;
      }
    }
  }

  @Builder
  content() {
    Blank().height(20)
    guideHeading($r('app.string.ui_trial_title'), $r('app.string.ui_trial_example'))
    SpeechLevel()
    GuideCard({ inset: 16 }) {
      Text($r('app.string.ui_transcript')).fontSize(12).lineHeight(16).fontColor(AppColors.faint)
      Text(this.transcript || this.waitingText()).fontSize(15).lineHeight(21)
        .fontColor(this.transcript ? AppColors.text : AppColors.faint).margin({ top: 6 })
      if (this.transcript && this.ready) {
        Divider().strokeWidth(0.5).color(AppColors.line).margin({ top: 14, bottom: 14 })
        Text(this.preview ? $r('app.string.ui_trial_preview') : $r('app.string.ui_settings_digest')).fontSize(12).lineHeight(16).fontColor(AppColors.faint)
        if (this.title || this.items.length > 0) {
          Text(this.title).fontSize(15).lineHeight(21).fontWeight(FontWeight.Medium)
            .fontColor(AppColors.text).margin({ top: 6 })
          Text(this.summary).fontSize(12).lineHeight(16).fontColor(AppColors.sub).maxLines(3)
          ForEach(this.items, (item: string) => {
            Text('• ' + item).fontSize(12).lineHeight(16).fontColor(AppColors.primary).margin({ top: 4 })
          }, (item: string, index: number): string => index.toString() + item)
        } else {
          Text(this.organizing ? $r('app.string.ui_trial_running') : (this.preview ? $r('app.string.ui_trial_action') : $r('app.string.ui_trial_digest')))
            .fontSize(13).lineHeight(18).fontColor(this.organizing ? AppColors.sub : AppColors.primary)
            .padding({ top: 10, bottom: 8 }).onClick(() => { this.organize(); })
        }
      }
    }
    if (this.transcript && !this.ready) {
      Text($r('app.string.ui_trial_help'))
        .fontSize(12).lineHeight(16).fontColor(AppColors.faint).margin({ top: 10 })
    }
    if (this.message) {
      Text(this.message).fontSize(13).fontColor(AppColors.amber).margin({ top: 10 })
    }
  }

  @Builder
  actions() {
    SheetAction({ label: this.transcript.length > 0 ? $r('app.string.ui_next') : $r('app.string.ui_trial_skip'),
      run: (): void => this.next() })
  }

  build() {
    GuideLayout({ content: () => { this.content() }, actions: () => { this.actions() } })
  }
}
