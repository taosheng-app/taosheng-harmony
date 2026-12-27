import { ConnectionAction, PairedInfo } from '../link/PairedInfo';
import { common } from '@kit.AbilityKit';
import { AppColors, AppMetrics } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { ClawService } from '../../core/claw/ClawService';
import { elapsed } from '../../core/claw/ClawAccess';
import { clawView, ClawView } from '../../core/claw/ClawSession';

@Component
export struct WeChatGlyph {
  @Prop active: boolean = false;

  build() {
    Stack() {
      Stack() {
        Ellipse({ width: 19, height: 16 }).fill(AppColors.primary)
        Row({ space: 4 }) {
          Circle({ width: 2, height: 2 }).fill(AppColors.card)
          Circle({ width: 2, height: 2 }).fill(AppColors.card)
        }.offset({ y: -2 })
      }.offset({ x: -4, y: -3 })
      Ellipse({ width: 16, height: 13 }).fill(this.active ? AppColors.primary : AppColors.card)
        .stroke(this.active ? AppColors.card : AppColors.primary).strokeWidth(1.5).offset({ x: 5, y: 4 })
      Row({ space: 3 }) {
        Circle({ width: 2, height: 2 }).fill(this.active ? AppColors.card : AppColors.primary)
        Circle({ width: 2, height: 2 }).fill(this.active ? AppColors.card : AppColors.primary)
      }.offset({ x: 5, y: 3 })
    }.width(40).height(40).borderRadius(12).backgroundColor(AppColors.primarySoft)
  }
}

@Component
export struct WeChatCard {
  @StorageProp('officialAccountRefresh') @Watch('sync') wallet: number = 0;
  @StorageProp('wechatRefresh') @Watch('sync') change: number = 0;
  @StorageProp('appForeground') @Watch('sync') foreground: boolean = true;
  @State view: ClawView = clawView();
  @State shown: boolean = false;
  @State allowed: boolean = false;
  @State sheet: boolean = false;
  @State removing: boolean = false;
  @State seconds: number = 0;
  private timer: number = -1;
  private service?: ClawService;

  aboutToAppear(): void {
    try {
      this.service = ClawService.get(getContext(this) as common.UIAbilityContext);
      this.sync();
    } catch (_) { this.shown = false; }
  }

  aboutToDisappear(): void {
    clearInterval(this.timer);
    this.service?.cancelPairing();
  }

  private sync(): void {
    clearInterval(this.timer);
    const service = this.service;
    if (!service) return;
    service.refresh();
    this.view = service.state();
    this.shown = service.visible();
    this.allowed = service.allowed();
    this.tick();
    if (this.foreground && this.view.until) this.timer = setInterval(() => this.tick(), 1000);
  }

  private tick(): void {
    this.seconds = Math.max(0, Math.ceil((this.view.until - elapsed()) / 1000));
    if (this.seconds === 0 && this.view.until > 0) this.service?.refresh();
  }

  private stage(): boolean {
    return !this.view.bound && ['checking', 'scan', 'code'].includes(this.view.phase);
  }

  private hint(): string {
    if (this.view.message) return this.view.message;
    if (!this.view.bound) return UiLanguage.text($r('app.string.ui_wx_sub'));
    if (this.view.phase === 'checking') return UiLanguage.text($r('app.string.ui_wx_check_hint'));
    if (!this.view.latest) return this.allowed ? UiLanguage.text($r('app.string.ui_wx_fast')) : UiLanguage.text($r('app.string.ui_wx_detail'));
    return this.view.latest === this.view.until ? UiLanguage.text($r('app.string.ui_wx_end_hint')) : UiLanguage.text($r('app.string.ui_wx_renew_hint'));
  }

  private left(): string {
    return UiLanguage.text($r('app.string.ui_wx_left'), [String(Math.floor(this.seconds / 60)), String(this.seconds % 60).padStart(2, '0')]);
  }

