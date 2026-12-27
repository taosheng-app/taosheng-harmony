import { ChannelStore } from '../../core/push/ChannelStore';
import { RecordingTimeBound } from './RecordingTimeBound';
import { packDay, dayTime } from '../../core/recordings/RecordingSelection';
import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { AppColors } from '../../common/AppUi';
import { AppMotion } from '../../common/AppMotion';
import { Retention, RETAIN_OPTIONS, RETAIN_MAX } from '../../core/Retention';
import { CleanupPlan, ClipWindow, StorageCleanup } from '../../core/StorageCleanup';
import { UiLanguage } from '../../i18n/UiLanguage';
import { cleanupPrompt, cleanupText, reviewCleanup } from './CleanupDialog';

export function retainLabel(days: number): string {
  if (days === 0) {
    return UiLanguage.text($r('app.string.ui_store_forever'));
  }
  return UiLanguage.text($r('app.string.ui_store_day_count'), [days.toString()]);
}

@Component
export struct AudioStorageSheet {
  changed: () => void = () => {};
  toPush?: () => void;
  @State panel: boolean = false;
  @State ranged: boolean = false;
  @State more: boolean = false;
  @State start: number = 0;
  @State end: number = 0;
  @State includeStarred: boolean = false;
  @State channels: string = '';
  @State days: number = 0;
  private keep: boolean = true;
  @State visualKeep: boolean = true;
  @State custom: boolean = false;
  @State input: string = '';
  @State manual: number = 7;
  @State message: string = '';
  @State manualMessage: string = '';

  aboutToAppear(): void {
    this.reload();
    try {
      const channels = new ChannelStore(this.ctx()).list().filter(row => row.enabled && row.plan.audio !== 'off');
      if (channels.length === 1) this.channels = channels[0].name;
      else if (channels.length > 1) this.channels = UiLanguage.text($r('app.string.ui_sm_push'), [String(channels.length)]);
    } catch (_) {}
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  private reload(): void {
    const p = Retention.load(this.ctx());
    this.days = p.days;
    this.keep = p.keepStarred;
    this.visualKeep = this.keep;
    this.custom = false;
    this.input = this.days > 0 ? this.days.toString() : '';
  }

  private update(days: number, keep: boolean): void {
    const ctx = this.ctx();
    const current = Retention.load(ctx);
    this.message = '';
    this.manualMessage = '';
    if (current.days !== this.days || current.keepStarred !== this.keep) {
      this.reload();
      this.message = UiLanguage.text($r('app.string.ui_store_protection_changed'));
      return;
    }
    if (days === this.days && keep === this.keep) {
      this.reload();
      return;
    }
    const protectLess: boolean = this.keep && !keep;
    const shorten: boolean = days > 0 && (this.days === 0 || days < this.days);
    if (!protectLess && !shorten) {
      this.apply(days, keep);
      return;
    }
    const plan: CleanupPlan | undefined = days > 0 ? Retention.plan(ctx, days, keep) : undefined;
    if (plan && plan.blocked) {
      this.reload();
      this.message = cleanupPrompt(plan);
      return;
    }
    AlertDialog.show({
      cancel: () => this.reload(),
      title: $r('app.string.ui_store_apply'),
      message: (protectLess ? UiLanguage.text($r('app.string.ui_store_star_off')) + '\n' : '') +
        retainLabel(days) + (plan ? '\n' + cleanupPrompt(plan) : ''),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => this.reload() },
      secondaryButton: {
        value: $r('app.string.ui_confirm'), fontColor: AppColors.danger,
        action: () => this.apply(days, keep, plan),
      },
    });
  }

  private apply(days: number, keep: boolean, plan?: CleanupPlan): void {
    const ctx = this.ctx();
    const current = Retention.load(ctx);
    if (current.days !== this.days || current.keepStarred !== this.keep) {
      this.message = UiLanguage.text($r('app.string.ui_store_protection_changed'));
    } else if (!Retention.configure(ctx, days, keep)) {
      this.message = UiLanguage.text($r('app.string.ui_store_setting_fail'));
    } else {
      this.message = UiLanguage.text($r('app.string.ui_store_setting_ok'));
      if (plan) {
        const result = Retention.apply(ctx, plan);
        if (plan.segs || result.blocked) {
          this.message += '\n' + cleanupText(result);
        }
      }
      this.changed();
    }
    this.reload();
  }

