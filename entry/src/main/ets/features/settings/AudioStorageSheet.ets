import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { AppColors } from '../../common/AppUi';
import { AppMotion } from '../../common/AppMotion';
import { Retention, RETAIN_OPTIONS, RETAIN_MAX } from '../../core/Retention';
import { CleanupPlan, StorageCleanup } from '../../core/StorageCleanup';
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
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  private reload(): void {
    const p = Retention.load(this.ctx());
    this.days = p.days;
    this.keep = p.keepStarred;
    this.visualKeep = this.keep;
    this.custom = !RETAIN_OPTIONS.includes(this.days);
    this.input = this.custom ? this.days.toString() : '';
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

  private clear(auto: boolean): void {
    const ctx = this.ctx();
    const plan = auto ? Retention.plan(ctx, this.days, this.keep) :
      StorageCleanup.plan(ctx, 'audio', this.manual, this.keep);
    reviewCleanup(ctx, plan, auto ? $r('app.string.ui_store_retention_hint') :
      $r('app.string.ui_store_manual_hint'), (message: string) => {
      this.manualMessage = auto ? '' : message;
      this.message = auto ? message : '';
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

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text($r('app.string.ui_store_clip')).fontSize(21).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
        Text($r('app.string.ui_store_days')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
        this.note($r('app.string.ui_store_retention_hint'))
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          ForEach(RETAIN_OPTIONS, (d: number) => {
            this.chip(retainLabel(d), this.days === d && !this.custom, () => this.update(d, this.keep))
          }, (d: number) => d.toString())
          this.chip($r('app.string.ui_store_custom'), this.custom, () => { this.custom = true; })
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
        }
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
        if (this.days > 0) {
          Text($r('app.string.ui_store_now')).fontSize(15).fontColor(AppColors.primary)
            .padding({ top: 8, bottom: 8 }).onClick(() => this.clear(true))
        }
        if (this.message) {
          this.note(this.message)
        }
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
          .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).onClick(() => this.clear(false))
        if (this.manualMessage) {
          this.note(this.manualMessage)
        }
      }.padding({ left: 20, right: 20, top: 8, bottom: 38 }).width('100%').alignItems(HorizontalAlign.Start)
    }.height('100%').width('100%').scrollBar(BarState.Off)
  }
}