  @Builder
  header() {
    Row({ space: 8 }) {
      Text($r('app.string.ui_wx_title')).fontSize(16).fontWeight(600).fontColor(AppColors.text).layoutWeight(1)
      if (this.view.phase === 'checking' || this.stage()) {
        Text(this.stage() && this.view.phase !== 'checking' ? $r('app.string.ui_wx_code') : $r('app.string.ui_wx_check'))
          .fontSize(12).fontColor(AppColors.primary)
      } else if (!this.view.bound) {
        ConnectionAction({ paired: false, action: () => { this.sheet = true; } })
      } else {
        Text($r('app.string.ui_wx_hold')).fontSize(12).fontColor(AppColors.sub)
      }
    }.width('100%')
  }

  @Builder
  pairSteps() {
    if (this.view.qr) {
      Text($r('app.string.ui_wx_first')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
      QRCode(this.view.qr).width(210).height(210).color('#111111').backgroundColor('#FFFFFF')
        .padding(12).accessibilityText($r('app.string.ui_wx_qr'))
      Text($r('app.string.ui_wx_pic')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
    } else if (this.view.code) {
      Text($r('app.string.ui_wx_next')).fontSize(15).lineHeight(22).fontColor(AppColors.text).width('100%')
      Text(this.view.code).fontSize(34).fontWeight(600).letterSpacing(7).fontColor(AppColors.primary)
      Text($r('app.string.ui_wx_private')).fontSize(14).lineHeight(20).fontColor(AppColors.amber)
    } else {
      LoadingProgress().width(32).height(32)
      Text($r('app.string.ui_wx_checking')).fontSize(14).fontColor(AppColors.sub)
    }
    if (this.view.until) {
      Text(this.left()).fontSize(13).fontColor(AppColors.sub)
    }
    Button($r('app.string.ui_wx_cancel')).width('100%').fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
      .onClick(() => { this.service?.cancelPairing(); this.sheet = false; })
  }

  @Builder
  controls() {
    if (this.view.message) {
      Text(this.view.message).fontSize(14).lineHeight(20).fontColor(AppColors.danger).width('100%')
    }
    if (this.view.latest) {
      Row({ space: 6 }) {
        Text(this.view.phase === 'working' ? $r('app.string.ui_wx_work') : this.view.phase === 'retry' ? $r('app.string.ui_wx_retry') : $r('app.string.ui_wx_online'))
          .fontWeight(600).fontSize(15).fontColor(AppColors.primary).layoutWeight(1)
        Text(this.left()).fontSize(14).fontColor(AppColors.primary)
      }.width('100%')
      Text(this.view.until === this.view.latest ? $r('app.string.ui_wx_end') : $r('app.string.ui_wx_renew_short')).fontSize(14)
        .lineHeight(20).fontColor(AppColors.sub).width('100%')
      Button($r('app.string.ui_wx_stop')).width('100%').fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
        .onClick(() => this.service?.pause())
    } else {
      Text(this.view.bound ? $r('app.string.ui_wx_bound') : $r('app.string.ui_wx_first_bound')).fontSize(15).lineHeight(22).fontColor(AppColors.text).width('100%')
      Text($r('app.string.ui_wx_renew')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
      if (this.view.bound) {
        Button(this.view.phase === 'checking' ? $r('app.string.ui_wx_check') : $r('app.string.ui_wx_start')).width('100%')
          .fontColor(AppColors.onAccent).backgroundColor(AppColors.primary)
          .enabled(this.allowed && this.view.phase !== 'checking').onClick(() => this.service?.resume())
      }
    }
    Text($r('app.string.ui_wx_try')).fontSize(16).fontWeight(600).fontColor(AppColors.text).width('100%')
    Column({ space: 8 }) {
      Text($r('app.string.ui_wx_ex1')).fontSize(14).lineHeight(20).fontColor(AppColors.text).width('100%')
      Text($r('app.string.ui_wx_ex2')).fontSize(14).lineHeight(20).fontColor(AppColors.text).width('100%')
      Text($r('app.string.ui_wx_ex3')).fontSize(14).lineHeight(20).fontColor(AppColors.text).width('100%')
    }.padding(16).width('100%').backgroundColor(AppColors.cardSoft).borderRadius(16)
    Text($r('app.string.ui_wx_explain')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
    Text($r('app.string.ui_wx_files')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
    Text($r('app.string.ui_wx_run')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
    if (this.view.bound) {
      Button($r('app.string.ui_wx_unlink')).width('100%').backgroundColor(AppColors.dangerSoft).fontColor(AppColors.danger)
        .onClick(() => { this.removing = true; })
    } else if (this.allowed) {
      Button($r('app.string.ui_wx_pair')).width('100%').backgroundColor(AppColors.primary).fontColor(AppColors.onAccent)
        .onClick(() => this.service?.pair())
    }
    if (!this.allowed && !this.view.latest) {
      Text($r('app.string.ui_wx_locked')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
    }
  }

  @Builder
  details() {
    Scroll() {
      Column({ space: 15 }) {
        Text(this.removing ? $r('app.string.ui_wx_remove_q') : this.view.qr ? $r('app.string.ui_wx_scan_title') :
          this.view.code ? $r('app.string.ui_wx_code_title') : $r('app.string.ui_wx_title'))
          .fontSize(20).fontWeight(600).lineHeight(26).fontColor(AppColors.text).width('100%')
        if (this.removing) {
          Text($r('app.string.ui_wx_remove_body')).fontSize(15).lineHeight(22).fontColor(AppColors.text).width('100%')
          Button($r('app.string.ui_wx_unlink')).width('100%').backgroundColor(AppColors.danger).fontColor('#FFFFFF')
            .onClick(() => { this.removing = false; this.service?.remove(); if (!this.view.bound) this.sheet = false; })
          Button($r('app.string.ui_cancel')).width('100%').backgroundColor(AppColors.cardSoft).fontColor(AppColors.text)
            .onClick(() => { this.removing = false; })
        } else if (this.stage()) {
          this.pairSteps()
        } else {
          this.controls()
        }
      }.width('100%').padding({ left: 22, right: 22, top: 14, bottom: 32 })
    }.scrollBar(BarState.Off).width('100%')
  }

  build() {
    Column() {
      if (this.shown) {
        if (this.view.bound && (this.allowed || this.view.latest > 0)) {
          Row({ space: 10 }) {
            WeChatGlyph({ active: this.view.latest > 0 })
            PairedInfo({ remaining: this.seconds * 1000, busy: this.view.phase === 'checking',
              hint: this.hint(), warning: !!this.view.message })
            if (this.view.phase !== 'checking') {
              ConnectionAction({ active: this.view.latest > 0, action: () => {
                if (this.view.latest) this.service?.pause();
                else this.service?.resume();
              } })
            }
          }.width('100%').padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .backgroundColor(AppColors.card).borderRadius(AppMetrics.cardRadius)
          .onClick(() => { this.sheet = true; })
        } else {
          Row({ space: 12 }) {
            WeChatGlyph()
            Column({ space: 4 }) {
              this.header()
              Text(this.hint()).fontSize(13).lineHeight(18).width('100%')
                .fontColor(this.view.message ? AppColors.danger : AppColors.sub)
            }.layoutWeight(1)
            Text('›').fontSize(16).fontColor(AppColors.faint)
          }.width('100%').padding({ left: 18, right: 18, top: 16, bottom: 16 })
          .backgroundColor(AppColors.card).borderRadius(AppMetrics.cardRadius)
          .onClick(() => { this.sheet = true; })
        }
      }
    }.width('100%').visibility(this.shown ? Visibility.Visible : Visibility.None)
    .bindSheet($$this.sheet, this.details(), {
      height: SheetSize.FIT_CONTENT, dragBar: true, showClose: false, backgroundColor: AppColors.card,
      onDisappear: () => {
        this.removing = false;
        this.service?.cancelPairing();
      }
    })
  }
}
