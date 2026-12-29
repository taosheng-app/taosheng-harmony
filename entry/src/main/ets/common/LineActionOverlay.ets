/**
 * 原话长按菜单浮层（对齐原版 TranscriptScreen.SpeakerLines 的 DropdownMenu + 弹窗）：
 *  复制这段 / 修改文字 / 从这里播放 / 加入热词 / 这是谁 / 输入名字 / 这是我 / 不是我。
 * 用法：父页面维护当前选中的 rowId/text/canPlay 状态，打开时挂载本组件；关闭回调清状态。
 * 子面板复用同一个底部面板：修改文字、加入热词、这是谁。
 */
import { UiLanguage } from '../i18n/UiLanguage';
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppColors } from './AppUi';
import { MarkActions } from './MarkSheet';
import { MarkBook } from '../core/MarkBook';
import { MarkRec } from '../core/Marks';
import { SegmentStore, TranscriptRow } from '../core/SegmentStore';
import { Hotwords } from '../core/Hotwords';
import { LineActions, EditLineOutcome, HotwordOutcome } from '../core/LineActions';

@Component
export struct LineActionOverlay {
  @Prop day: string = '';
  @Prop rowId: string = '';
  @Prop sourceText: string = '';
  @Prop speakerName: string = '';
  @Prop canPlay: boolean = false;
  /** 页面底部若还有主壳 Dock 悬浮，面板底部多留出这段高度避免按钮被遮住。 */
  @Prop bottomInset: number = 0;
  /** #316 文案变体：默认（事件详情/记忆页）保持 #315；raw=首页原话列表按原版 v0.8.12 文案。 */
  @Prop variant: string = 'new';
  /** 首页原话「不是我说的」仅在未命名或标成“我”时显示（原版条件）。 */
  @Prop showNotMe: boolean = true;
  onDismiss: () => void = () => {};
  onPlay: () => void = () => {};
  onChanged: (rowId: string) => void = () => {};

  @State panel: string = 'menu';
  @State editDraft: string = '';
  @State editSaving: boolean = false;
  @State editErr: string = '';
  @State hotwordDraft: string = '';
  @State hotwordErr: string = '';
  @State assignDraft: string = '';
  @State assignBusy: boolean = false;
  @State assignErr: string = '';
  @State people: string[] = [];
  @State groupSize: number = 1;
  @State onlyThis: boolean = false;

  @State marked: boolean = false;
  private hit?: MarkRec;
  private row?: TranscriptRow;

  aboutToAppear(): void {
    this.panel = 'menu';
    const ctx = getContext(this) as common.UIAbilityContext;
    const rows = SegmentStore.loadTranscripts(ctx, this.day);
    this.row = rows.find((r: TranscriptRow) => r.id === this.rowId);
    const list = MarkBook.index(ctx, this.day, rows).byRow.get(this.rowId);
    this.hit = list && list.length > 0 ? list[list.length - 1] : undefined;
    this.marked = this.hit !== undefined;
  }

  private finish(): void {
    if (this.editSaving || this.assignBusy) {
      return;
    }
    this.onDismiss();
  }

  private openEdit(): void {
    this.editDraft = this.sourceText;
    this.editErr = '';
    this.panel = 'edit';
  }

  private openHotword(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    Hotwords.load(ctx);
    this.hotwordDraft = this.sourceText.substring(0, 30);
    this.hotwordErr = '';
    this.panel = 'hotword';
  }

  private openAssign(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    this.groupSize = LineActions.groupSize(ctx, this.day, this.rowId);
    if (this.groupSize <= 0) {
      promptAction.showToast({ message: $r('app.string.ui_line_unavailable') });
      return;
    }
    this.onlyThis = false;
    this.people = LineActions.peopleNames(ctx);
    this.assignDraft = '';
    this.assignErr = '';
    this.panel = 'assign';
  }

