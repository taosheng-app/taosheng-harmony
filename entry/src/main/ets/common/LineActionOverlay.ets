/**
 * 原话长按菜单浮层（对齐原版 TranscriptScreen.SpeakerLines 的 DropdownMenu + 弹窗）：
 *  复制这段 / 修改文字 / 从这里播放 / 加入热词 / 这是谁 / 输入名字 / 这是我 / 不是我。
 * 用法：父页面维护当前选中的 rowId/text/canPlay 状态，打开时挂载本组件；关闭回调清状态。
 * 子面板复用同一个底部面板：修改文字、加入热词、这是谁。
 */
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppColors } from './AppUi';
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

  aboutToAppear(): void {
    this.panel = 'menu';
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
    this.people = LineActions.peopleNames(ctx);
    this.assignDraft = '';
    this.assignErr = '';
    this.panel = 'assign';
  }

  private onMenu(key: string): void {
    if (key === 'copy') {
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
      promptAction.showToast({ message: '复制失败' });
      return;
    }
    const id: string = this.rowId;
    this.onDismiss();
    promptAction.showToast({ message: '已复制这段原话' });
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
      this.editErr = '没改成，请再试一次';
      promptAction.showToast({ message: '没改成，请再试一次' });
      return;
    }
    const id: string = this.rowId;
    this.onDismiss();
    this.onChanged(id);
    promptAction.showToast({
      message: res.marked > 0 ? '已保存，可在事件详情重新整理' : '原话已修改，之后整理会用新的文字'
    });
  }

  private addHotword(): void {
    if (!LineActions.hotwordCanAdd(this.hotwordDraft)) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const res: HotwordOutcome = LineActions.addHotword(ctx, this.hotwordDraft);
    if (!res.ok) {
      this.hotwordErr = res.reason === 'exists' ? '已经在热词里' : '没保存成功，再试一次';
      return;
    }
    this.onDismiss();
    promptAction.showToast({ message: `已加入热词：${res.word}` });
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
    const err: string = LineActions.assignPerson(ctx, this.day, this.rowId, name);
    this.assignBusy = false;
    if (err !== '') {
      this.assignErr = '没保存成功，再试一次';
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
    const ok: boolean = LineActions.clearIdentity(ctx, this.day, this.rowId);
    const id: string = this.rowId;
    this.onDismiss();
    if (ok) {
      this.onChanged(id);
    }
  }

  private doMarkMe(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const ok: boolean = LineActions.markMe(ctx, this.day, this.rowId);
    const id: string = this.rowId;
    this.onDismiss();
    if (ok) {
      this.onChanged(id);
      promptAction.showToast({ message: '已记下，正在学习你的声音' });
    } else {
      promptAction.showToast({ message: '没保存成功，再试一次' });
    }
  }

  private doMarkNotMe(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const ok: boolean = LineActions.markNotMe(ctx, this.day, this.rowId);
    const id: string = this.rowId;
    this.onDismiss();
    if (ok) {
      this.onChanged(id);
      promptAction.showToast({ message: '已记下，这段不再标成你' });
    } else {
      promptAction.showToast({ message: '没保存成功，再试一次' });
    }
  }

  @Builder
  handleBar() {
    Row() {
      Row().width(36).height(5).borderRadius(3).backgroundColor(AppColors.line)
    }.width('100%').height(28).justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
  }

  @Builder
  subHeader(title: string, hint: string) {
    Row({ space: 8 }) {
      Text(title).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text).layoutWeight(1)
      if (this.panel !== 'edit' && this.panel !== 'assign' && this.panel !== 'hotword') {
        Text('取消').fontSize(13).fontColor(AppColors.sub)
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
  menuItem(label: string, key: string) {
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
      if (this.variant === 'raw') {
        this.menuItem('复制这段', 'copy')
        this.menuItem('修改文字', 'edit')
        if (this.canPlay) {
          this.menuItem('从这里播放', 'play')
        }
        this.menuItem('加入热词', 'hotword')
        this.menuItem('是我说的', 'me')
        if (this.showNotMe) {
          this.menuItem('不是我说的', 'notme')
        }
        this.menuItem('是谁说的…', 'assign')
      } else {
        this.menuItem('复制这段', 'copy')
        this.menuItem('修改文字', 'edit')
        if (this.canPlay) {
          this.menuItem('从这里播放', 'play')
        }
        this.menuItem('加入热词', 'hotword')
        this.menuItem('这是谁 / 输入名字', 'assign')
        this.menuItem('这是我', 'me')
        this.menuItem('不是我', 'notme')
      }
      Text('取消').fontSize(15).fontWeight(FontWeight.Medium).fontColor(AppColors.sub)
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
      this.subHeader('修改文字', '改完之后，已整理的事件不会自动变')
      TextArea({ text: this.editDraft, placeholder: '原话文字' })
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
        Button('取消').height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .backgroundColor(AppColors.card).fontColor(AppColors.sub).borderRadius(22).layoutWeight(1)
          .enabled(!this.editSaving)
          .onClick(() => {
            if (!this.editSaving) {
              this.onDismiss();
            }
          })
        Button(this.editSaving ? '保存中…' : '保存').height(44).fontSize(15).fontWeight(FontWeight.Medium)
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
      this.subHeader('加入热词', '删到只剩想加的词，如人名、地名、专有名词')
      TextInput({ text: this.hotwordDraft, placeholder: '要加的词' })
        .fontSize(15).fontColor(AppColors.text).placeholderColor(AppColors.faint)
        .backgroundColor(AppColors.cardSoft)
        .border({ width: 1, color: AppColors.line })
        .borderRadius(14).height(46).width('100%')
        .onChange((v: string) => {
          this.hotwordDraft = v.substring(0, 30);
        })
      Text('以后转写会优先认这个词，整理时也会按它纠正同音字')
        .fontSize(12).fontColor(AppColors.faint).lineHeight(18)
        .width('100%').padding({ top: 8, bottom: 4 })
      if (this.hotwordErr !== '') {
        Text(this.hotwordErr).fontSize(12).fontColor(AppColors.danger)
          .width('100%').padding({ top: 4 })
      }
      Row({ space: 10 }) {
        Button('取消').height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .backgroundColor(AppColors.card).fontColor(AppColors.sub).borderRadius(22).layoutWeight(1)
          .onClick(() => {
            this.onDismiss();
          })
        Button(this.hotwordDraft.trim() !== '' && LineActions.hotwordExists(this.hotwordDraft) ? '已经在热词里' : '加入')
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
  assignView() {
    Column({ space: 0 }) {
      this.subHeader(this.variant === 'raw' ? '这句是谁说的？' : '这是谁说的？',
        this.variant === 'raw' ? '同一小段录音里，这个人说的其他话会一起改。'
          : '选一个人，或输入新名字。会从还在的录音里学习这个人的声音。')
      if (this.people.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.people, (p: string) => {
            Row({ space: 6 }) {
              Text(p.substring(0, 1))
                .fontSize(12).fontWeight(FontWeight.Medium)
                .fontColor(this.assignDraft.trim() === p ? AppColors.primary : AppColors.sub)
                .width(26).height(26).textAlign(TextAlign.Center)
                .backgroundColor(this.assignDraft.trim() === p ? AppColors.card : AppColors.cardSoft)
                .borderRadius(13)
              Text(p)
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
        placeholder: this.variant === 'raw' ? '没有的话，输入新名字' : '或输入新名字' })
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
      Button(this.assignBusy ? '正在保存…'
        : (this.variant === 'raw' ? '保存' : `就是${this.assignDraft.trim() !== '' ? this.assignDraft.trim() : '他/她'}`))
        .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
        .backgroundColor(this.assignDraft.trim() !== '' && !this.assignBusy ? AppColors.primary : AppColors.cardSoft)
        .fontColor(this.assignDraft.trim() !== '' && !this.assignBusy ? AppColors.onAccent : AppColors.faint)
        .borderRadius(22).margin({ top: 14 })
        .enabled(this.assignDraft.trim() !== '' && !this.assignBusy)
        .onClick(() => {
          this.assignPerson();
        })
      Button(this.variant === 'raw' ? '不知道是谁' : '不确定，先标成未知')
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
        if (this.panel === 'edit') {
          this.editView()
        } else if (this.panel === 'hotword') {
          this.hotwordView()
        } else if (this.panel === 'assign') {
          this.assignView()
        } else {
          this.menuView()
        }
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