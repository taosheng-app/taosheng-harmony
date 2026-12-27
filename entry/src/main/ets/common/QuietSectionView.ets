/**
 * 录音管理「停录时段」分节（对齐原版 VerifyScreen.QuietSection / QuietRuleSheet）。
 *
 * 每条一行（名字 / 时间 / 重复 / 开关），点行弹面板编辑，底部「添加时段」；
 * 新增给 4 个常用模板；删除二次确认。逻辑复用鸿蒙 Quiet / QuietResume 内核。
 */
import { promptAction } from '@kit.ArkUI';
import { UiLanguage } from '../i18n/UiLanguage';
import { AppFlags } from '../core/Settings';
import { NightAuto } from '../core/NightAuto';
import { common } from '@kit.AbilityKit';
import { AppColors, AppMetrics } from './AppUi';
import { Quiet, QuietRule, QuietWindow, ALL_DAYS, WORKDAYS, WEEKEND } from '../core/Quiet';
import { QuietResume } from '../core/QuietResume';

interface QuietTemplate {
  name: string;
  startMinute: number;
  endMinute: number;
  days: number;
}

const TEMPLATES: QuietTemplate[] = [
  { name: '夜间停录', startMinute: 23 * 60, endMinute: 7 * 60, days: ALL_DAYS },
  { name: '午休', startMinute: 12 * 60 + 30, endMinute: 14 * 60, days: WORKDAYS },
  { name: '下班后', startMinute: 18 * 60, endMinute: 9 * 60, days: WORKDAYS },
  { name: '周末', startMinute: 0, endMinute: 0, days: WEEKEND },
];

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

@Component
export struct QuietSectionView {
  @StorageProp('appThemeDark') isDark: boolean = false;
  /** 设置页签是否在前台；切走时停掉 20 秒刷新定时器。 */
  @Prop @Watch('onActive') active: boolean = true;
  @State rules: QuietRule[] = [];
  @State nowTick: number = Date.now();
  @State msg: string = '';
  @State sheetOpen: boolean = false;
  /** ''=未打开；'new'=新增；否则为规则 id。 */
  @State editingId: string = '';
  @State hoursOnly: boolean = false;
  @State checking: boolean = false;
  @State fName: string = '';
  @State fStartH: number = 23;
  @State fStartM: number = 0;
  @State fEndH: number = 7;
  @State fEndM: number = 0;
  @State fDays: number = ALL_DAYS;
  @State customDays: boolean = false;
  @State fEnabled: boolean = true;
  @State delConfirm: boolean = false;
  @State editorMsg: string = '';
  private timer: number = -1;