  private onMenu(key: string): void {
    if (key === 'mark' && this.row) {
      MarkActions.toggle(getContext(this) as common.UIAbilityContext, this.row, this.hit, () => {
        this.onChanged(this.rowId);
        this.onDismiss();
      });
    } else if (key === 'copy') {
      this.doCopy();
    } else if (key === 'edit') {
      this.openEdit();
    } else if (key === 'play') {
      if (this.canPlay) {
        this.onPlay();
        this.onDismiss();
      }
    } else if (key === 'hotword') {
      this.openHotword();
    } else if (key === 'assign') {
      this.openAssign();
    } else if (key === 'me') {
      this.doMarkMe();
    } else if (key === 'notme') {
      this.doMarkNotMe();
    }
  }

  private async doCopy(): Promise<void> {
    const ok: boolean = await LineActions.copyText(this.sourceText);
    if (!ok) {
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_copy_failed')) });
      return;
    }
    this.onDismiss();
    promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_copied')) });
  }

  private saveEdit(): void {
    if (this.editSaving) {
      return;
    }
    const next: string = this.editDraft.trim();
    if (next === '') {
      return;
    }
    if (next === this.sourceText.trim()) {
      this.onDismiss();
      return;
    }
    this.editSaving = true;
    this.editErr = '';
    const ctx = getContext(this) as common.UIAbilityContext;
    const res: EditLineOutcome = LineActions.saveText(ctx, this.day, this.rowId, this.sourceText, next);
    this.editSaving = false;
    if (!res.ok) {
      this.editErr = UiLanguage.text($r('app.string.ui_line_edit_failed'));
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_edit_failed')) });
      return;
    }
    const id: string = this.rowId;
    this.onDismiss();
    this.onChanged(id);
    promptAction.showToast({
      message: res.marked > 0 ? UiLanguage.text($r('app.string.ui_line_edit_redo')) : UiLanguage.text($r('app.string.ui_line_edit_future'))
    });
  }

  private addHotword(): void {
    if (!LineActions.hotwordCanAdd(this.hotwordDraft)) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const res: HotwordOutcome = LineActions.addHotword(ctx, this.hotwordDraft);
    if (!res.ok) {
      this.hotwordErr = res.reason === 'exists' ? UiLanguage.text($r('app.string.ui_line_hotword_exists')) : UiLanguage.text($r('app.string.ui_line_save_failed'));
      return;
    }
    this.onDismiss();
    promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_hotword_added'), [res.word]) });
  }

  private pickPerson(p: string): void {
    if (this.assignBusy) {
      return;
    }
    this.assignDraft = p;
    if (this.variant === 'raw') {
      // 原版 AssignPersonDialog：点已有名字直接保存
      this.assignPerson();
    }
  }

  private assignPerson(): void {
    if (this.assignBusy) {
      return;
    }
    const name: string = this.assignDraft.trim();
    if (name === '') {
      return;
    }
    this.assignBusy = true;
    this.assignErr = '';
    const ctx = getContext(this) as common.UIAbilityContext;
    const err: string = LineActions.assignPerson(ctx, this.day, this.rowId, name, this.onlyThis);
    this.assignBusy = false;
    if (err !== '') {
      this.assignErr = UiLanguage.text($r('app.string.ui_line_save_failed'));
      return;
    }
    const id: string = this.rowId;
    this.onDismiss();
    this.onChanged(id);
  }

  private clearIdentity(): void {
    if (this.assignBusy) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const ok: boolean = LineActions.clearIdentity(ctx, this.day, this.rowId, this.onlyThis);
    if (!ok) {
      this.assignErr = UiLanguage.text($r('app.string.ui_line_save_failed'));
      return;
    }
    const id: string = this.rowId;
    this.onDismiss();
    this.onChanged(id);
  }

  private doMarkMe(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const ok: boolean = LineActions.markMe(ctx, this.day, this.rowId);
    const id: string = this.rowId;
    this.onDismiss();
    if (ok) {
      this.onChanged(id);
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_me_done')) });
    } else {
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_save_failed')) });
    }
  }

  private doMarkNotMe(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const ok: boolean = LineActions.markNotMe(ctx, this.day, this.rowId);
    const id: string = this.rowId;
    this.onDismiss();
    if (ok) {
      this.onChanged(id);
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_notme_done')) });
    } else {
      promptAction.showToast({ message: UiLanguage.text($r('app.string.ui_line_save_failed')) });
    }
  }

