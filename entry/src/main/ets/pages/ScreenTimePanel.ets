import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { UiLanguage } from '../i18n/UiLanguage';
import { ScreenArchive, ScreenReport, usageDate, usageDayLabel, emptyReport } from '../core/screentime/ScreenArchive';
import { AppMinutes, UsageRow } from '../core/screentime/ScreenRules';
import { PlaybackSpan } from '../core/PlaybackStore';
import { MemoryStore } from '../core/MemoryStore';
import { SegmentStore } from '../core/SegmentStore';
import { DigestEvent } from '../core/Digest';
import { Situation } from '../core/Situation';

function clock(at: number): string {
  const d = new Date(at);
  return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
}

function duration(minutes: number): string {
  if (minutes < 60) return UiLanguage.text($r('app.string.ui_sc_minutes'), [String(Math.max(0, minutes))]);
  return UiLanguage.text($r('app.string.ui_sc_time'), [String(Math.floor(minutes / 60)), String(minutes % 60)]);
}

@Component
export struct ScreenTimePanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  private ctx: common.UIAbilityContext = getContext() as common.UIAbilityContext;
  private source: ScreenArchive = new ScreenArchive(this.ctx.filesDir);
  private stamp: number = 0;
  @State current: number = 0;
  @State weekly: boolean = false;
  @State report: ScreenReport = emptyReport();
  @State hour: number = -1;
  @State selected: AppMinutes[] = [];
  @State events: DigestEvent[] = [];
  @State moreApps: boolean = false;
  @State moreTimeline: boolean = false;
  @State morePlayback: boolean = false;
  @State phase: string = 'loading';

  aboutToAppear(): void {
    this.open();
  }

  aboutToDisappear(): void {
    this.stamp++;
  }

  private async open(): Promise<void> {
    const id = ++this.stamp;
    try {
      this.phase = 'loading';
      await this.source.open();
      if (id !== this.stamp) return;
      if (!this.source.last) {
        this.phase = 'empty';
        return;
      }
      const params = this.getUIContext().getRouter().getParams() as Record<string, Object> | undefined;
      const date = params ? Number(params['dayMs']) : 0;
      await this.load(date > 0 ? date : this.source.last, false);
    } catch (_) {
      if (id === this.stamp) this.phase = 'error';
    }
  }

  private async load(at: number, weekly: boolean): Promise<void> {
    const id = ++this.stamp;
    const day = Math.max(this.source.first, Math.min(usageDate(at), this.source.last));
    this.phase = 'loading';
    try {
      const report = await this.source.report(day, weekly);
      if (id !== this.stamp) return;
      this.weekly = weekly;
      this.report = report;
      this.current = day;
      this.hour = -1;
      this.events = [];
      this.selected = [];
      this.moreApps = false;
      this.moreTimeline = false;
      this.morePlayback = false;
      this.phase = 'ready';
    } catch (_) {
      if (id === this.stamp) this.phase = 'error';
    }
  }

  private async focus(index: number): Promise<void> {
    if (this.weekly) {
      const day = usageDate(this.report.from, index);
      if (day >= this.source.first && day <= this.source.last) await this.load(day, false);
      return;
    }
    const id = ++this.stamp;
    this.hour = this.hour === index ? -1 : index;
    this.selected = [];
    this.events = [];
    if (this.hour < 0) return;
    try {
      const apps = await this.source.appsInHour(this.current, index);
      if (id !== this.stamp) return;
      this.selected = apps;
      const from = usageDate(this.current, 0, index);
      const until = usageDate(this.current, 0, index + 1);
      const day = usageDayLabel(this.current);
      const events = MemoryStore.loadDay(this.ctx, day).events;
      const rows = SegmentStore.loadTranscripts(this.ctx, day);
      this.events = events.filter((item: DigestEvent) => {
        const bounds = Situation.eventRange(item, rows);
        return bounds[0] < until && bounds[1] > from;
      });
    } catch (_) {
      if (id === this.stamp) this.phase = 'error';
    }
  }

  private pick(): void {
    DatePickerDialog.show({
      start: new Date(this.source.first), end: new Date(this.source.last), selected: new Date(this.current),
      onAccept: (value: DatePickerResult) => {
        if (value.year !== undefined && value.month !== undefined && value.day !== undefined) {
          this.load(new Date(value.year, value.month, value.day).getTime(), this.weekly);
        }
      }
    });
  }

  private memories(event: number = 0): void {
    router.pushUrl({ url: 'pages/MemoryPage', params: { day: usageDayLabel(this.current), goTab: 0, goEvent: event } });
  }

  private comparison(): string {
    const old = this.report.previous;
    const diff = this.report.average - old;
    if (old < 0 || this.report.average < 0) return '';
    const ref = UiLanguage.text(this.weekly ? $r('app.string.ui_sc_last') : $r('app.string.ui_sc_7'));
    const key = diff === 0 ? $r('app.string.ui_sc_same') :
      (diff > 0 ? $r('app.string.ui_sc_more') : $r('app.string.ui_sc_less'));
    return UiLanguage.text(key, [ref, duration(Math.abs(diff))]);
  }

  private heightFor(minutes: number): number {
    const max = this.weekly ? Math.max(1, Math.max(...this.report.bars)) : 60;
    return minutes > 0 ? Math.max(4, Math.round(112 * minutes / max)) : 2;
  }

  private label(i: number): string {
    return this.weekly ? UiLanguage.text($r('app.string.ui_sc_weekdays')).split(' ')[i] :
      (i % 6 === 0 ? String(i).padStart(2, '0') : '');
  }

  @Builder
  mode(isWeek: boolean) {
    Text(isWeek ? $r('app.string.ui_sc_week') : $r('app.string.ui_sc_day')).fontSize(14)
      .fontWeight(this.weekly === isWeek ? 600 : 400)
      .fontColor(this.weekly === isWeek ? AppColors.onSelected : AppColors.sub)
      .backgroundColor(this.weekly === isWeek ? AppColors.selected : Color.Transparent)
      .layoutWeight(1).borderRadius(18).height(34).textAlign(TextAlign.Center)
      .onClick(() => { if (this.weekly !== isWeek) this.load(this.current, isWeek); })
  }

  @Builder
  dates() {
    Row({ space: 4 }) {
      this.mode(false)
      this.mode(true)
    }.width('100%').padding(4).backgroundColor(AppColors.track).borderRadius(22)
    Row() {
      Text('‹').fontSize(27).fontColor(AppColors.text).width(44).height(44).textAlign(TextAlign.Center)
        .accessibilityText(this.weekly ? $r('app.string.ui_sc_w_back') : $r('app.string.ui_sc_back'))
        .opacity(this.report.from > this.source.first ? 1 : 0.25).enabled(this.report.from > this.source.first)
        .onClick(() => { this.load(usageDate(this.report.from, -1), this.weekly); })
      Text(this.weekly ? usageDayLabel(this.report.from) + ' – ' + usageDayLabel(this.report.until - 1) :
        usageDayLabel(this.current)).fontSize(15).fontWeight(500).fontColor(AppColors.text)
        .layoutWeight(1).textAlign(TextAlign.Center).height(44).onClick(() => { this.pick(); })
      Text('›').fontSize(27).fontColor(AppColors.text).width(44).height(44).textAlign(TextAlign.Center)
        .accessibilityText(this.weekly ? $r('app.string.ui_sc_w_next') : $r('app.string.ui_sc_next'))
        .opacity(this.report.until <= this.source.last ? 1 : 0.25).enabled(this.report.until <= this.source.last)
        .onClick(() => { this.load(this.report.until, this.weekly); })
    }.width('100%')
  }

  @Builder
  appRow(item: AppMinutes, peak: number) {
    Row({ space: 10 }) {
      Text(Array.from(item.name)[0] || '·').fontSize(14).fontWeight(600).textAlign(TextAlign.Center)
        .width(34).height(34).borderRadius(11).backgroundColor(AppColors.amberSoft).fontColor(AppColors.amber)
      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(item.name).fontSize(14).fontColor(AppColors.text).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(duration(item.minutes)).fontSize(13).fontColor(AppColors.sub)
        }.width('100%')
        Row() {
          Row().width(String(Math.max(1, Math.round(item.minutes * 100 / Math.max(1, peak)))) + '%')
            .height(5).borderRadius(3).backgroundColor(AppColors.amber)
        }.width('100%').backgroundColor(AppColors.track).borderRadius(3)
      }.layoutWeight(1)
    }.width('100%')
  }

  @Builder
  headline() {
    SectionCard({}) {
      Text(this.weekly ? $r('app.string.ui_sc_avg') : $r('app.string.ui_sc_daily'))
        .fontColor(AppColors.sub).fontSize(14).width('100%')
      Text(duration(this.report.average)).fontSize(31).fontWeight(600).fontColor(AppColors.text).width('100%')
      if (this.report.previous >= 0 && this.report.average >= 0) {
        Text(this.comparison()).fontSize(13).fontColor(AppColors.sub).width('100%')
      }
      if (this.weekly) {
        Text(UiLanguage.text($r('app.string.ui_sc_total'), [duration(this.report.minutes)]))
          .fontSize(13).fontColor(AppColors.sub).width('100%')
      }
      Row({ space: this.weekly ? 12 : 3 }) {
        ForEach(this.report.bars, (value: number, index: number) => {
          Column({ space: 6 }) {
            Blank()
            if (this.weekly && value > 0) {
              Text(String(value)).fontColor(AppColors.sub).fontSize(10)
            }
            Row().width('100%').height(this.heightFor(value)).borderRadius(5)
              .backgroundColor(value === 0 ? AppColors.track :
                (this.hour === index ? AppColors.primary : AppColors.amber))
              .opacity(!this.weekly && this.hour >= 0 && this.hour !== index ? 0.4 : 1)
            Text(this.label(index)).fontColor(AppColors.sub).fontSize(10).height(16)
              .textAlign(TextAlign.Center).constraintSize({ minWidth: 20 })
          }.layoutWeight(1).height(156)
            .accessibilityText((this.weekly ? usageDayLabel(usageDate(this.report.from, index)) :
              String(index) + ':00') + ' ' + duration(value))
            .onClick(() => { this.focus(index); })
        }, (value: number, index: number) => String(this.report.from) + '-' + index + '-' + value)
      }.width('100%')
      Text(this.weekly ? $r('app.string.ui_sc_week_chart') : $r('app.string.ui_sc_day_chart'))
        .width('100%').fontColor(AppColors.faint).fontSize(12).lineHeight(18)
      if (this.report.gaps) {
        Text($r('app.string.ui_sc_gap')).fontColor(AppColors.amber).fontSize(12).lineHeight(18).width('100%')
      }
      if (this.hour >= 0) {
        Divider().color(AppColors.line).strokeWidth(0.5)
        Text(clock(usageDate(this.current, 0, this.hour)) + ' – ' +
          clock(usageDate(this.current, 0, this.hour + 1)) + ' · ' + duration(this.report.bars[this.hour]))
          .fontSize(15).fontWeight(600).fontColor(AppColors.text).width('100%')
        if (!this.selected.length) {
          Text($r('app.string.ui_sc_hour_empty')).fontSize(13).fontColor(AppColors.sub).width('100%')
        }
        ForEach(this.selected, (item: AppMinutes) => {
          this.appRow(item, this.selected[0].minutes)
        }, (item: AppMinutes) => item.pkg + '-' + this.hour + '-' + item.minutes)
        if (this.events.length) {
          Text($r('app.string.ui_sc_related')).fontSize(13).fontColor(AppColors.sub).width('100%')
          ForEach(this.events, (event: DigestEvent) => {
            Text(event.title + '  ›').fontColor(AppColors.primary).fontSize(14).width('100%').padding(4)
              .onClick(() => { this.memories(event.from); })
          }, (event: DigestEvent, index: number) => String(this.current) + '-' + this.hour + '-' + index)
        }
      }
    }
  }

  @Builder
  more(open: boolean, tap: () => void) {
    Text(open ? $r('app.string.ui_sc_hide') : $r('app.string.ui_sc_show')).fontSize(14).fontColor(AppColors.primary)
      .padding(8).onClick(tap)
  }

  @Builder
  details() {
    if (this.report.apps.length) {
      SectionCard({ title: this.weekly ? $r('app.string.ui_sc_top') : $r('app.string.ui_sc_apps') }) {
        ForEach(this.moreApps ? this.report.apps : this.report.apps.slice(0, 5), (app: AppMinutes) => {
          this.appRow(app, this.report.apps[0].minutes)
        }, (app: AppMinutes) => String(this.report.from) + '-' + app.pkg + '-' + app.minutes)
        if (this.report.apps.length > 5) {
          this.more(this.moreApps, () => { this.moreApps = !this.moreApps; })
        }
      }
    }
    if (this.report.timeline.length) {
      SectionCard({ title: $r('app.string.ui_sc_timeline') }) {
        ForEach(this.moreTimeline ? this.report.timeline : this.report.timeline.slice(0, 8), (row: UsageRow) => {
          Row({ space: 10 }) {
            Text(clock(row.from) + ' – ' + clock(row.until)).fontSize(12).fontColor(AppColors.sub)
            Text(row.name).fontSize(14).fontColor(AppColors.text).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(duration(row.minutes)).fontSize(12).fontColor(AppColors.sub)
          }.width('100%').padding({ top: 3, bottom: 3 })
        }, (row: UsageRow) => row.pkg + '-' + row.from)
        if (this.report.timeline.length > 8) {
          this.more(this.moreTimeline, () => { this.moreTimeline = !this.moreTimeline; })
        }
      }
    }
    if (this.report.playback.length) {
      SectionCard({ title: $r('app.string.ui_sc_device'), hint: $r('app.string.ui_sc_play_hint'), stacked: true }) {
        ForEach(this.morePlayback ? this.report.playback : this.report.playback.slice(0, 4), (item: PlaybackSpan) => {
          Column({ space: 4 }) {
            Text(item.title || item.name || UiLanguage.text(item.kind === 'local' ?
              $r('app.string.ui_sc_local') : $r('app.string.ui_sc_media')))
              .fontColor(AppColors.text).fontSize(14).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(clock(item.start) + ' – ' + clock(item.end) +
              (item.name && item.title ? ' · ' + item.name : '') + (item.subtitle ? ' · ' + item.subtitle : ''))
              .fontSize(12).fontColor(AppColors.sub).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (item: PlaybackSpan, index: number) => String(item.start) + '-' + index)
        if (this.report.playback.length > 4) {
          this.more(this.morePlayback, () => { this.morePlayback = !this.morePlayback; })
        }
      }
    }
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      SettingsBar({ inset: true, title: UiLanguage.text($r('app.string.ui_screen_time')),
 onBack: () => { this.navigation.close(); } })
      if (this.phase === 'ready') {
        this.dates()
      }
      Scroll() {
        Column({ space: AppMetrics.gap }) {
          if (this.phase === 'loading') {
            LoadingProgress().color(AppColors.primary).width(34).height(34)
            Text($r('app.string.ui_sc_loading')).fontColor(AppColors.sub).fontSize(14)
          } else if (this.phase === 'empty' || this.phase === 'error') {
            SectionCard({ title: this.phase === 'error' ? $r('app.string.ui_sc_error') : $r('app.string.ui_sc_none'),
              stacked: true, hint: $r('app.string.ui_sc_info') }) {
              Button($r('app.string.ui_sc_restore')).width('100%').fontColor(AppColors.onAccent)
                .backgroundColor(AppColors.primary).onClick(() => { this.navigation.next('DataPage'); })
            }
          } else {
            if (this.report.minutes > 0) {
              this.headline()
            } else {
              SectionCard({ title: this.weekly ? $r('app.string.ui_sc_week_empty') : $r('app.string.ui_sc_empty') }) {
                Text($r('app.string.ui_sc_info')).fontSize(13).fontColor(AppColors.sub).width('100%')
              }
            }
            this.details()
            if (!this.weekly) {
              Text($r('app.string.ui_sc_open')).fontColor(AppColors.primary).fontSize(14)
                .width('100%').textAlign(TextAlign.Center).padding(12).onClick(() => { this.memories(); })
            }
            if (this.report.minutes > 0) {
              Text($r('app.string.ui_sc_info')).fontSize(12).fontColor(AppColors.faint).lineHeight(18).width('100%')
            }
          }
        }.width('100%').padding({ bottom: 32 + this.bottomPad })
      }.width('100%').layoutWeight(1).align(Alignment.TopStart).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 16, right: 16 }).backgroundColor(AppColors.bg)
  }
}