  aboutToAppear(): void {
    const ctx = getContext() as common.UIAbilityContext;
    Quiet.load(ctx);
    this.refresh();
    if (this.active) {
      this.startTimer();
    }
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  onActive(): void {
    if (this.active) {
      this.nowTick = Date.now();
      this.refresh();
      this.startTimer();
    } else {
      this.stopTimer();
    }
  }

  private startTimer(): void {
    if (this.timer !== -1) {
      return;
    }
    this.timer = setInterval(() => {
      this.nowTick = Date.now();
      this.refresh();
    }, 20000);
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private refresh(): void {
    this.rules = Quiet.all().slice();
  }

  private activeWindow(): QuietWindow | null {
    return Quiet.active(this.nowTick > 0 ? this.nowTick : Date.now());
  }

  private trailingText(): string {
    const w: QuietWindow | null = this.activeWindow();
    if (w !== null) {
      return `${w.rule.name}中 · ${Quiet.clock(w.endsAt)} 恢复`;
    }
    let on: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      if (this.rules[i].enabled) {
        on++;
      }
    }
    return on > 0 ? `${on} 条已开启` : '未开启';
  }

  private isNow(r: QuietRule): boolean {
    const w: QuietWindow | null = Quiet.active(this.nowTick > 0 ? this.nowTick : Date.now());
    return w !== null && w.rule.id === r.id;
  }

  private resyncReminder(): void {
    const ctx = getContext() as common.UIAbilityContext;
    QuietResume.sync(ctx, Quiet.active(Date.now()), Date.now());
  }

  private startAdd(hours: boolean = false): void {
    this.hoursOnly = hours;
    this.editingId = 'new';
    this.fName = '';
    this.fStartH = hours ? 9 : 23;
    this.fStartM = 0;
    this.fEndH = hours ? 20 : 7;
    this.fEndM = 0;
    this.fDays = ALL_DAYS;
    this.customDays = false;
    this.fEnabled = true;
    this.delConfirm = false;
    this.editorMsg = '';
    this.sheetOpen = true;
  }

  private startEdit(r: QuietRule): void {
    this.hoursOnly = false;
    this.editingId = r.id;
    this.fName = r.name;
    this.fStartH = Math.floor(r.startMinute / 60);
    this.fStartM = r.startMinute % 60;
    this.fEndH = Math.floor(r.endMinute / 60);
    this.fEndM = r.endMinute % 60;
    this.fDays = r.days;
    this.customDays = !this.presetDays(r.days);
    this.fEnabled = r.enabled;
    this.delConfirm = false;
    this.editorMsg = '';
    this.sheetOpen = true;
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.editingId = '';
    this.delConfirm = false;
  }

  private applyTemplate(t: QuietTemplate): void {
    this.fName = t.name;
    this.fStartH = Math.floor(t.startMinute / 60);
    this.fStartM = t.startMinute % 60;
    this.fEndH = Math.floor(t.endMinute / 60);
    this.fEndM = t.endMinute % 60;
    this.fDays = t.days;
    this.customDays = !this.presetDays(t.days);
    this.delConfirm = false;
  }

  private presetDays(days: number): boolean {
    return days === ALL_DAYS || days === WORKDAYS || days === WEEKEND;
  }

  private toggleDay(i: number): void {
    this.customDays = true;
    const bit: number = 1 << i;
    this.fDays = (this.fDays & bit) !== 0 ? (this.fDays & ~bit) : (this.fDays | bit);
  }

  private fStartTotal(): number {
    return this.fStartH * 60 + this.fStartM;
  }

  private fEndTotal(): number {
    return this.fEndH * 60 + this.fEndM;
  }

  private async acceptOverlap(rules: QuietRule[]): Promise<boolean> {
    if (!AppFlags.autoSleep || !rules.length) return true;
    const night = NightAuto.currentWindow();
    let conflict: boolean = false;
    for (const r of rules) {
      if (!r.enabled) continue;
      if (Quiet.overlap(r.startMinute, r.endMinute, night.startMinute, night.endMinute) ||
        (AppFlags.nightNap && Quiet.overlap(r.startMinute, r.endMinute, AppFlags.nightNapStartMin, AppFlags.nightNapEndMin))) {
        conflict = true;
      }
      for (const other of AppFlags.nightCustomWindows) {
        if (other.enabled && Quiet.overlap(r.startMinute, r.endMinute, other.startMinute, other.endMinute)) conflict = true;
      }
    }
    if (!conflict) return true;
    this.checking = true;
    try {
      const result = await promptAction.showDialog({
        title: UiLanguage.text($r('app.string.ui_quiet_night')), message: UiLanguage.text($r('app.string.ui_quiet_night_detail')),
        buttons: [{ text: UiLanguage.text($r('app.string.ui_quiet_edit')), color: AppColors.primary },
          { text: UiLanguage.text($r('app.string.ui_quiet_save')), color: AppColors.danger }]
      });
      return result.index === 1;
    } catch (_) { return false; }
    finally { this.checking = false; }
  }

  private async saveRule(): Promise<void> {
    if (this.checking) return;
    if (this.fDays === 0) {
      this.editorMsg = '至少要选一天';
      return;
    }
    const ctx = getContext() as common.UIAbilityContext;
    const id: string = this.editingId === 'new' ? `q${Date.now()}` : this.editingId;
    const rule: QuietRule = {
      id: id,
      name: this.fName.trim() === '' ? '停录' : this.fName.trim(),
      startMinute: this.fStartTotal(),
      endMinute: this.fEndTotal(),
      days: this.fDays,
      enabled: this.fEnabled
    };
    if (this.hoursOnly) {
      const fresh = Quiet.recordingHours(rule.startMinute, rule.endMinute, rule.days, id, UiLanguage.text($r('app.string.ui_quiet_outside')));
      if (!fresh.length) {
        this.editorMsg = UiLanguage.text($r('app.string.ui_quiet_all'));
        return;
      }
      if (!await this.acceptOverlap(fresh) || !this.sheetOpen) return;
      if (!Quiet.applyHours(ctx, fresh)) {
        this.editorMsg = UiLanguage.text($r('app.string.ui_quiet_save_error'));
        return;
      }
    } else {
      const prior = Quiet.byId(id);
      const changed = !prior || !prior.enabled || prior.startMinute !== rule.startMinute ||
        prior.endMinute !== rule.endMinute || prior.days !== rule.days;
      if (changed && (!await this.acceptOverlap([rule]) || !this.sheetOpen)) return;
      Quiet.save(ctx, rule);
    }
    this.resyncReminder();
    this.editingId = '';
    this.delConfirm = false;
    this.sheetOpen = false;
    this.nowTick = Date.now();
    this.refresh();
    this.msg = '已保存，立刻按新规则判断是否停录';
  }

  private deleteRule(id: string): void {
    const ctx = getContext() as common.UIAbilityContext;
    Quiet.remove(ctx, id);
    this.resyncReminder();
    this.editingId = '';
    this.delConfirm = false;
    this.sheetOpen = false;
    this.nowTick = Date.now();
    this.refresh();
    this.msg = '已删除该时段';
  }

  private async toggleRule(r: QuietRule, on: boolean): Promise<void> {
    if (this.checking || on === r.enabled) return;
    const ctx = getContext() as common.UIAbilityContext;
    const next: QuietRule = {
      id: r.id, name: r.name, startMinute: r.startMinute, endMinute: r.endMinute,
      days: r.days, enabled: on
    };
    if (on && !await this.acceptOverlap([next])) {
      this.refresh();
      return;
    }
    Quiet.save(ctx, next);
    this.resyncReminder();
    this.nowTick = Date.now();
    this.refresh();
    this.msg = on ? `已开启「${r.name}」` : `已关闭「${r.name}」`;
  }

  @Builder
  ruleRow(r: QuietRule) {
    Row() {
      Column({ space: 2 }) {
        Row({ space: 8 }) {
          Text(r.name)
            .fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor(r.enabled ? AppColors.text : AppColors.sub)
          if (this.isNow(r)) {
            Text('进行中')
              .fontSize(12).fontWeight(FontWeight.Medium).fontColor(AppColors.primary)
              .backgroundColor(AppColors.primarySoft)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 }).borderRadius(10)
          }
        }.alignItems(VerticalAlign.Center)
        Text(`${Quiet.spanText(r.startMinute, r.endMinute)} · ${Quiet.daysText(r.days)}`)
          .fontSize(12).fontColor(AppColors.sub)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: r.enabled })
        .selectedColor(AppColors.primary)
        .width(50).height(30)
        .onChange((on: boolean) => {
          this.toggleRule(r, on);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 12, bottom: 12 })
    .onClick(() => {
      this.startEdit(r);
    })
  }

  @Builder
  clockPicker(end: boolean) {
    Column({ space: 6 }) {
      Row({ space: 5 }) {
        Text(end ? $r('app.string.ui_wx_end_now') : $r('app.string.ui_action_start')).fontSize(14).fontWeight(500).fontColor(AppColors.text)
        if (end && this.fEndTotal() <= this.fStartTotal()) {
          Text(this.fEndTotal() === this.fStartTotal() ? $r('app.string.ui_rh_all') : $r('app.string.ui_rh_tomorrow'))
            .fontSize(11).fontColor(AppColors.primary)
        }
      }.width('100%').justifyContent(FlexAlign.Center)
      TimePicker({ selected: new Date(2000, 0, 1, end ? this.fEndH : this.fStartH, end ? this.fEndM : this.fStartM) })
        .useMilitaryTime(true).height(132).width('100%')
        .onChange((v: TimePickerResult) => {
          if (end) {
            this.fEndH = v.hour;
            this.fEndM = v.minute;
          } else {
            this.fStartH = v.hour;
            this.fStartM = v.minute;
          }
        })
    }.layoutWeight(1).padding({ top: 10, bottom: 4 }).borderRadius(16).backgroundColor(AppColors.cardSoft)
  }

  @Builder
  dayMode(label: Resource, days: number) {
    Text(label).fontSize(14).minFontSize(11).maxFontSize(14).fontWeight(500).height(36)
      .textAlign(TextAlign.Center).layoutWeight(1).borderRadius(18)
      .backgroundColor((days === 0 ? this.customDays : !this.customDays && this.fDays === days) ?
        AppColors.primarySoft : AppColors.cardSoft)
      .fontColor((days === 0 ? this.customDays : !this.customDays && this.fDays === days) ?
        AppColors.primary : AppColors.text)
      .onClick(() => {
        this.customDays = days === 0;
        if (days) this.fDays = days;
      })
  }

  @Builder
  editorSheet() {
    Column() {
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text(this.hoursOnly ? $r('app.string.ui_quiet_only') : (this.editingId === 'new' ? $r('app.string.ui_quiet_add') : $r('app.string.ui_rh_more')))
                .fontSize(20).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
              Text(Quiet.spanText(this.fStartTotal(), this.fEndTotal()))
                .fontSize(12).fontColor(AppColors.sub)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Text($r('app.string.ui_cancel')).fontSize(13).fontWeight(FontWeight.Medium).fontColor(AppColors.primary)
              .padding({ left: 12, right: 4, top: 6, bottom: 6 })
              .onClick(() => {
                this.closeSheet();
              })
          }.width('100%').alignItems(VerticalAlign.Center)

          if (!this.hoursOnly && this.editingId === 'new') {
            Text($r('app.string.ui_rh_fav')).fontSize(12).fontWeight(FontWeight.Medium).fontColor(AppColors.faint).width('100%')
            Scroll() {
              Row({ space: 8 }) {
                ForEach(TEMPLATES, (t: QuietTemplate) => {
                  Text(t.name)
                    .fontSize(13)
                    .fontColor(this.fName === t.name && this.fStartTotal() === t.startMinute &&
                      this.fEndTotal() === t.endMinute && this.fDays === t.days ?
                      AppColors.primary : AppColors.sub)
                    .backgroundColor(this.fName === t.name && this.fStartTotal() === t.startMinute &&
                      this.fEndTotal() === t.endMinute && this.fDays === t.days ?
                      AppColors.primarySoft : AppColors.card)
                    .borderRadius(16)
                    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                    .onClick(() => {
                      this.applyTemplate(t);
                    })
                }, (t: QuietTemplate) => `qtpl_${t.name}`)
              }
            }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
          }

          if (this.hoursOnly) {
            Text($r('app.string.ui_quiet_span')).fontSize(13).fontColor(AppColors.sub).width('100%')
          } else {
            Text($r('app.string.ui_rh_name')).fontSize(13).fontColor(AppColors.sub).width('100%')
            TextInput({ text: this.fName, placeholder: $r('app.string.ui_rh_placeholder') })
              .height(42).fontSize(15).maxLength(8)
              .fontColor(AppColors.text).placeholderColor(AppColors.faint)
              .backgroundColor(AppColors.cardSoft).borderRadius(14).padding({ left: 14, right: 14 })
              .border({ width: 1, color: AppColors.line })
              .onChange((v: string) => {
                this.fName = v;
              })
          }
          if (!this.hoursOnly) {
            Text($r('app.string.ui_rh_time')).fontSize(13).fontColor(AppColors.sub).width('100%')
          }
          Row({ space: 8 }) {
            this.clockPicker(false)
            Text('→').fontSize(16).fontColor(AppColors.sub)
            this.clockPicker(true)
          }.width('100%')

          Text(`共 ${Quiet.durationText(this.fStartTotal(), this.fEndTotal())}` + (this.fStartTotal() === this.fEndTotal() ? '（全天）' :
            (this.fStartTotal() > this.fEndTotal() ? ' · 跨午夜，按开始那天算重复' : '')))
            .fontSize(12).fontColor(AppColors.faint).width('100%')

          Text($r('app.string.ui_rh_repeat')).fontSize(13).fontWeight(500).fontColor(AppColors.sub).width('100%')
          Row({ space: 8 }) {
            this.dayMode($r('app.string.ui_ch_every'), ALL_DAYS)
            this.dayMode($r('app.string.ui_rh_week'), WORKDAYS)
            this.dayMode($r('app.string.ui_rh_weekend'), WEEKEND)
            this.dayMode($r('app.string.ui_quiet_custom_day'), 0)
          }.width('100%')
          Row({ space: 6 }) {
            ForEach(Quiet.dayNames(), (d: string, i: number) => {
              Text(d).fontSize(13).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center)
                .layoutWeight(1).height(38).borderRadius(19)
                .backgroundColor((this.fDays & (1 << i)) !== 0 ? AppColors.selected : AppColors.card)
                .fontColor((this.fDays & (1 << i)) !== 0 ? AppColors.onSelected : AppColors.sub)
                .onClick(() => {
                  this.toggleDay(i);
                })
            }, (d: string, i: number) => `qday_${d}_${i}`)
          }.width('100%').justifyContent(FlexAlign.SpaceBetween)

          if (this.hoursOnly) {
            Text($r('app.string.ui_quiet_will_disable')).fontSize(13).fontColor(AppColors.sub).lineHeight(19).width('100%')
          } else {
            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text('开启这条时段').fontSize(15).fontColor(AppColors.text)
                Text('时段内不录音，到点自动恢复').fontSize(12).fontColor(AppColors.sub)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.fEnabled })
                .selectedColor(AppColors.primary)
                .width(50).height(30)
                .onChange((on: boolean) => {
                  this.fEnabled = on;
                })
            }.width('100%').alignItems(VerticalAlign.Center)
          }
          if (this.editorMsg !== '') {
            Text(this.editorMsg).fontSize(12).fontColor(AppColors.danger).width('100%')
          }

          Button($r('app.string.ui_save')).height(44).fontSize(16).fontWeight(600).width('100%')
            .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(22)
            .enabled(!this.checking).onClick(() => { this.saveRule(); })

          if (this.editingId !== 'new') {
            Button(this.delConfirm ? '再点一次确认删除' : '删除这个时段')
              .height(38).fontSize(13).width('100%')
              .backgroundColor(this.delConfirm ? AppColors.danger : AppColors.dangerSoft)
              .fontColor(this.delConfirm ? AppColors.onAccent : AppColors.danger)
              .borderRadius(19)
              .onClick(() => {
                if (this.delConfirm) {
                  this.deleteRule(this.editingId);
                } else {
                  this.delConfirm = true;
                }
              })
          }
          Row().width('100%').height(24)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 4 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColors.bg)
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        Text('停录时段').fontSize(13).fontWeight(FontWeight.Medium).fontColor(AppColors.sub).layoutWeight(1)
        Text(this.trailingText())
          .fontSize(12)
          .fontColor(this.activeWindow() !== null ? AppColors.primary : AppColors.faint)
      }.width('100%').padding({ left: 4, right: 4 }).alignItems(VerticalAlign.Center)

      Column() {
        ForEach(this.rules, (r: QuietRule) => {
          this.ruleRow(r)
          Divider().color(AppColors.line).strokeWidth(0.5)
        }, (r: QuietRule) => `${r.id}|${r.enabled}|${r.name}|${r.startMinute}|${r.endMinute}|${r.days}`)

        Row({ space: 12 }) {
          Stack() {
            Text('+').fontSize(16).fontWeight(FontWeight.Medium).fontColor(AppColors.primary)
          }
          .width(26).height(26).borderRadius(8).backgroundColor(AppColors.primarySoft)

          Column({ space: 2 }) {
            Text($r('app.string.ui_quiet_add')).fontSize(15).fontColor(AppColors.primary)
            Text($r('app.string.ui_quiet_add_desc')).fontSize(12).fontColor(AppColors.sub)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 14, bottom: 14 })
        .onClick(() => {
          this.startAdd();
        })
        Divider().color(AppColors.line).strokeWidth(0.5)
        Row({ space: 12 }) {
          Text($r('app.string.ui_quiet_badge')).fontSize(12).fontWeight(600).fontColor(AppColors.primary)
            .textAlign(TextAlign.Center).width(26).height(26).backgroundColor(AppColors.primarySoft).borderRadius(8)
          Column({ space: 2 }) {
            Text($r('app.string.ui_quiet_only')).fontSize(15).fontColor(AppColors.primary)
            Text($r('app.string.ui_quiet_hint')).fontSize(12).lineHeight(17).fontColor(AppColors.sub)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%').alignItems(VerticalAlign.Center).padding({ top: 14, bottom: 14 })
          .onClick(() => this.startAdd(true))
      }
      .width('100%')
      .padding({ left: 18, right: 18, top: 6, bottom: 6 })
      .backgroundColor(AppColors.card)
      .borderRadius(AppMetrics.cardRadius)
      .shadow({ radius: 10, color: AppColors.shadow, offsetX: 0, offsetY: 0 })
      .border({ width: this.isDark ? 0.5 : 0, color: AppColors.line })
      .bindSheet($$this.sheetOpen, this.editorSheet(), {
        height: this.hoursOnly ? 570 : 755,
        dragBar: true,
        showClose: false,
        backgroundColor: AppColors.card,
      })

      Text('时段内不录音，到点自动恢复；时段内点“现在恢复”只对这一次有效。')
        .fontSize(12).fontColor(AppColors.faint).width('100%').padding({ left: 4, right: 4 })
      if (this.msg !== '') {
        Text(this.msg).fontSize(12).fontColor(AppColors.primary).width('100%').padding({ left: 4, right: 4 })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}