  @Builder
  handleBar() {
    Row() {
      Row().width(36).height(5).borderRadius(3).backgroundColor(AppColors.line)
    }.width('100%').height(28).justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
  }

  @Builder
  subHeader(title: ResourceStr, hint: ResourceStr) {
    Row({ space: 8 }) {
      Text(title).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text).layoutWeight(1)
      if (this.panel !== 'edit' && this.panel !== 'assign' && this.panel !== 'hotword') {
        Text($r('app.string.ui_cancel')).fontSize(13).fontColor(AppColors.sub)
          .padding({ left: 10, right: 4, top: 6, bottom: 6 })
          .onClick(() => {
            this.finish();
          })
      }
    }.width('100%').alignItems(VerticalAlign.Center)
    if (hint !== '') {
      Text(hint).fontSize(12).fontColor(AppColors.faint).lineHeight(18)
        .width('100%').padding({ top: 6, bottom: 12 })
    }
  }

  @Builder
  menuItem(label: ResourceStr, key: string) {
    Row() {
      Text(label).fontSize(16).fontColor(AppColors.text).layoutWeight(1)
    }
    .width('100%').height(52).alignItems(VerticalAlign.Center)
    .border({ width: { bottom: 0.5 }, color: AppColors.line })
    .onClick(() => {
      this.onMenu(key);
    })
  }

  @Builder
  menuView() {
    Column() {
      if (this.row) {
        this.menuItem(this.marked ? $r('app.string.ui_moment_remove') : $r('app.string.ui_moment_name'), 'mark')
      }
      if (this.variant === 'raw') {
        this.menuItem($r('app.string.ui_line_copy'), 'copy')
        this.menuItem($r('app.string.ui_line_edit'), 'edit')
        if (this.canPlay) {
          this.menuItem($r('app.string.ui_line_play'), 'play')
        }
        this.menuItem($r('app.string.ui_line_hotword'), 'hotword')
        this.menuItem($r('app.string.ui_line_me'), 'me')
        if (this.showNotMe) {
          this.menuItem($r('app.string.ui_line_notme'), 'notme')
        }
        this.menuItem($r('app.string.ui_line_who'), 'assign')
      } else {
        this.menuItem($r('app.string.ui_line_copy'), 'copy')
        this.menuItem($r('app.string.ui_line_edit'), 'edit')
        if (this.canPlay) {
          this.menuItem($r('app.string.ui_line_play'), 'play')
        }
        this.menuItem($r('app.string.ui_line_hotword'), 'hotword')
        this.menuItem($r('app.string.ui_line_assign'), 'assign')
        this.menuItem($r('app.string.ui_line_this_me'), 'me')
        this.menuItem($r('app.string.ui_line_this_notme'), 'notme')
      }
      Text($r('app.string.ui_cancel')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(AppColors.sub)
        .width('100%').height(48).textAlign(TextAlign.Center)
        .margin({ top: 8 }).backgroundColor(AppColors.cardSoft).borderRadius(18)
        .onClick(() => {
          this.finish();
        })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  editView() {
    Column({ space: 0 }) {
      this.subHeader($r('app.string.ui_line_edit'), $r('app.string.ui_line_no_auto'))
      TextArea({ text: this.editDraft, placeholder: $r('app.string.ui_line_text') })
        .fontSize(15).fontColor(AppColors.text).placeholderColor(AppColors.faint)
        .backgroundColor(AppColors.cardSoft)
        .border({ width: 1, color: AppColors.line })
        .borderRadius(14).height(108).width('100%')
        .onChange((v: string) => {
          this.editDraft = v;
        })
      if (this.editErr !== '') {
        Text(this.editErr).fontSize(12).fontColor(AppColors.danger)
          .width('100%').padding({ top: 8 })
      }
      Row({ space: 10 }) {
        Button($r('app.string.ui_cancel')).height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .backgroundColor(AppColors.card).fontColor(AppColors.sub).borderRadius(22).layoutWeight(1)
          .enabled(!this.editSaving)
          .onClick(() => {
            if (!this.editSaving) {
              this.onDismiss();
            }
          })
        Button(this.editSaving ? $r('app.string.ui_saving') : $r('app.string.ui_save')).height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .backgroundColor(this.editDraft.trim() !== '' && !this.editSaving ? AppColors.primary : AppColors.cardSoft)
          .fontColor(this.editDraft.trim() !== '' && !this.editSaving ? AppColors.onAccent : AppColors.faint)
          .borderRadius(22).layoutWeight(1)
          .enabled(this.editDraft.trim() !== '' && !this.editSaving)
          .onClick(() => {
            this.saveEdit();
          })
      }.width('100%').padding({ top: 16 })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  hotwordView() {
    Column({ space: 0 }) {
      this.subHeader($r('app.string.ui_line_hotword'), $r('app.string.ui_line_trim'))
      TextInput({ text: this.hotwordDraft, placeholder: $r('app.string.ui_line_word') })
        .fontSize(15).fontColor(AppColors.text).placeholderColor(AppColors.faint)
        .backgroundColor(AppColors.cardSoft)
        .border({ width: 1, color: AppColors.line })
        .borderRadius(14).height(46).width('100%')
        .onChange((v: string) => {
          this.hotwordDraft = v.substring(0, 30);
        })
      Text($r('app.string.ui_line_help'))
        .fontSize(12).fontColor(AppColors.faint).lineHeight(18)
        .width('100%').padding({ top: 8, bottom: 4 })
      if (this.hotwordErr !== '') {
        Text(this.hotwordErr).fontSize(12).fontColor(AppColors.danger)
          .width('100%').padding({ top: 4 })
      }
      Row({ space: 10 }) {
        Button($r('app.string.ui_cancel')).height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .backgroundColor(AppColors.card).fontColor(AppColors.sub).borderRadius(22).layoutWeight(1)
          .onClick(() => {
            this.onDismiss();
          })
        Button(this.hotwordDraft.trim() !== '' && LineActions.hotwordExists(this.hotwordDraft) ? $r('app.string.ui_line_hotword_exists') : $r('app.string.ui_line_add'))
          .height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .backgroundColor(LineActions.hotwordCanAdd(this.hotwordDraft) ? AppColors.primary : AppColors.cardSoft)
          .fontColor(LineActions.hotwordCanAdd(this.hotwordDraft) ? AppColors.onAccent : AppColors.faint)
          .borderRadius(22).layoutWeight(1)
          .enabled(LineActions.hotwordCanAdd(this.hotwordDraft))
          .onClick(() => {
            this.addHotword();
          })
      }.width('100%').padding({ top: 16 })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  scopeOption(label: ResourceStr, onlyThis: boolean) {
    Text(label).layoutWeight(1).constraintSize({ minHeight: 36 }).fontSize(14)
      .textAlign(TextAlign.Center).borderRadius(16).fontWeight(FontWeight.Medium)
      .fontColor(this.onlyThis === onlyThis ? AppColors.primary : AppColors.sub)
      .backgroundColor(this.onlyThis === onlyThis ? AppColors.card : Color.Transparent)
      .enabled(!this.assignBusy).onClick(() => { this.onlyThis = onlyThis; })
  }

  @Builder
  assignView() {
    Column({ space: 0 }) {
      this.subHeader(this.variant === 'raw' ? $r('app.string.ui_line_which') : $r('app.string.ui_line_speaker'),
        this.groupSize <= 1 ? $r('app.string.ui_line_people_hint') :
          this.onlyThis ? $r('app.string.ui_line_single_hint') : $r('app.string.ui_line_group_hint'))
      if (this.groupSize > 1) {
        Row() {
          this.scopeOption(UiLanguage.text($r('app.string.ui_line_group'), [this.groupSize.toString()]), false)
          this.scopeOption($r('app.string.ui_line_single'), true)
        }.padding(3).width('100%').borderRadius(18).backgroundColor(AppColors.fill).margin({ bottom: 14 })
      }
      if (this.people.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.people, (p: string) => {
            Row({ space: 6 }) {
              Text(p === '我' ? UiLanguage.text($r('app.string.ui_speaker_me')).substring(0, 1) : p.substring(0, 1))
                .fontSize(12).fontWeight(FontWeight.Medium)
                .fontColor(this.assignDraft.trim() === p ? AppColors.primary : AppColors.sub)
                .width(26).height(26).textAlign(TextAlign.Center)
                .backgroundColor(this.assignDraft.trim() === p ? AppColors.card : AppColors.cardSoft)
                .borderRadius(13)
              Text(p === '我' ? $r('app.string.ui_speaker_me') : p)
                .fontSize(14).fontWeight(FontWeight.Medium)
                .fontColor(this.assignDraft.trim() === p ? AppColors.onAccent : AppColors.text)
            }
            .padding({ left: 4, right: 12, top: 4, bottom: 4 })
            .backgroundColor(this.assignDraft.trim() === p ? AppColors.primary : AppColors.card)
            .border({ width: 1, color: this.assignDraft.trim() === p ? AppColors.primary : AppColors.line })
            .borderRadius(18)
            .margin({ right: 8, bottom: 8 })
            .onClick(() => {
              this.pickPerson(p);
            })
          }, (p: string) => `who_${p}`)
        }.width('100%').padding({ bottom: 4 })
      }
      TextInput({ text: this.assignDraft,
        placeholder: this.variant === 'raw' ? $r('app.string.ui_line_name') : $r('app.string.ui_line_new_name') })
        .fontSize(15).fontColor(AppColors.text).placeholderColor(AppColors.faint)
        .backgroundColor(AppColors.cardSoft)
        .border({ width: 1, color: AppColors.line })
        .borderRadius(14).height(46).width('100%')
        .onChange((v: string) => {
          if (!this.assignBusy) {
            this.assignDraft = v.substring(0, 30);
          }
        })
      if (this.assignErr !== '') {
        Text(this.assignErr).fontSize(12).fontColor(AppColors.danger)
          .width('100%').padding({ top: 8 })
      }
      Button(this.assignBusy ? $r('app.string.ui_saving') :
        this.variant === 'raw' || !this.assignDraft.trim() ? $r('app.string.ui_save') :
          UiLanguage.text($r('app.string.ui_line_confirm'), [this.assignDraft.trim() === '我' ?
            UiLanguage.text($r('app.string.ui_speaker_me')) : this.assignDraft.trim()]))
        .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
        .backgroundColor(this.assignDraft.trim() !== '' && !this.assignBusy ? AppColors.primary : AppColors.cardSoft)
        .fontColor(this.assignDraft.trim() !== '' && !this.assignBusy ? AppColors.onAccent : AppColors.faint)
        .borderRadius(22).margin({ top: 14 })
        .enabled(this.assignDraft.trim() !== '' && !this.assignBusy)
        .onClick(() => {
          this.assignPerson();
        })
      Button(this.variant === 'raw' ? $r('app.string.ui_line_unknown') : $r('app.string.ui_line_unsure'))
        .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
        .backgroundColor(AppColors.card).fontColor(AppColors.sub).borderRadius(22).margin({ top: 8 })
        .enabled(!this.assignBusy)
        .onClick(() => {
          this.clearIdentity();
        })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%').height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.finish();
        })
      Column() {
        this.handleBar()
        Scroll() {
          Column() {
            if (this.panel === 'edit') {
              this.editView()
            } else if (this.panel === 'hotword') {
              this.hotwordView()
            } else if (this.panel === 'assign') {
              this.assignView()
            } else {
              this.menuView()
            }
          }.width('100%')
        }.width('100%').constraintSize({ maxHeight: '75%' }).scrollBar(BarState.Off)
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 4, bottom: 28 + this.bottomInset })
      .backgroundColor(AppColors.bg)
      .borderRadius({ topLeft: 26, topRight: 26 })
      .onClick(() => {
        // 吞掉面板内部点击，避免误触背景关闭
      })
    }
    .width('100%').height('100%')
    .zIndex(80)
  }
}