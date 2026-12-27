import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { AsrRouter } from '../../core/AsrRouter';
import { AppFlags } from '../../core/Settings';
import { DigestEvent } from '../../core/Digest';
import { Redo, RedoEstimate, RedoOpts, REDO_DIGEST, REDO_TRANS, REDO_TRANS_DIGEST, REDO_MERGE } from '../../core/Redo';
import { UiLanguage } from '../../i18n/UiLanguage';
import { LOCAL_MERGE, RedoChoice, canRedo, modelChoices, redoDuration, speechChoices } from './RedoChoices';

@Component
export struct RedoForm {
  day: string = '';
  events: DigestEvent[] = [];
  segments: string[] = [];
  merge: boolean = false;
  preferLocal: boolean = false;
  allowTextOnly: boolean = false;
  onCancel: () => void = () => {};
  onStart: (scope: string, options: RedoOpts) => void = () => {};
  @State private scope: string = REDO_DIGEST;
  @State private source: string = '';
  @State private model: string = '';
  @State private speech: RedoChoice[] = [];
  @State private models: RedoChoice[] = [];
  @State private estimate: RedoEstimate | undefined = undefined;
  private fallback: boolean = false;

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.source = AsrRouter.current();
    if (this.segments.length === 0) {
      this.models = modelChoices(ctx, this.merge, this.preferLocal);
      this.model = this.models.find((r: RedoChoice): boolean => r.current)?.id ?? '';
      this.fallback = AppFlags.digestFailover &&
        this.models.filter((r: RedoChoice): boolean => r.id !== LOCAL_MERGE && r.ready).length > 1;
    }
    this.setScope(this.merge ? REDO_MERGE : (this.segments.length > 0 ? REDO_TRANS : REDO_DIGEST));
  }

  private setScope(scope: string): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.scope = scope;
    if (this.needsSpeech() && this.speech.length === 0) {
      this.speech = speechChoices(ctx);
    }
    this.estimate = this.segments.length > 0 ? Redo.estimateSegments(ctx, this.day, this.segments) :
      Redo.estimate(ctx, this.day, this.events, scope);
  }

  private needsSpeech(): boolean {
    return this.scope === REDO_TRANS_DIGEST || this.scope === REDO_TRANS;
  }

  private ready(): boolean {
    return canRedo(this.scope, this.estimate, this.speech, this.source, this.models, this.model);
  }

  private title(): string {
    if (this.segments.length > 0) {
      return UiLanguage.text($r('app.string.ui_redo_raw_header'));
    }
    return UiLanguage.text(this.merge ? $r('app.string.ui_redo_merge_title') : $r('app.string.ui_redo_title'),
      [`${this.events.length}`]);
  }

  private estimateLine(est: RedoEstimate): string {
    const values: string[] = [UiLanguage.text($r('app.string.ui_redo_lines'), [`${est.lines}`])];
    if (this.needsSpeech() && est.audioMs > 0) {
      values.push(UiLanguage.text($r('app.string.ui_redo_audio'), [redoDuration(est.audioMs)]));
    }
    if (est.etaMs > 0 && this.model !== LOCAL_MERGE && !(this.needsSpeech() && est.parts <= est.expiredParts)) {
      values.push(UiLanguage.text($r('app.string.ui_redo_eta'), [redoDuration(est.etaMs)]));
    }
    return values.join(' · ');
  }

  @Builder
  private segment(label: Resource, value: string) {
    Text(label).fontSize(14).fontWeight(this.scope === value ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(this.scope === value ? AppColors.text : AppColors.sub)
      .textAlign(TextAlign.Center).constraintSize({ minHeight: 42 }).padding(6).layoutWeight(1)
      .backgroundColor(this.scope === value ? AppColors.card : Color.Transparent).borderRadius(12)
      .accessibilitySelected(this.scope === value)
      .onClick(() => this.setScope(value))
  }

  private selected(option: RedoChoice, isSpeech: boolean): boolean {
    return option.ready && option.id === (isSpeech ? this.source : this.model);
  }

  @Builder
  private choice(option: RedoChoice, isSpeech: boolean) {
    Row({ space: 12 }) {
      Stack() {
        Circle().width(18).height(18).fill(this.selected(option, isSpeech) ? AppColors.primary : AppColors.line)
        if (this.selected(option, isSpeech)) {
          Circle().width(7).height(7).fill(AppColors.onAccent)
        }
      }
      Column({ space: 3 }) {
        Text(option.title).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(option.ready ? AppColors.text : AppColors.faint)
          .width('100%').maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (option.note) {
          Text(option.note).fontSize(12).fontColor(AppColors.sub).width('100%')
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }
    .width('100%').constraintSize({ minHeight: 48 }).padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .backgroundColor(this.selected(option, isSpeech) ? AppColors.primarySoft : AppColors.cardSoft).borderRadius(16)
    .accessibilityGroup(true).accessibilitySelected(this.selected(option, isSpeech))
    .enabled(option.ready)
    .onClick(() => {
      if (option.ready) {
        if (isSpeech) {
          this.source = option.id;
        } else {
          this.model = option.id;
        }
      }
    })
  }

  @Builder
  private notice(est: RedoEstimate) {
    Column({ space: 5 }) {
      Text(this.estimateLine(est)).fontSize(14).fontColor(AppColors.sub).width('100%')
      if (est.mergeReason) {
        Text(est.mergeReason).fontSize(13).fontColor(AppColors.danger).width('100%')
      }
      if (this.needsSpeech() && est.expiredParts > 0) {
        Text(est.expiredParts === est.parts ? UiLanguage.text($r('app.string.ui_redo_expired_all')) :
          UiLanguage.text($r('app.string.ui_redo_expired'), [`${est.expiredParts}`]))
          .fontSize(13).fontColor(AppColors.amber).width('100%')
      }
      if (this.needsSpeech() && est.editedLines > 0) {
        Text(UiLanguage.text($r('app.string.ui_redo_overwrite_lines'), [`${est.editedLines}`]))
          .fontSize(13).fontColor(AppColors.amber).width('100%')
      }
      if (this.scope !== REDO_TRANS && est.editedEvents > 0) {
        Text(UiLanguage.text($r('app.string.ui_redo_overwrite_events'), [`${est.editedEvents}`]))
          .fontSize(13).fontColor(AppColors.amber).width('100%')
      }
      Text($r('app.string.ui_redo_keep')).fontSize(12).fontColor(AppColors.sub).width('100%')
    }.width('100%').padding(14).backgroundColor(AppColors.cardSoft).borderRadius(16)
  }

  build() {
    Column({ space: 14 }) {
      Text(this.title()).fontSize(21).fontWeight(FontWeight.Bold).fontColor(AppColors.text).width('100%')
      Scroll() {
        Column({ space: 9 }) {
          if (this.segments.length === 0 && !this.merge) {
            Row({ space: 3 }) {
              this.segment($r('app.string.ui_redo_digest_only'), REDO_DIGEST)
              this.segment($r('app.string.ui_redo_scope_both'), REDO_TRANS_DIGEST)
              if (this.allowTextOnly) {
                this.segment($r('app.string.ui_redo_trans_only'), REDO_TRANS)
              }
            }.width('100%').padding(4).backgroundColor(AppColors.cardSoft).borderRadius(16)
          }
          Text(this.merge ? $r('app.string.ui_redo_for_merge') : (this.scope === REDO_TRANS ?
            $r('app.string.ui_redo_for_text') : (this.needsSpeech() ? $r('app.string.ui_redo_for_both') :
            $r('app.string.ui_redo_for_events'))))
            .width('100%').fontSize(13).fontColor(AppColors.sub)
          if (this.needsSpeech()) {
            Text($r('app.string.ui_redo_choose_asr')).fontSize(13).fontColor(AppColors.sub).margin({ top: 7 })
            ForEach(this.speech, (r: RedoChoice) => {
              this.choice(r, true)
            }, (r: RedoChoice): string => r.id)
          }
          if (this.scope !== REDO_TRANS) {
            Text(this.merge ? $r('app.string.ui_redo_choose_merge') : $r('app.string.ui_redo_choose_digest'))
              .fontSize(13).fontColor(AppColors.sub).margin({ top: 7 })
            ForEach(this.models, (r: RedoChoice) => {
              this.choice(r, false)
            }, (r: RedoChoice): string => r.id)
            if (this.model === '') {
              Text($r('app.string.ui_redo_no_llm')).fontSize(13).fontColor(AppColors.amber)
            } else if (this.model !== LOCAL_MERGE && this.fallback) {
              Text($r('app.string.ui_redo_failover')).fontSize(12).fontColor(AppColors.sub)
            }
          }
          if (this.estimate !== undefined) {
            this.notice(this.estimate)
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 6 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
      Row({ space: 10 }) {
        Button($r('app.string.ui_cancel')).fontSize(15).layoutWeight(1).height(48)
          .backgroundColor(AppColors.cardSoft).fontColor(AppColors.text).onClick(() => this.onCancel())
        Button(this.merge ? $r('app.string.ui_redo_merge_go') : $r('app.string.ui_action_start'))
          .fontSize(15).height(48).layoutWeight(1.4).backgroundColor(AppColors.primary)
          .fontColor(AppColors.onAccent).enabled(this.ready()).opacity(this.ready() ? 1 : 0.42)
          .onClick(() => {
            if (this.ready()) {
              this.onStart(this.scope, { asrSource: this.source, localMerge: this.model === LOCAL_MERGE,
                llmProviderId: this.model === LOCAL_MERGE ? '' : this.model });
            }
          })
      }.width('100%')
    }.width('100%').height('100%').padding({ left: 20, right: 20, top: 6, bottom: 24 })
  }
}
