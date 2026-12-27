import { RecordingTimeBound } from './RecordingTimeBound';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { AppColors } from '../../common/AppUi';
import { Storage } from '../../core/Storage';
import { UiLanguage } from '../../i18n/UiLanguage';
import { RecordingPacker } from '../../core/recordings/RecordingPacker';
import { recordingCatalog } from '../../core/recordings/RecordingCatalog';
import { dayTime, estimateRecordings, packDay, packPresets, PackPreset, PackSource, RecordingEstimate,
  RecordingOptions, RecordingRange } from '../../core/recordings/RecordingSelection';

@Component
export struct RecordingPackSheet {
  close: () => void = () => {};
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private alive: boolean = false;
  private clips: PackSource[] = [];
  private days: string[] = [];
  private job?: RecordingPacker;
  private timer: number = -1;
  @State presets: PackPreset[] = [];
  @State current: number = -1;
  @State start: number = 0;
  @State end: number = 0;
  @State withText: boolean = true;
  @State skipMedia: boolean = false;
  @State withNight: boolean = false;
  @State estimate: RecordingEstimate = { days: 0, segments: 0, nights: 0, bytes: 0, millis: 0 };
  @State state: string = 'loading';
  @State message: string = '';
  @State sending: boolean = false;
  @State percent: number = 0;
  @State readyName: string = '';
  @State saved: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.job = RecordingPacker.active();
    if (this.job) this.tick();
    else this.load();
  }

  aboutToDisappear(): void {
    this.alive = false;
    clearTimeout(this.timer);
    if (this.job?.saved && !this.sending) this.job.dismiss();
    this.clips = [];
  }

  private async load(): Promise<void> {
    this.message = '';
    this.state = 'loading';
    RecordingPacker.sweep(this.ctx);
    try {
      const all = await recordingCatalog(this.ctx, () => !this.alive);
      if (!this.alive) return;
      this.clips = all;
      const now = Date.now();
      this.days = Array.from(new Set(all.map((r: PackSource): string => r.day))).sort();
      this.presets = packPresets(this.days, now);
      this.start = dayTime(packDay(now));
      this.end = Math.floor(now / 60000) * 60000;
      this.current = this.presets.length - 1;
      this.state = this.days.length ? 'options' : 'empty';
      this.recount();
    } catch (_) {
      if (this.alive) {
        this.message = UiLanguage.text($r('app.string.ui_rp_error'));
        this.state = 'error';
      }
    }
  }

  private range(): RecordingRange {
    if (this.current >= 0) return this.presets[this.current].range;
    return { from: this.start, to: this.end, wholeDays: false };
  }

  private options(): RecordingOptions {
    return { withText: this.withText, skipMedia: this.skipMedia, withNight: this.withNight };
  }

  private recount(): void {
    this.estimate = estimateRecordings(this.clips, this.range(), this.options());
  }

  private tick(): void {
    if (!this.alive || !this.job) return;
    this.percent = this.job.progress();
    if (this.job.running) {
      this.state = 'running';
      this.timer = setTimeout(() => this.tick(), 500);
    } else if (this.job.bytes) {
      this.readyName = this.job.name + ' · ' + Storage.human(this.job.bytes);
      this.saved = this.job.saved;
      this.state = 'ready';
    } else if (this.job.error) {
      this.message = this.job.error;
      this.state = 'error';
    } else {
      this.another();
    }
  }

  private another(): void {
    this.job?.dismiss();
    this.job = undefined;
    this.saved = false;
    this.load();
  }

  private async send(save: boolean): Promise<void> {
    const job = this.job;
    if (this.sending || !job || !job.bytes) return;
    this.sending = true;
    try {
      const status = save ? await job.save(this.ctx) : await job.share(this.ctx);
      if (this.alive) {
        this.message = status;
        this.saved = job.saved;
      }
    } catch (_) {
      if (this.alive) this.message = UiLanguage.text($r('app.string.ui_rp_save_error'));
    } finally {
      if (this.alive) this.sending = false;
      else if (job.saved) job.dismiss();
    }
  }

  private change(first: boolean, at: number): void {
    if (first) this.start = at;
    else this.end = at;
    this.recount();
  }

  private total(): string {
    const e = this.estimate;
    const hours = Math.floor(e.millis / 3600000);
    const minutes = Math.floor(e.millis / 60000) % 60;
    const time = hours ? UiLanguage.text($r('app.string.ui_sc_time'), [String(hours), String(minutes)]) :
      UiLanguage.text($r('app.string.ui_rp_duration'), [String(minutes), String(Math.floor(e.millis / 1000) % 60)]);
    const clips = UiLanguage.text($r('app.string.ui_rp_total'), [String(e.days), String(e.segments)]);
    const night = this.withNight && e.nights ? ' · ' + UiLanguage.text($r('app.string.ui_rp_night_total'), [String(e.nights)]) : '';
    return clips + night + ' · ' + Storage.human(e.bytes) + ' · ' + time;
  }

  @Builder
  chip(title: string, index: number) {
    Button(title).height(34).fontSize(13).padding({ left: 14, right: 14 })
      .fontColor(this.current === index ? AppColors.onSelected : AppColors.text)
      .backgroundColor(this.current === index ? AppColors.selected : AppColors.cardSoft)
      .margin({ right: 8, bottom: 8 }).onClick(() => {
        this.current = index;
        this.recount();
      })
  }

  @Builder
  toggle(title: Resource, info: Resource, on: boolean, change: (v: boolean) => void) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(title).fontSize(15).lineHeight(22).fontColor(AppColors.text).width('100%')
        Text(info).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
      }.layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: on }).selectedColor(AppColors.primary)
        .accessibilityText(title).onChange((v: boolean) => { change(v); this.recount(); })
    }.width('100%')
  }

  @Builder
  controls() {
    Text($r('app.string.ui_rp_days')).fontSize(13).fontWeight(500).fontColor(AppColors.sub).width('100%')
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(this.presets, (p: PackPreset, index: number) => {
        this.chip(p.title, index)
      }, (p: PackPreset): string => p.title)
      this.chip(UiLanguage.text($r('app.string.ui_store_custom')), -1)
    }.width('100%')
    if (this.current < 0) {
      RecordingTimeBound({ first: true, at: this.start, minTime: dayTime(this.days[0]),
        change: (value: number) => { this.change(true, value); } })
      RecordingTimeBound({ first: false, at: this.end, minTime: dayTime(this.days[0]),
        change: (value: number) => { this.change(false, value); } })
      if (this.end < this.start) {
        Text($r('app.string.ui_rp_reverse')).fontSize(13).fontColor(AppColors.danger).width('100%')
      }
    }
    Text(UiLanguage.text($r('app.string.ui_rp_available'), [String(this.days.length), this.days[0] ?? '']))
      .fontSize(13).lineHeight(18).fontColor(AppColors.faint).width('100%')
    this.toggle($r('app.string.ui_rp_text'), $r('app.string.ui_rp_text_info'), this.withText, (v: boolean) => { this.withText = v; })
    this.toggle($r('app.string.ui_rp_skip'), $r('app.string.ui_rp_skip_info'), this.skipMedia, (v: boolean) => { this.skipMedia = v; })
    if (this.estimate.nights > 0 || this.withNight) {
      this.toggle($r('app.string.ui_rp_night'), $r('app.string.ui_rp_night_info'), this.withNight, (v: boolean) => { this.withNight = v; })
    }
    Text(this.estimate.bytes ? this.total() : UiLanguage.text($r('app.string.ui_rp_select'))).fontSize(14).lineHeight(20)
      .fontColor(AppColors.sub).width('100%').padding(14).backgroundColor(AppColors.cardSoft).borderRadius(14)
    Text($r('app.string.ui_rp_file_info')).fontSize(13).lineHeight(18).fontColor(AppColors.faint).width('100%')
    Button($r('app.string.ui_rp_start')).height(46).width('100%').fontSize(15).fontWeight(600).enabled(this.estimate.bytes > 0)
      .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).onClick(() => {
        this.job = RecordingPacker.start(this.ctx, this.clips, this.range(), this.options());
        this.tick();
      })
  }

  @Builder
  result() {
    Text($r('app.string.ui_rp_ready')).fontSize(17).fontWeight(600).fontColor(AppColors.text).width('100%')
    Text(this.readyName).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
    Button(this.saved ? $r('app.string.ui_rp_saved_again') : $r('app.string.ui_of_export')).height(46).width('100%').fontSize(15).fontWeight(600)
      .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).enabled(!this.sending)
      .onClick(() => { this.send(true); })
    Button($r('app.string.ui_rp_share')).height(44).width('100%').fontSize(15).fontColor(AppColors.primary)
      .backgroundColor(AppColors.primarySoft).enabled(!this.sending).onClick(() => { this.send(false); })
    Button($r('app.string.ui_rp_other')).height(44).width('100%').fontSize(14).backgroundColor(AppColors.cardSoft)
      .fontColor(AppColors.text).enabled(!this.sending).onClick(() => { this.another(); })
  }

  build() {
    Scroll() {
      Column({ space: 15 }) {
        Text($r('app.string.ui_rp_heading')).fontSize(22).lineHeight(30).fontColor(AppColors.text).fontWeight(650).width('100%')
        Text($r('app.string.ui_rp_hint')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
        if (this.state === 'loading') {
          Text($r('app.string.ui_rp_read')).fontSize(15).fontColor(AppColors.sub).width('100%')
        } else if (this.state === 'empty') {
          Text($r('app.string.ui_rp_empty')).fontSize(15).fontColor(AppColors.sub).width('100%')
        } else if (this.state === 'options') {
          this.controls()
        } else if (this.state === 'running') {
          Text(UiLanguage.text($r('app.string.ui_rp_run')) + ' ' + this.percent + '%').fontSize(16).fontColor(AppColors.text).width('100%')
          Progress({ value: this.percent, total: 100, type: ProgressType.Linear }).color(AppColors.primary).width('100%')
          Text($r('app.string.ui_rp_busy_msg')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
          Button($r('app.string.ui_rp_stop')).width('100%').backgroundColor(AppColors.cardSoft).fontColor(AppColors.text)
            .onClick(() => { this.job?.cancel(); })
        } else if (this.state === 'ready') {
          this.result()
        }
        if (this.message) {
          Text(this.message).fontSize(14).lineHeight(21).width('100%')
            .fontColor(this.state === 'error' ? AppColors.danger : AppColors.sub)
        }
        if (this.state === 'error') {
          Button($r('app.string.ui_retry')).height(44).width('100%').fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
            .onClick(() => { this.another(); })
        }
        if (this.state === 'empty' || this.state === 'options') {
          Text($r('app.string.ui_rp_advanced')).fontSize(14).fontColor(AppColors.primary).padding(9).onClick(() => {
            this.close();
            router.pushUrl({ url: 'pages/AudioExportPage' });
          })
        }
      }.width('100%').padding({ left: 20, right: 20, top: 4, bottom: 36 })
    }.width('100%').scrollBar(BarState.Off)
  }
}
