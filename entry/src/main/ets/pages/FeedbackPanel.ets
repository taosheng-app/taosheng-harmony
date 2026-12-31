import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { router } from '@kit.ArkUI';
import { AppColors, AppMetrics, SectionCard } from '../common/AppUi';
import { FeedbackList, FeedbackThread } from '../common/FeedbackRows';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';
import { Deliver } from '../core/Deliver';
import { Diagnostics } from '../core/Diagnostics';
import { ProblemReport } from '../core/ProblemReport';
import { canSend, emptyDraft, FeedbackDraft, FeedbackTicket } from '../core/feedback/FeedbackData';
import { FeedbackImages } from '../core/feedback/FeedbackImages';
import { FeedbackStore } from '../core/feedback/FeedbackStore';
import { feedbackError, isBlank, reportPreview } from '../core/feedback/FeedbackText';
import { UiLanguage } from '../i18n/UiLanguage';

@Component
export struct FeedbackPanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  private ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private store: FeedbackStore = FeedbackStore.get(this.ctx);
  private scroller: Scroller = new Scroller();
  private source: string = 'settings';
  private gone: boolean = false;
  private reportSeq: number = 0;
  @State draft: FeedbackDraft = emptyDraft('', '');
  @State tickets: FeedbackTicket[] = [];
  @State preview: boolean = false;
  @State blocked: boolean = false;
  @State loading: boolean = false;
  @State job: string = '';
  @State status: string = '';
  @State warning: string = '';
  @State failed: boolean = false;

  aboutToAppear(): void {
    this.navigation.back = (): boolean => this.handleBack();
    this.gone = false;
    const params = this.navigation.embedded ? undefined : router.getParams() as Record<string, string>;
    if ((params?.['source'] ?? this.navigation.source) === 'crash') this.source = 'crash';
    if (this.load('')) this.refresh();
  }

  aboutToDisappear(): void {
    this.gone = true;
    this.cancelReport();
    if (!this.blocked && this.job !== 'send' && this.job !== 'delete') this.save();
  }

  private handleBack(): boolean {
    this.back();
    return true;
  }

  private back(): void {
    this.cancelReport();
    if (this.preview) {
      this.preview = false;
      this.top();
      return;
    }
    if (!this.blocked && this.job !== 'send' && this.job !== 'delete' && !this.save()) return;
    if (this.draft.ticket !== '' && !this.blocked && this.job === '') {
      this.load('');
    } else {
      this.navigation.close();
    }
  }

  private top(): void {
    setTimeout(() => {
      if (!this.gone) this.scroller.scrollEdge(Edge.Top);
    }, 30);
  }

  private load(id: string): boolean {
    try {
      if (id !== '') this.store.read(id);
      this.tickets = this.store.view().tickets.slice();
      this.draft = this.store.draft(id, this.source);
      this.status = isBlank(this.draft) ? '' : UiLanguage.text($r('app.string.ui_fb_draft'));
      this.warning = '';
      this.failed = false;
      this.blocked = false;
      this.preview = false;
      this.top();
      return true;
    } catch (_) {
      this.blocked = true;
      this.warning = UiLanguage.text($r('app.string.ui_fb_disk'));
      return false;
    }
  }

  private save(): boolean {
    if (this.blocked || this.draft.clientRequestId === '') return false;
    try {
      this.store.remember(this.draft);
      return true;
    } catch (_) {
      this.warning = UiLanguage.text($r('app.string.ui_fb_write'));
      return false;
    }
  }

  private async refresh(): Promise<void> {
    if (this.loading || this.job !== '') return;
    if (this.blocked && !this.load('')) return;
    this.loading = true;
    this.warning = '';
    try {
      await this.store.refresh(false);
      if (this.gone) return;
      if (this.draft.ticket !== '') this.store.read(this.draft.ticket);
      this.tickets = this.store.view().tickets.slice();
    } catch (e) {
      this.warning = feedbackError(e as Error, $r('app.string.ui_fb_error'));
    } finally {
      this.loading = false;
    }
  }

  private edit(text: string, shots: string[], report: string): void {
    this.draft = { ticket: this.draft.ticket, clientRequestId: util.generateRandomUUID().toLowerCase(),
      source: this.draft.source, text: text, screenshots: shots, diagnostics: report };
    this.status = '';
    this.warning = '';
    this.failed = false;
  }

  private open(id: string): void {
    if (this.job === '' && this.save()) this.load(id);
  }

  private async addShots(): Promise<void> {
    if (this.job !== '') return;
    this.job = 'images';
    try {
      const shots = await FeedbackImages.pick(3 - this.draft.screenshots.length);
      if (shots.length > 0 && !this.gone) {
        this.edit(this.draft.text, this.draft.screenshots.concat(shots), this.draft.diagnostics);
        this.save();
      }
    } catch (_) {
      this.warning = UiLanguage.text($r('app.string.ui_fb_images_fail'));
    } finally {
      this.job = '';
    }
  }

  private cancelReport(): void {
    if (this.job !== 'report') return;
    this.reportSeq++;
    this.job = '';
  }

  private async attach(): Promise<void> {
    if (this.job !== '' || !this.save()) return;
    const seq = ++this.reportSeq;
    this.job = 'report';
    try {
      if (!this.draft.diagnostics) {
        const raw = await ProblemReport.recent(this.ctx);
        if (this.gone || seq !== this.reportSeq) return;
        const text = reportPreview(raw);
        if (!text) throw new Error('empty_report');
        this.edit(this.draft.text, this.draft.screenshots, text);
        this.save();
      }
      this.preview = true;
      this.top();
    } catch (_) {
      if (seq === this.reportSeq) this.warning = UiLanguage.text($r('app.string.ui_ab_failed'));
    } finally {
      if (seq === this.reportSeq) this.job = '';
    }
  }

  private async exportReport(): Promise<void> {
    if (this.job !== '') return;
    this.job = 'export';
    try {
      this.status = await Diagnostics.export(this.ctx);
    } catch (_) {
      this.warning = UiLanguage.text($r('app.string.ui_ab_failed'));
    } finally {
      this.job = '';
    }
  }

  private async send(): Promise<void> {
    if (this.job !== '' || this.blocked || !canSend(this.draft) || !this.save()) return;
    this.job = 'send';
    const isNew = this.draft.ticket === '';
    this.warning = '';
    this.status = '';
    try {
      const id = await this.store.send(this.draft);
      if (this.gone) return;
      if (this.load(isNew ? '' : id)) {
        this.status = isNew ? UiLanguage.text($r('app.string.ui_fb_done'), [id]) :
          UiLanguage.text($r('app.string.ui_fb_extra'));
      }
    } catch (e) {
      this.failed = true;
      this.warning = feedbackError(e as Error, $r('app.string.ui_fb_no_send'));
    } finally {
      this.job = '';
    }
  }

  private discard(): void {
    if (this.job !== '') return;
    AlertDialog.show({
      title: $r('app.string.ui_fb_discard'), message: $r('app.string.ui_fb_discard_q'),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_fb_discard'), fontColor: AppColors.danger, action: () => {
        this.edit('', [], '');
        this.save();
      } }
    });
  }

  private async remove(id: string): Promise<void> {
    if (this.job !== '') return;
    this.job = 'delete';
    try {
      await this.store.remove(id);
      if (!this.gone) this.load('');
    } catch (_) {
      this.warning = UiLanguage.text($r('app.string.ui_fb_delete_error'));
    } finally {
      this.job = '';
    }
  }

  private confirmDelete(): void {
    const id = this.draft.ticket;
    if (id === '' || this.job !== '') return;
    AlertDialog.show({
      title: $r('app.string.ui_fb_delete'), message: $r('app.string.ui_fb_remove_note'),
      primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.ui_delete'), fontColor: AppColors.danger, action: () => {
        this.remove(id);
      } }
    });
  }

  @Builder
  attachments() {
    Row({ space: 10 }) {
      ForEach(this.draft.screenshots, (shot: string, i: number) => {
        Stack({ alignContent: Alignment.TopEnd }) {
          Image('data:image/jpeg;base64,' + shot).width(62).height(62).borderRadius(12).objectFit(ImageFit.Cover)
          Button('×').fontSize(16).width(25).height(25).padding(0).fontColor(AppColors.onAction)
            .backgroundColor(AppColors.action).enabled(this.job === '')
            .accessibilityText(UiLanguage.text($r('app.string.ui_fb_remove'), [String(i + 1)]))
            .onClick(() => {
              const shots = this.draft.screenshots.slice();
              shots.splice(i, 1);
              this.edit(this.draft.text, shots, this.draft.diagnostics);
              this.save();
            })
        }
      }, (shot: string, i: number): string => String(i) + '-' + shot.length + '-' + shot.slice(-42))
      if (this.draft.screenshots.length < 3) {
        Button('＋').width(62).height(62).fontSize(24).fontColor(AppColors.sub)
          .accessibilityText(UiLanguage.text($r('app.string.ui_fb_add'))).backgroundColor(AppColors.fill)
          .borderRadius(12).onClick(() => { this.addShots(); }).enabled(this.job === '')
      }
      Blank()
    }.width('100%')
    Row({ space: 12 }) {
      Text($r('app.string.ui_fb_diagnostics')).fontSize(14).fontColor(AppColors.text).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.job === 'report' || this.draft.diagnostics !== '' })
        .selectedColor(AppColors.primary).enabled(this.job === '' || this.job === 'report')
        .accessibilityText(UiLanguage.text($r('app.string.ui_fb_diagnostics')))
        .onChange((checked: boolean) => {
          if (checked) {
            this.attach();
          } else {
            this.cancelReport();
            this.edit(this.draft.text, this.draft.screenshots, '');
            this.save();
          }
        })
    }.width('100%')
    if (this.draft.diagnostics !== '') {
      Text($r('app.string.ui_fb_preview')).fontSize(13).fontColor(AppColors.primary)
        .padding({ top: 5, bottom: 5 }).width('100%').onClick(() => { this.attach(); })
    }
  }

  @Builder
  editor() {
    SectionCard({ title: this.draft.ticket === '' ? $r('app.string.ui_fb_main') : $r('app.string.ui_fb_follow') }) {
      Column({ space: 12 }) {
        TextArea({ text: this.draft.text, placeholder: this.draft.ticket === '' ?
          $r('app.string.ui_fb_prompt') : $r('app.string.ui_fb_follow') })
          .fontSize(15).fontColor(AppColors.text).placeholderColor(AppColors.faint).backgroundColor(AppColors.fill)
          .padding(14).borderRadius(14).width('100%').constraintSize({ minHeight: this.draft.ticket === '' ? 118 : 75,
            maxHeight: 240 }).maxLength(4000).enabled(this.job === '' || this.job === 'report')
          .onChange((text: string) => {
            if (text !== this.draft.text) this.edit(text, this.draft.screenshots, this.draft.diagnostics);
          })
          .onBlur(() => { if ((this.job === '' || this.job === 'report') && !this.blocked) this.save(); })
        this.attachments()
        Text(this.draft.ticket === '' ? $r('app.string.ui_fb_explain') : $r('app.string.ui_fb_tip'))
          .fontSize(12).lineHeight(18).fontColor(AppColors.sub).width('100%')
        if (this.status !== '') {
          Text(this.status).fontSize(13).fontColor(AppColors.primary).width('100%')
        }
        if (this.warning !== '') {
          Text(this.warning).fontSize(13).fontColor(AppColors.danger).width('100%')
        }
        Button(this.job === 'send' ? $r('app.string.ui_fb_sending') : this.job !== '' ?
          $r('app.string.ui_fb_preparing') : this.draft.ticket === '' ? $r('app.string.ui_fb_submit') :
          $r('app.string.ui_fb_send')).width('100%').height(46).fontSize(15).backgroundColor(AppColors.action)
          .fontColor(AppColors.onAction).enabled(canSend(this.draft) && this.job === '').onClick(() => { this.send(); })
        if (!isBlank(this.draft)) {
          Text($r('app.string.ui_fb_discard')).fontSize(13).fontColor(AppColors.sub)
            .width('100%').textAlign(TextAlign.Center).padding(6).onClick(() => { this.discard(); })
        }
        if (this.failed) {
          Text($r('app.string.ui_fb_backup')).fontColor(AppColors.faint).fontSize(12).width('100%')
          Button($r('app.string.ui_ab_export')).height(40).fontSize(14).fontColor(AppColors.primary)
            .backgroundColor(AppColors.primarySoft).onClick(() => { this.exportReport(); })
        }
      }.width('100%')
    }
  }

  @Builder
  diagnostics() {
    SectionCard({ title: $r('app.string.ui_fb_report') }) {
      Column({ space: 12 }) {
        Text($r('app.string.ui_fb_preview_tip')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
        Text(this.draft.diagnostics).fontSize(12).lineHeight(18).fontColor(AppColors.text).width('100%')
          .copyOption(CopyOptions.LocalDevice)
      }.width('100%')
    }
  }

  private action(): void {
    if (this.preview) {
      Deliver.copyText(this.draft.diagnostics).then((ok: boolean) => {
        this.getUIContext().getPromptAction().showToast({
          message: UiLanguage.text(ok ? $r('app.string.ui_copied') : $r('app.string.ui_copy_failed'))
        });
      });
    } else {
      this.refresh();
    }
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      SettingsBar({ inset: true, title: UiLanguage.text(this.preview ? $r('app.string.ui_fb_preview') : this.draft.ticket === '' ?
        $r('app.string.ui_feedback') : $r('app.string.ui_fb_title')), onBack: () => { this.back(); },
        actionText: UiLanguage.text(this.preview ? $r('app.string.ui_copy') : $r('app.string.ui_refresh')),
        onAction: () => { this.action(); } })
      Scroll(this.scroller) {
        Column({ space: AppMetrics.gap }) {
          if (this.preview) {
            this.diagnostics()
          } else if (this.blocked) {
            Text(this.warning).fontSize(14).fontColor(AppColors.danger).width('100%')
          } else {
            if (this.loading) {
              Text($r('app.string.ui_fb_check')).fontSize(12).fontColor(AppColors.faint)
            }
            if (this.draft.ticket !== '') {
              ForEach(this.tickets.filter((ticket: FeedbackTicket): boolean => ticket.id === this.draft.ticket),
                (ticket: FeedbackTicket) => {
                  FeedbackThread({ ticket: ticket })
                }, (ticket: FeedbackTicket): string => ticket.id + '-' + ticket.updatedAt + '-' + ticket.messages.length)
            }
            this.editor()
            if (this.draft.ticket === '') {
              FeedbackList({ tickets: this.tickets, onOpen: (id: string) => { this.open(id); } })
            } else {
              Text($r('app.string.ui_delete')).fontSize(14).fontColor(AppColors.danger).width('100%')
                .padding(12).textAlign(TextAlign.Center).onClick(() => { this.confirmDelete(); })
            }
          }
        }.width('100%').padding({ bottom: 44 + this.bottomPad })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 16, right: 16 }).backgroundColor(AppColors.bg)
  }
}
