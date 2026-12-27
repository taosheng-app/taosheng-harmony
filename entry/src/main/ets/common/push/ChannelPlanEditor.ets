import { AppColors, SectionCard } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { PushTiming, PUSH_RECORD_KINDS } from '../../core/PushDaily';
import { ChannelPlan, folderKind, supportsRecords } from '../../core/push/ChannelRules';
import { topicLabel } from '../../core/push/PushContent';
import { setTiming, topicTiming } from '../../core/push/PushSchedule';
import { preset } from '../../core/push/Subscription';
import { Choices, minutePicker, SwitchRow } from './ChannelControls';
import { channelTime } from './ChannelLabels';
import { ChannelTiming } from './ChannelTiming';

@Component
export struct ChannelPlanEditor {
  @Prop kind: string;
  @Prop plan: ChannelPlan;
  changed: (plan: ChannelPlan) => void = () => {};
  private records: string[] = PUSH_RECORD_KINDS;
  @Prop hasScreenHistory: boolean = false;
  private ranges: number[] = [7, 30, 90, 365, 0];

  private update(change: (p: ChannelPlan) => void): void {
    const next = JSON.parse(JSON.stringify(this.plan)) as ChannelPlan;
    change(next);
    this.changed(next);
  }

  private record(key: string, on: boolean): void {
    this.update((p: ChannelPlan) => {
      const rows = p.sub.records;
      p.sub.records = on ? Array.from(new Set(rows.concat([key]))) : rows.filter(id => id !== key);
    });
  }

  private time(key: string, minute: number): void {
    this.update((p: ChannelPlan) => {
      if (key === 'footprint') p.sub.footprintAt = minute;
      if (key === 'sleep') p.sub.sleepAt = minute;
      if (key === 'screenTime') p.sub.screenTimeAt = minute;
      if (key === 'check') p.fullCheckAt = minute;
    });
  }

  @Builder
  recordsCard() {
    SectionCard({ title: $r('app.string.ui_ch_record') }) {
      ForEach(this.records, (key: string) => {
        SwitchRow({ label: topicLabel(key), on: this.plan.sub.records.includes(key),
          changed: (v: boolean) => { this.record(key, v); } })
      }, (key: string) => key)
      Divider().color(AppColors.hairline)
      Choices({ label: $r('app.string.ui_imp_origin'), values: ['off', 'me', 'everyone'],
        current: this.plan.sub.lines === 'all' ? 'everyone' : this.plan.sub.lines,
        changed: (key: string) => { this.update(p => { p.sub.lines = key === 'everyone' ? 'all' : key; }); } })
      SwitchRow({ label: $r('app.string.ui_ch_media'), on: this.plan.sub.excludeMedia,
        changed: (v: boolean) => { this.update(p => { p.sub.excludeMedia = v; }); } })
      SwitchRow({ label: topicLabel('topics'), on: this.plan.sub.topics,
        changed: (v: boolean) => { this.update(p => { p.sub.topics = v; }); } })
      SwitchRow({ label: topicLabel('things'), on: this.plan.sub.things,
        changed: (v: boolean) => { this.update(p => { p.sub.things = v; }); } })
    }
  }

  @Builder
  audio() {
    SectionCard({ title: topicLabel('audio'), hint: $r('app.string.ui_ch_audio_intro'), stacked: true }) {
      Choices({ values: ['off', 'speech', 'all'], current: this.plan.audio,
        changed: (v: string) => { this.update(p => { p.audio = v; }); } })
      if (this.plan.audio !== 'off') {
        Choices({ label: $r('app.string.ui_ch_audio_layout'), values: ['split', 'bundled'],
          current: this.plan.audioLayout === 'segments' ? 'split' : 'bundled',
          changed: (v: string) => { this.update(p => { p.audioLayout = v === 'split' ? 'segments' : v; }); } })
        Choices({ label: $r('app.string.ui_ch_audio_sidecar'), values: ['none', 'daily', 'segments', 'both'],
          current: this.plan.audioText, changed: (v: string) => { this.update(p => { p.audioText = v; }); } })
        if (this.kind !== 'LocalFolder') {
          SwitchRow({ label: $r('app.string.ui_ch_audio_wifi'), on: this.plan.wifiOnly,
            changed: (v: boolean) => { this.update(p => { p.wifiOnly = v; }); } })
        }
        SwitchRow({ label: $r('app.string.ui_ch_audio_charging'), on: this.plan.chargingOnly,
          changed: (v: boolean) => { this.update(p => { p.chargingOnly = v; }); } })
        SwitchRow({ label: $r('app.string.ui_ch_audio_calls'), on: this.plan.calls,
          changed: (v: boolean) => { this.update(p => { p.calls = v; }); } })
        SwitchRow({ label: $r('app.string.ui_ch_audio_imports'), on: this.plan.imports,
          changed: (v: boolean) => { this.update(p => { p.imports = v; }); } })
        Text($r('app.string.ui_ch_audio_warning')).fontSize(13).fontColor(AppColors.amber).width('100%').lineHeight(19)
      }
    }
  }