  private clearOlder(): void {
    const ctx = this.ctx();
    const plan = StorageCleanup.plan(ctx, 'audio', this.manual, this.keep);
    reviewCleanup(ctx, plan, $r('app.string.ui_store_manual_hint'), (message: string) => {
      this.manualMessage = message;
      this.changed();
    });
  }

  @Builder
  note(label: ResourceStr) {
    Text(label).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
  }

  @Builder
  chip(label: ResourceStr, active: boolean, choose: () => void) {
    Text(label).fontSize(14).fontWeight(active ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(active ? AppColors.primary : AppColors.sub)
      .padding({ left: 13, right: 13, top: 9, bottom: 9 }).borderRadius(19)
      .backgroundColor(active ? AppColors.primarySoft : AppColors.cardSoft)
      .clickEffect(AppMotion.press()).onClick(choose)
  }

  private clearSelected(): void {
    const ctx = this.ctx();
    const now = Date.now();
    const range: ClipWindow = { from: this.ranged ? this.start : 1, until: this.ranged ? Math.min(now, this.end) : now };
    if (range.from > range.until) { this.manualMessage = UiLanguage.text($r('app.string.ui_rp_reverse')); return; }
    const plan = StorageCleanup.plan(ctx, 'clips', 0, !this.includeStarred, now, range);
    reviewCleanup(ctx, plan, $r('app.string.ui_rc_clear_help'), (message: string) => {
      this.manualMessage = message;
      this.changed();
    });
  }

  @Builder
  cleanup() {
    Column({ space: 14 }) {
      Text($r('app.string.ui_st_no_record')).fontSize(21).fontWeight(600).fontColor(AppColors.text)
      this.note($r('app.string.ui_rc_clear_help'))
      Row({ space: 9 }) {
        this.chip($r('app.string.ui_all'), !this.ranged, () => { this.ranged = false; this.manualMessage = ''; })
        this.chip($r('app.string.ui_rc_range'), this.ranged, () => { this.ranged = true; this.manualMessage = ''; })
      }.width('100%')
      if (this.ranged) {
        RecordingTimeBound({ first: true, at: this.start, change: (v: number) => { this.start = v; this.manualMessage = ''; } })
        RecordingTimeBound({ first: false, at: this.end, change: (v: number) => { this.end = v; this.manualMessage = ''; } })
        this.note(this.start <= this.end ? $r('app.string.ui_rc_through') : $r('app.string.ui_rp_reverse'))
      }
      Row({ space: 12 }) {
        Text($r('app.string.ui_rc_include')).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.includeStarred }).selectedColor(AppColors.primary)
          .onChange((v: boolean) => { this.includeStarred = v; this.manualMessage = ''; })
      }.width('100%')
      Button($r('app.string.ui_rc_preview')).fontSize(15).fontColor(AppColors.danger).backgroundColor(AppColors.dangerSoft)
        .height(44).width('100%').enabled(!this.ranged || this.start <= this.end).onClick(() => this.clearSelected())
      Button($r('app.string.ui_cancel')).fontSize(15).fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
        .height(44).width('100%').onClick(() => { this.panel = false; this.more = false; this.manualMessage = ''; })
      Text($r('app.string.ui_rc_show_more')).fontColor(AppColors.primary).fontSize(14).padding(6)
        .onClick(() => { this.more = !this.more; this.manualMessage = ''; })
      if (this.more) {
        Divider().color(AppColors.line).strokeWidth(0.5).margin({ top: 4, bottom: 4 })
        Text($r('app.string.ui_store_manual')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
        this.note($r('app.string.ui_store_manual_hint'))
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          ForEach([0, 1, 7, 30, 90], (n: number) => {
            this.chip(n === 0 ? $r('app.string.ui_store_except_today') :
              UiLanguage.text($r('app.string.ui_store_older'), [n.toString()]), this.manual === n, () => {
              this.manual = n;
              this.manualMessage = '';
            })
          }, (n: number) => n.toString())
        }.width('100%')
        Button($r('app.string.ui_store_check')).width('100%').height(46).fontSize(15)
          .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).onClick(() => this.clearOlder())
      }
      if (this.manualMessage) {
        this.note(this.manualMessage)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 20, right: 20, top: 8, bottom: 38 })
  }

  @Builder
  retention() {
    Column({ space: 12 }) {
      Text($r('app.string.ui_store_audio')).fontSize(21).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
      Text($r('app.string.ui_store_days')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
      this.note($r('app.string.ui_rc_retain'))
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        ForEach(RETAIN_OPTIONS.filter((n: number): boolean => n > 0), (d: number) => {
          this.chip(retainLabel(d), this.days === d && !this.custom, () => this.update(d, this.keep))
        }, (d: number) => d.toString())
        this.chip(!this.custom && (this.days === 0 || !RETAIN_OPTIONS.includes(this.days)) ? retainLabel(this.days) :
          UiLanguage.text($r('app.string.ui_store_custom')), this.custom || this.days === 0 || !RETAIN_OPTIONS.includes(this.days), () => { this.custom = !this.custom; })
      }.width('100%')
      if (this.custom) {
        Row({ space: 12 }) {
          TextInput({ text: this.input, placeholder: $r('app.string.ui_store_input') })
            .type(InputType.Number).maxLength(3).layoutWeight(1).fontSize(15).backgroundColor(AppColors.fill)
            .onChange((v: string) => { this.input = v; })
          Button($r('app.string.ui_save')).fontSize(15).height(40)
            .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent)
            .enabled(Number(this.input) >= 1 && Number(this.input) <= RETAIN_MAX)
            .onClick(() => this.update(Number(this.input), this.keep))
        }.width('100%')
        this.note($r('app.string.ui_rc_days'))
        Text($r('app.string.ui_store_forever')).fontSize(14).fontColor(AppColors.primary).padding(4).onClick(() => this.update(0, this.keep))
      }
      this.note($r('app.string.ui_rc_long'))
      Row({ space: 10 }) {
        Column({ space: 4 }) {
          Text($r('app.string.ui_store_keep_stars')).fontSize(15).fontColor(AppColors.text)
          this.note($r('app.string.ui_store_star_hint'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.visualKeep }).selectedColor(AppColors.primary)
          .onChange((on: boolean) => {
            if (this.keep !== on) {
              this.visualKeep = on;
              this.update(this.days, on);
            }
          })
      }.width('100%')
      if (this.toPush) {
        Row({ space: 10 }) {
          Column({ space: 4 }) {
            Text($r('app.string.ui_st_saving')).fontSize(15).fontColor(AppColors.text)
            this.note(this.channels ? $r('app.string.ui_rc_protected') : $r('app.string.ui_rc_save_other'))
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text(this.channels || UiLanguage.text($r('app.string.ui_disabled'))).fontSize(13).fontColor(AppColors.sub)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 120 })
          Text('›').fontSize(17).fontColor(AppColors.faint)
        }.width('100%').padding({ top: 5, bottom: 5 }).onClick(() => this.toPush?.())
      }
      if (this.message) {
        this.note(this.message)
      }
      Button($r('app.string.ui_st_no_record')).height(44).width('100%').fontSize(15).fontColor(AppColors.danger)
        .backgroundColor(AppColors.dangerSoft).onClick(() => {
          this.panel = true;
          this.manualMessage = '';
          this.includeStarred = false;
          this.end = Math.floor(Date.now() / 60000) * 60000;
          this.start = dayTime(packDay(this.end));
        })
      if (this.manualMessage) {
        this.note(this.manualMessage)
      }
    }.padding({ left: 20, right: 20, top: 8, bottom: 38 }).width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Scroll() {
      if (this.panel) {
        this.cleanup()
      } else {
        this.retention()
      }
    }.width('100%').scrollBar(BarState.Off)
  }
}
