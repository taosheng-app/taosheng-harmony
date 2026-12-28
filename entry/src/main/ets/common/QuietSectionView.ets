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
  name: Resource;
  startMinute: number;
  endMinute: number;
  days: number;
}

const TEMPLATES: QuietTemplate[] = [
  { name: $r('app.string.ui_rh_stop'), startMinute: 23 * 60, endMinute: 7 * 60, days: ALL_DAYS },
  { name: $r('app.string.ui_rh_lunch'), startMinute: 12 * 60 + 30, endMinute: 14 * 60, days: WORKDAYS },
  { name: $r('app.string.ui_rh_after'), startMinute: 18 * 60, endMinute: 9 * 60, days: WORKDAYS },
  { name: $r('app.string.ui_rh_weekend'), startMinute: 0, endMinute: 0, days: WEEKEND },
];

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
  @State pickingEnd: boolean = false;
  @State pickerRevision: number = 0;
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
      return UiLanguage.text($r('app.string.ui_rh_active'), [w.rule.name, Quiet.clock(w.endsAt)]);
    }
    let on: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      if (this.rules[i].enabled) {
        on++;
      }
    }
    return on > 0 ? UiLanguage.text($r('app.string.ui_rh_count'), [String(on)]) : UiLanguage.text($r('app.string.ui_rh_off'));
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
    this.pickerRevision++;
    this.pickingEnd = false;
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
    this.pickerRevision++;
    this.pickingEnd = false;
    this.sheetOpen = true;
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.editingId = '';
    this.delConfirm = false;
  }

  private applyTemplate(t: QuietTemplate): void {
    this.pickerRevision++;
    this.fName = UiLanguage.text(t.name);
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
      this.editorMsg = UiLanguage.text($r('app.string.ui_rh_none'));
      return;
    }
    const ctx = getContext() as common.UIAbilityContext;
    const id: string = this.editingId === 'new' ? `q${Date.now()}` : this.editingId;
    const rule: QuietRule = {
      id: id,
      name: this.fName.trim() === '' ? UiLanguage.text($r('app.string.ui_rh_default')) : this.fName.trim(),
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
    this.msg = UiLanguage.text($r('app.string.ui_rh_saved'));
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
    this.msg = UiLanguage.text($r('app.string.ui_rh_removed'));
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
    this.msg = on ? UiLanguage.text($r('app.string.ui_rh_on_msg'), [r.name]) : UiLanguage.text($r('app.string.ui_rh_off_msg'), [r.name]);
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
            Text($r('app.string.ui_rh_now'))
              .fontSize(12).fontWeight(FontWeight.Medium).fontColor(AppColors.primary)
              .backgroundColor(AppColors.primarySoft)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 }).borderRadius(10)
          }
        }.alignItems(VerticalAlign.Center)
        Text(`${this.spanLabel(r.startMinute, r.endMinute)} · ${this.repeatLabel(r.days)}`)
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

  private dayLabels(): string[] {
    return UiLanguage.text($r('app.string.ui_rh_days')).split(' ');
  }

  private repeatLabel(days: number): string {
    if (days === ALL_DAYS) return UiLanguage.text($r('app.string.ui_ch_every'));
    if (days === WORKDAYS) return UiLanguage.text($r('app.string.ui_rh_week'));
    if (days === WEEKEND) return UiLanguage.text($r('app.string.ui_rh_weekend'));
    if (!days) return UiLanguage.text($r('app.string.ui_rh_none'));
    return this.dayLabels().filter((_d: string, i: number) => (days & (1 << i)) !== 0).join(' ');
  }

  private spanLabel(start: number, end: number): string {
    if (start === end) return UiLanguage.text($r('app.string.ui_rh_all'));
    const next = end < start ? UiLanguage.text($r('app.string.ui_rh_tomorrow')) + ' ' : '';
    return Quiet.minuteClock(start) + ' – ' + next + Quiet.minuteClock(end);
  }

  private durationLabel(): string {
    const minutes = (this.fEndTotal() - this.fStartTotal() + 1440) % 1440;
    if (minutes === 0) return UiLanguage.text($r('app.string.ui_rh_all'));
    const h = Math.floor(minutes / 60);
    const m = minutes % 60;
    return (h ? UiLanguage.text($r('app.string.ui_rh_hours'), [String(h)]) : '') +
      (m ? UiLanguage.text($r('app.string.ui_rh_mins'), [String(m)]) : '');
  }

  private canSave(): boolean {
    return !this.checking && this.fDays !== 0 &&
      !(this.hoursOnly && this.fDays === ALL_DAYS && this.fStartTotal() === this.fEndTotal());
  }

  @Builder
  timeCard(end: boolean) {
    Column({ space: 2 }) {
      Row({ space: 4 }) {
        Text(end ? $r('app.string.ui_rh_end') : $r('app.string.ui_action_start'))
          .fontSize(12).fontColor(this.pickingEnd === end ? AppColors.primary : AppColors.faint)
        if (end && this.fEndTotal() <= this.fStartTotal()) {
          Text(this.fEndTotal() === this.fStartTotal() ? $r('app.string.ui_rh_all') : $r('app.string.ui_rh_tomorrow'))
            .fontSize(11).fontColor(AppColors.primary).backgroundColor(AppColors.card)
            .borderRadius(9).padding({ left: 6, right: 6 })
        }
      }
      Text(Quiet.minuteClock(end ? this.fEndTotal() : this.fStartTotal()))
        .fontSize(21).fontWeight(600).fontColor(this.pickingEnd === end ? AppColors.primary : AppColors.text)
    }.layoutWeight(1).padding({ top: 9, bottom: 9 }).borderRadius(16)
      .backgroundColor(this.pickingEnd === end ? AppColors.primarySoft : AppColors.card)
      .border({ width: 1, color: this.pickingEnd === end ? AppColors.primary : AppColors.line })
      .accessibilityGroup(true).accessibilitySelected(this.pickingEnd === end)
      .onClick(() => { this.pickingEnd = end; })
  }

  private pickerKey(): number {
    return this.pickerRevision * 2 + (this.pickingEnd ? 1 : 0);
  }

  @Builder
  timeSpan() {
    Column({ space: 6 }) {
      Row() {
        this.timeCard(false)
        Column() {
          Text('→').fontSize(18).fontColor(AppColors.faint)
          Text(this.durationLabel()).fontSize(12).fontColor(AppColors.sub).maxLines(1)
            .minFontSize(10).maxFontSize(12)
        }.padding({ left: 6, right: 6 }).constraintSize({ maxWidth: '30%' })
        this.timeCard(true)
      }.width('100%')
      // Recreate the native wheel on a template or endpoint change, never during scrolling.
      ForEach([this.pickerKey()], (key: number) => {
        TimePicker({ selected: new Date(2000, 0, 1, key % 2 ? this.fEndH : this.fStartH, key % 2 ? this.fEndM : this.fStartM) })
          .useMilitaryTime(true).width(200).height(126)
          .selectedTextStyle({ color: AppColors.primary, font: { size: 18, weight: FontWeight.Medium } })
          .onChange((v: TimePickerResult) => {
            if (key !== this.pickerKey()) return;
            if (this.pickingEnd) {
              this.fEndH = v.hour;
              this.fEndM = v.minute;
            } else {
              this.fStartH = v.hour;
              this.fStartM = v.minute;
            }
          })
      }, (key: number) => String(key))
    }.width('100%').padding(12).borderRadius(18).backgroundColor(AppColors.bg)
  }

  @Builder
  dayMode(label: Resource, days: number) {
    Text(label).fontSize(14).minFontSize(11).maxFontSize(14).fontWeight(500).height(36)
      .textAlign(TextAlign.Center).layoutWeight(1).borderRadius(18)
      .backgroundColor((days === 0 ? this.customDays : !this.customDays && this.fDays === days) ?
        AppColors.card : Color.Transparent)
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
        Column({ space: 14 }) {
          Row({ space: 8 }) {
            Column({ space: 14 }) {
              Text(this.hoursOnly ? $r('app.string.ui_quiet_only') : (this.editingId === 'new' ? $r('app.string.ui_quiet_add') : $r('app.string.ui_rh_more')))
                .fontSize(20).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
              Text(UiLanguage.text(this.hoursOnly ? $r('app.string.ui_rh_recording') : $r('app.string.ui_rh_paused'),
                [this.spanLabel(this.fStartTotal(), this.fEndTotal()), this.repeatLabel(this.fDays)]))
                .fontSize(12).fontColor(AppColors.sub)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Text($r('app.string.ui_cancel')).fontSize(13).fontWeight(FontWeight.Medium).fontColor(AppColors.primary)
              .padding({ left: 12, right: 4, top: 6, bottom: 6 })
              .onClick(() => {
                this.closeSheet();
              })
          }.width('100%').alignItems(VerticalAlign.Center).margin({ bottom: 15 })

          if (!this.hoursOnly && this.editingId === 'new') {
            Text($r('app.string.ui_rh_fav')).fontSize(12).fontWeight(FontWeight.Medium).fontColor(AppColors.faint).width('100%')
            Scroll() {
              Row({ space: 8 }) {
                ForEach(TEMPLATES, (t: QuietTemplate) => {
                  Text(t.name)
                    .fontSize(13)
                    .fontColor(this.fName === UiLanguage.text(t.name) && this.fStartTotal() === t.startMinute &&
                      this.fEndTotal() === t.endMinute && this.fDays === t.days ?
                      AppColors.primary : AppColors.sub)
                    .backgroundColor(this.fName === UiLanguage.text(t.name) && this.fStartTotal() === t.startMinute &&
                      this.fEndTotal() === t.endMinute && this.fDays === t.days ?
                      AppColors.primarySoft : AppColors.bg)
                    .borderRadius(16)
                    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                    .onClick(() => {
                      this.applyTemplate(t);
                    })
                }, (t: QuietTemplate) => `qtpl_${t.startMinute}`)
              }
            }.scrollable(ScrollDirection.Horizontal).align(Alignment.Start).scrollBar(BarState.Off).width('100%')
          }

          if (this.hoursOnly) {
            Text($r('app.string.ui_quiet_span')).fontSize(13).fontColor(AppColors.sub).width('100%')
          } else {
            Text($r('app.string.ui_rh_name')).fontSize(13).fontColor(AppColors.sub).width('100%')
            TextInput({ text: this.fName, placeholder: $r('app.string.ui_rh_placeholder') })
              .height(48).fontSize(15).maxLength(8)
              .fontColor(AppColors.text).placeholderColor(AppColors.faint)
              .backgroundColor(AppColors.bg).borderRadius(14).padding({ left: 14, right: 14 })
              .margin({ bottom: 6 })
              .onChange((v: string) => {
                this.fName = v;
              })
          }
          if (!this.hoursOnly) {
            Text($r('app.string.ui_rh_time')).fontSize(13).fontColor(AppColors.sub).width('100%')
          }
          this.timeSpan()

          Text($r('app.string.ui_rh_repeat')).fontSize(13).fontWeight(500).fontColor(AppColors.sub).width('100%')
          Row() {
            this.dayMode($r('app.string.ui_ch_every'), ALL_DAYS)
            this.dayMode($r('app.string.ui_rh_week'), WORKDAYS)
            this.dayMode($r('app.string.ui_rh_weekend'), WEEKEND)
            this.dayMode($r('app.string.ui_quiet_custom_day'), 0)
          }.width('64%').backgroundColor(AppColors.bg).borderRadius(20).padding(3).alignSelf(ItemAlign.Center)
          Row({ space: 6 }) {
            ForEach(this.dayLabels(), (d: string, i: number) => {
              Text(d).fontSize(13).maxLines(1).minFontSize(10).maxFontSize(13).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center)
                .width('10.5%').aspectRatio(1).borderRadius(50)
                .backgroundColor((this.fDays & (1 << i)) !== 0 ? AppColors.selected : AppColors.bg)
                .fontColor((this.fDays & (1 << i)) !== 0 ? AppColors.onSelected : AppColors.sub)
                .onClick(() => {
                  this.toggleDay(i);
                })
            }, (d: string, i: number) => `qday_${d}_${i}`)
          }.width('100%').justifyContent(FlexAlign.SpaceBetween)
            .margin({ bottom: this.hoursOnly ? 9 : 13 })

          if (this.hoursOnly) {
            Text(this.fDays === ALL_DAYS && this.fStartTotal() === this.fEndTotal() ? $r('app.string.ui_quiet_all') :
              (this.rules.some((rule: QuietRule) => rule.enabled) ? $r('app.string.ui_quiet_will_disable') : $r('app.string.ui_rh_outside')))
              .fontSize(12).fontColor(AppColors.sub).lineHeight(17).width('100%')
          } else if (this.fEndTotal() < this.fStartTotal() && this.fDays !== ALL_DAYS) {
            Text($r('app.string.ui_rh_cross')).fontSize(12).fontColor(AppColors.sub).width('100%')
          }
          if (this.editorMsg !== '') {
            Text(this.editorMsg).fontSize(12).fontColor(AppColors.danger).width('100%')
          }

          Button($r('app.string.ui_save')).height(49).fontSize(16).fontWeight(600).width('100%')
            .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(16)
            .enabled(this.canSave()).opacity(this.canSave() ? 1 : 0.45).onClick(() => { this.saveRule(); })

          if (this.editingId !== 'new') {
            Button(this.delConfirm ? $r('app.string.ui_rh_confirm') : $r('app.string.ui_rh_delete'))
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
          Row().width('100%').height(35)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 26 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .backgroundColor(AppColors.card)
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        Text($r('app.string.ui_rh_title')).fontSize(13).fontWeight(FontWeight.Medium).fontColor(AppColors.sub).layoutWeight(1)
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
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        backgroundColor: AppColors.card,
      })

      Text($r('app.string.ui_rh_detail'))
        .fontSize(12).fontColor(AppColors.faint).width('100%').padding({ left: 4, right: 4 })
      if (this.msg !== '') {
        Text(this.msg).fontSize(12).fontColor(AppColors.primary).width('100%').padding({ left: 4, right: 4 })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}