  @Builder
  whenReady(key: string, at: number, optional: boolean) {
    Row({ space: 8 }) {
      Text(key === 'check' ? $r('app.string.ui_ch_check') : topicLabel(key)).fontColor(AppColors.text)
        .fontSize(15).layoutWeight(1)
      Button(key === 'check' && at < 0 ? UiLanguage.text($r('app.string.ui_ch_off')) : channelTime(at))
        .fontSize(13).height(34).backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
        .onClick(() => { minutePicker(at, (v: number) => { this.time(key, v); }); })
      if (optional && at >= 0) {
        Button('×').fontColor(AppColors.sub).fontSize(16).height(34).width(34).padding(0)
          .backgroundColor(AppColors.cardSoft).accessibilityText(UiLanguage.text($r('app.string.ui_imp_remove')))
          .onClick(() => { this.time(key, -1); })
      }
    }.width('100%')
  }

  @Builder
  timing(key: string) {
    ChannelTiming({ topic: key, local: this.kind === 'LocalFolder', value: topicTiming(this.plan, key) as PushTiming,
      changed: (t: PushTiming) => { this.update(p => { setTiming(p, key, t); }); } })
  }

  @Builder
  schedule() {
    SectionCard({ title: $r('app.string.ui_push_when'), hint: $r('app.string.ui_ch_rule'), stacked: true }) {
      if (this.plan.sub.records.length) {
        this.timing('records')
      }
      if (this.plan.sub.lines !== 'off') {
        this.timing('lines')
      }
      if (this.plan.sub.topics) {
        this.timing('topics')
      }
      if (this.plan.sub.things) {
        this.timing('things')
      }
      if (this.plan.sub.sleep) {
        this.whenReady('sleep', this.plan.sub.sleepAt, true)
      }
      if (this.plan.sub.footprint) {
        this.whenReady('footprint', this.plan.sub.footprintAt, false)
      }
      if (this.hasScreenHistory && this.plan.sub.screenTime) {
        this.whenReady('screenTime', this.plan.sub.screenTimeAt, false)
      }
      if (supportsRecords(this.kind) && this.kind !== 'Ima') {
        if (!folderKind(this.kind) && this.kind !== 'Notion') {
          SwitchRow({ label: $r('app.string.ui_ch_delta'), on: this.plan.incremental,
            changed: (v: boolean) => { this.update(p => {
              p.incremental = v;
              if (!v) p.fullCheckAt = -1;
            }); } })
        }
        if (this.plan.incremental || folderKind(this.kind) || this.kind === 'Notion') {
          this.whenReady('check', this.plan.fullCheckAt, true)
        }
      }
    }
  }

  @Builder
  layout() {
    SectionCard({ title: $r('app.string.ui_ch_more') }) {
      if (folderKind(this.kind)) {
        Choices({ label: $r('app.string.ui_ch_folders'), values: ['category', 'day'], current: this.plan.sub.layout,
          changed: (v: string) => { this.update(p => { p.sub.layout = v; }); } })
      }
      Text($r('app.string.ui_ch_range')).fontSize(14).fontColor(AppColors.sub).width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.ranges, (days: number) => {
          Button(days ? UiLanguage.text($r('app.string.ui_store_day_count'), [String(days)]) :
            UiLanguage.text($r('app.string.ui_ch_no_limit'))).fontSize(13).height(32)
            .backgroundColor(this.plan.sub.rangeDays === days ? AppColors.primary : AppColors.cardSoft)
            .fontColor(this.plan.sub.rangeDays === days ? AppColors.onAccent : AppColors.sub)
            .margin({ right: 6, bottom: 6 })
            .onClick(() => { this.update(p => { p.sub.rangeDays = days; }); })
        }, (days: number) => String(days))
      }.width('100%')
    }
  }

  build() {
    Column({ space: 14 }) {
      if (supportsRecords(this.kind)) {
        SectionCard({ title: $r('app.string.ui_ch_template'), hint: $r('app.string.ui_ch_preset_notice'), stacked: true }) {
          Choices({ values: ['notify', 'agent', 'archive'], changed: (key: string) => {
            this.changed(preset(this.kind, key));
          } })
        }
      }
      SectionCard({ title: $r('app.string.ui_ch_what') }) {
        SwitchRow({ label: topicLabel('dailyReview'), on: this.plan.sub.dailyReview,
          changed: (v: boolean) => { this.update(p => { p.sub.dailyReview = v; }); } })
        SwitchRow({ label: topicLabel('weeklyReview'), on: this.plan.sub.weeklyReview,
          changed: (v: boolean) => { this.update(p => { p.sub.weeklyReview = v; }); } })
        SwitchRow({ label: topicLabel('skillCards'), on: this.plan.sub.skillCards,
          changed: (v: boolean) => { this.update(p => { p.sub.skillCards = v; }); } })
        SwitchRow({ label: topicLabel('reminders'), on: this.plan.sub.reminders,
          changed: (v: boolean) => { this.update(p => { p.sub.reminders = v; }); } })
        Divider().color(AppColors.hairline)
        SwitchRow({ label: topicLabel('footprint'), on: this.plan.sub.footprint,
          changed: (v: boolean) => { this.update(p => { p.sub.footprint = v; }); } })
        if (this.hasScreenHistory) {
          SwitchRow({ label: $r('app.string.ui_sc_src'), on: this.plan.sub.screenTime,
            changed: (v: boolean) => { this.update(p => { p.sub.screenTime = v; }); } })
        }
        SwitchRow({ label: topicLabel('sleep'), on: this.plan.sub.sleep,
          changed: (v: boolean) => { this.update(p => { p.sub.sleep = v; }); } })
      }
      if (supportsRecords(this.kind)) {
        this.recordsCard()
      }
      if (folderKind(this.kind)) {
        this.audio()
      }
      this.schedule()
      if (supportsRecords(this.kind)) {
        this.layout()
      }
    }.width('100%')
  }
}
