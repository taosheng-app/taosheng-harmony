import { Access, Feature } from '../core/access/Access';
/**
 * 声纹设置页（对齐原版「设置 - 人物声纹」）。
 *
 * 人物：「我」固定首位，其余可添加多人；每人有学习进度（≥3 段且 ≥30 秒才自动认人）。
 * 支持：添加人物、录入 15 秒样本、改名、删除人物、清空我的声纹、按今天 / 7 天 / 30 天重新认一遍。
 * 样本：files/voiceprint/speakers.json（每人多条 192 维向量）。
 */
import { BusinessError } from '@kit.BasicServicesKit';
import { common, Permissions } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { promptAction } from '@kit.ArkUI';
import { SpeakerReview } from '../capture/SpeakerReview';
import { allAllowed, requestPermissions } from '../platform/Permission';
import { Recorder, PcmSink } from '../core/Recorder';
import { Voiceprint, PersonView, PersonOpResult } from '../core/Voiceprint';
import { Diarize } from '../core/Diarize';
import { Runtime } from '../core/Runtime';
import { Player } from '../core/Player';
import { VoiceSampleAudio } from '../core/VoiceSampleAudio';
import { VoiceQuiz } from '../features/settings/VoiceQuiz';
import { AppFlags, Settings } from '../core/Settings';
import { UiLanguage } from '../i18n/UiLanguage';
import { AppColors, SectionCard, StatusPill } from '../common/AppUi';
import { SettingsBar, SettingsNavigation } from '../common/SettingsBar';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

/** 录入时长（秒），对齐原版 RECORD_SECONDS=15。 */
const RECORD_SECONDS: number = 15;
/** 自动认人门槛：≥3 段且 ≥30 秒（与内核 isReady 一致）。 */
const MIN_SAMPLES: number = 3;
const MIN_SECONDS: number = 30;

/** 「我」朗读录入用的三段短文：日常口语，带数字、人名、问句和不同语气（对齐原版 READ_PASSAGES）。 */
const READ_PASSAGES: string[] = [
  '今天上午九点出门，先去公司开了个会，中午和同事一起吃了碗牛肉面，下午把上周的报告改完发了出去，忙到快六点才歇下来。',
  '这个方案我觉得还可以再想想。预算大概二十万左右，时间上最好下个月十五号之前定下来。你们看这样行不行？有问题直接跟我说。',
  '晚上回家路上顺便买了点水果，苹果、香蕉，还有一盒草莓。周末打算带家里人去公园走走，好久没出去放松了，真开心！',
];

/** 头像配色板：「我」用暖橙，其余按 id 循环。 */
const AVATAR_COLORS: ResourceColor[] = [AppColors.amber, AppColors.primary, AppColors.blue, AppColors.violet, AppColors.success];

class VpSink implements PcmSink {
  private host: VoiceprintPanel;

  constructor(host: VoiceprintPanel) {
    this.host = host;
  }

  onPcm(samples: Float32Array, seq: number): void {
    this.host.push(samples);
  }
}

@Component
export struct VoiceprintPanel {
  navigation: SettingsNavigation = new SettingsNavigation();
  @Prop bottomPad: number = 0;
  @State people: PersonView[] = [];
  @State me: PersonView = { id: 0, name: '我', me: true, samples: 0, seconds: 0, ready: false };
  @State others: PersonView[] = [];
  @State separate: boolean = AppFlags.separateSpeakers;
  @State sampleBytes: number = 0;
  @State samplePath: string = '';
  @State listening: boolean = false;
  @State quiz: boolean = false;
  private live: boolean = false;
  private enrollment: number = 0;
  @State selectedName: string = '';
  @State status: string = '准备就绪';
  @State busy: boolean = false;
  @State recording: boolean = false;
  @State recName: string = '';
  @State recSec: number = 0;
  @State adding: boolean = false;
  @State newName: string = '';
  @State renaming: boolean = false;
  @State renameName: string = '';
  @State confirmKind: string = '';
  @State rejudgeDays: number = 1;
  @StorageProp('speakerReviewing') rejudging: boolean = false;
  @StorageProp('speakerReviewResult') rejudgeResult: string = '';
  private recorder: Recorder = new Recorder();
  private chunks: Float32Array[] = [];
  private sink: VpSink | undefined = undefined;

  private avatarColor(p: PersonView): ResourceColor {
    if (p.me) {
      return AVATAR_COLORS[0];
    }
    return AVATAR_COLORS[((p.id % (AVATAR_COLORS.length - 1)) + AVATAR_COLORS.length) % (AVATAR_COLORS.length - 1) + 1];
  }

  private statusText(p: PersonView): string {
    if (p.samples === 0) {
      return '还没有声音';
    }
    if (p.ready) {
      return `已能认出 · ${p.samples} 段 · ${p.seconds} 秒`;
    }
    return `学习中 · ${p.samples} 段，再多录一些声音`;
  }

  private selected(): PersonView | undefined {
    return this.selectedName === '我' ? this.me : this.people.find((p: PersonView) => p.name === this.selectedName);
  }

  private refresh(): void {
    Voiceprint.load(getContext() as common.UIAbilityContext);
    this.people = Voiceprint.listPeople();
    this.me = this.people.find((p: PersonView) => p.me) ??
      { id: 0, name: '我', me: true, samples: 0, seconds: 0, ready: false };
    this.others = this.people.filter((p: PersonView) => !p.me);
    this.sampleBytes = VoiceSampleAudio.manage(getContext(this) as common.UIAbilityContext);
    this.samplePath = this.selectedName === '' ? '' :
      VoiceSampleAudio.current(getContext(this) as common.UIAbilityContext, this.selected()?.id ?? -1);
  }

  /** 重新认一遍：days 取 1 / 7 / 30；人工标过的行内核会原样保留。 */
  private startRejudge(): void {
    SpeakerReview.start(getContext(this) as common.UIAbilityContext, this.rejudgeDays);
  }

  aboutToAppear(): void {
    this.live = true;
    this.navigation.back = (): boolean => this.handleBack();
    this.navigation.show = (): void => { this.live = true; this.refresh(); };
    this.navigation.hide = (): void => this.pauseUi();
    const ctx = getContext() as common.UIAbilityContext;
    Voiceprint.load(ctx);
    this.refresh();
    log('vp_page_ready', Voiceprint.dim);
    if (Runtime.vpFile !== '') {
      this.status = `单文件自测：${Runtime.vpFile}`;
      setTimeout(() => {
        Voiceprint.testFile(Runtime.vpFile);
        this.status = '单文件自测完成，结果见 hilog vp_file';
      }, 600);
    }
    if (Runtime.vpTest) {
      this.status = '自测中：扫描已录音段…';
      setTimeout(() => {
        const day: string = Runtime.vpTestDay !== '' ? Runtime.vpTestDay : Voiceprint.today();
        Voiceprint.selfTest(ctx, day, 60);
        this.status = `自测完成（${day}），结果见 hilog vp_self`;
      }, 800);
    }
    if (Runtime.vpRepair) {
      setTimeout(() => {
        const n: number = Voiceprint.repairDay(ctx, Voiceprint.today());
        this.status = `已修正 ${n} 条误判为老婆的转写`;
      }, 1200);
    }
    if (Runtime.vpRebuildName !== '') {
      setTimeout(() => {
        const day: string = Runtime.vpRebuildDay !== '' ? Runtime.vpRebuildDay : Voiceprint.today();
        const r: string = Voiceprint.rebuildManual(ctx, Runtime.vpRebuildName, day);
        const p: string[] = r.split(':');
        this.status = `重建 ${Runtime.vpRebuildName}：${p[0]} 条模板 / ${p[1]} 秒（${day}）`;
        this.refresh();
      }, 1200);
    }
        if (Runtime.diarTest) {
      this.status = '分段自测中：扫描已录音段…';
      setTimeout(() => {
        Diarize.selfTest(ctx, Voiceprint.today(), 40);
        this.status = '分段自测完成，结果见 hilog diar_self';
      }, 1200);
    }
  }

  push(samples: Float32Array): void {
    if (this.recording) {
      this.chunks.push(samples.slice(0, samples.length));
    }
  }

  private async ensureMic(): Promise<boolean> {
    const permissions: Permissions[] = ['ohos.permission.MICROPHONE'];
    let ok: boolean = await allAllowed(permissions);
    if (!ok) {
      ok = await requestPermissions(permissions);
    }
    return ok;
  }

  private async startEnroll(name: string): Promise<void> {
    if (this.busy || this.recording) {
      return;
    }
    const token = ++this.enrollment;
    const granted: boolean = await this.ensureMic();
    if (!this.live || token !== this.enrollment) return;
    if (!granted) {
      this.status = '麦克风权限被拒绝';
      return;
    }
    const ctx = getContext() as common.UIAbilityContext;
    Voiceprint.load(ctx);
    this.busy = true;
    this.recording = true;
    this.chunks = [];
    this.recName = name;
    this.recSec = 0;
    this.status = `${name}：请用平常的音量和语速说话，录 ${RECORD_SECONDS} 秒…`;
    try {
      await this.recorder.init();
      if (!this.live || token !== this.enrollment) { await this.recorder.release(); return; }
      this.sink = new VpSink(this);
      await this.recorder.start(this.sink);
    } catch (e) {
      const err = e as BusinessError;
      this.status = `启动失败：${err.message}`;
      this.busy = false;
      this.recording = false;
      return;
    }
    // 倒计时显示；到点停止并入库。
    const tick: number = setInterval(() => {
      if (token !== this.enrollment) { clearInterval(tick); return; }
      this.recSec++;
      if (this.recSec >= RECORD_SECONDS) {
        clearInterval(tick);
      }
    }, 1000);
    await new Promise<void>((resolve) => {
      setTimeout(() => {
        resolve();
      }, RECORD_SECONDS * 1000);
    });
    clearInterval(tick);
    if (token !== this.enrollment) return;
    await this.recorder.release();
    if (!this.live || token !== this.enrollment) return;
    let total: number = 0;
    for (let i = 0; i < this.chunks.length; i++) {
      total += this.chunks[i].length;
    }
    const all: Float32Array = new Float32Array(total);
    let off: number = 0;
    for (let i = 0; i < this.chunks.length; i++) {
      all.set(this.chunks[i], off);
      off += this.chunks[i].length;
    }
    const ok: boolean = Voiceprint.enroll(ctx, name, all);
    this.chunks = [];
    const person = Voiceprint.listPeople().find((p: PersonView) => p.name === name);
    if (ok && person) VoiceSampleAudio.remember(ctx, person.id, all);
    this.busy = false;
    this.recording = false;
    this.status = ok
      ? `已录入 ${name}（${(total / 16000).toFixed(1)}s 样本）`
      : '录入失败：有效人声太短，换安静环境再试一次';
    this.refresh();
    log('vp_enroll_result', `${ok ? 1 : 0}:${total}`);
  }

  private saveNewPerson(): void {
    const ctx = getContext() as common.UIAbilityContext;
    const r: PersonOpResult = Voiceprint.addPerson(ctx, this.newName);
    if (!r.ok) {
      this.status = r.err;
      promptAction.showToast({ message: r.err });
      return;
    }
    this.adding = false;
    this.selectedName = this.newName.trim();
    this.newName = '';
    this.refresh();
    this.status = `已添加「${this.selectedName}」，可在下方录入声音或从原话标注`;
  }

  private saveRename(): void {
    const cur: PersonView | undefined = this.selected();
    if (cur === undefined) {
      return;
    }
    const ctx = getContext() as common.UIAbilityContext;
    const r: PersonOpResult = Voiceprint.renamePerson(ctx, cur.name, this.renameName);
    if (!r.ok) {
      this.status = r.err;
      promptAction.showToast({ message: r.err });
      return;
    }
    this.renaming = false;
    this.selectedName = this.renameName.trim();
    this.renameName = '';
    this.refresh();
    this.status = '已改名，原话上的称呼一并更新';
  }

  private confirmDelete(): void {
    const cur: PersonView | undefined = this.selected();
    if (cur === undefined) {
      return;
    }
    const ctx = getContext() as common.UIAbilityContext;
    const r: PersonOpResult = Voiceprint.deletePerson(ctx, cur.name);
    if (!r.ok) {
      this.status = r.err;
      promptAction.showToast({ message: r.err });
      return;
    }
    this.confirmKind = '';
    this.selectedName = '';
    this.refresh();
    this.clearAudio(cur.id);
    this.status = `已删除「${cur.name}」，其原话称呼改回未知`;
  }

  private confirmResetMe(): void {
    const ctx = getContext() as common.UIAbilityContext;
    if (!Voiceprint.resetMe(ctx).ok) return;
    VoiceSampleAudio.manage(ctx, true, Voiceprint.ME_ID);
    this.confirmKind = '';
    this.refresh();
    this.status = '已清空「我」的声纹样本；原话文字记忆保留';
  }

  aboutToDisappear(): void { this.pauseUi(); }

  private pauseUi(): void {
    this.live = false;
    this.enrollment++;
    this.quiz = false;
    if (this.recording) { this.recorder.release(); this.recording = false; this.busy = false; this.chunks = []; }
    this.stopSample();
  }

  private stopSample(): void {
    if (this.listening && Player.path === this.samplePath) Player.stop();
    this.listening = false;
  }

  private async playSample(): Promise<void> {
    if (this.listening) { this.stopSample(); return; }
    const path = this.samplePath;
    if (!path || !this.live) return;
    this.listening = true;
    try {
      const ok = await Player.play({ path: path, speed: 1,
        onEnded: () => { this.listening = false; },
        onNotice: () => { this.listening = false; }
      });
      if (!ok) this.listening = false;
      if (ok && (!this.live || path !== this.samplePath) && Player.path === path) Player.stop();
    } catch (_) { this.listening = false; }
  }

  private clearAudio(id: number = -1): void {
    this.stopSample();
    this.sampleBytes = VoiceSampleAudio.manage(getContext(this) as common.UIAbilityContext, true, id);
    this.samplePath = '';
    this.confirmKind = '';
  }

  private choosePerson(name: string): void {
    if (this.busy) return;
    this.stopSample();
    this.selectedName = this.selectedName === name ? '' : name;
    this.renaming = false;
    this.confirmKind = '';
    this.refresh();
  }

  private handleBack(): boolean {
    if (this.quiz) this.quiz = false;
    else if (this.selectedName !== '') this.choosePerson(this.selectedName);
    else this.navigation.close();
    return true;
  }

  @Builder
  listenSheet() {
    VoiceQuiz({ onSave: () => this.refresh(), onClose: () => { this.quiz = false; } })
  }

  @Builder
  myVoice() {
    SectionCard() {
      Row({ space: 12 }) {
        Text($r('app.string.ui_speaker_me')).fontSize(16).fontWeight(600).fontColor(AppColors.primary)
          .width(42).height(42).borderRadius(21).backgroundColor(AppColors.primarySoft).textAlign(TextAlign.Center)
        Column({ space: 4 }) {
          Text($r('app.string.ui_vp_mine')).fontSize(16).fontWeight(600).fontColor(AppColors.text)
          Text(this.me.ready ? UiLanguage.text($r('app.string.ui_vp_ready')) : this.me.samples > 0 ?
            UiLanguage.text($r('app.string.ui_vp_progress'), [String(this.me.samples), String(this.me.seconds)]) : UiLanguage.text($r('app.string.ui_vp_trial')))
            .fontSize(13).lineHeight(18).fontColor(AppColors.sub)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text('›').fontSize(18).fontColor(AppColors.faint)
      }.width('100%').onClick(() => this.choosePerson('我'))
      Button($r('app.string.ui_vp_review')).fontSize(15).height(44).width('100%').enabled(!this.busy)
        .backgroundColor(this.me.ready ? AppColors.primarySoft : AppColors.primary)
        .fontColor(this.me.ready ? AppColors.primary : AppColors.onAccent)
        .onClick(() => { this.quiz = true; })
        .bindSheet($$this.quiz, this.listenSheet(), {
          height: SheetSize.FIT_CONTENT, dragBar: true, showClose: false, backgroundColor: AppColors.card
        })
    }
  }

  @Builder
  personOptions() {
    Text($r('app.string.ui_vp_group_hint')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
    SectionCard() {
      Row({ space: 10 }) {
        Text($r('app.string.ui_vp_sep')).fontSize(15).fontColor(AppColors.text)
        StatusPill({ label: UiLanguage.text($r('app.string.ui_vp_beta')), tone: 'primary' })
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.separate }).selectedColor(AppColors.primary)
          .onChange((on: boolean) => {
            this.separate = on;
            Settings.saveSeparateSpeakers(getContext(this) as common.UIAbilityContext, on);
          })
      }.width('100%')
      Text($r('app.string.ui_vp_sep_hint')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
      Divider().color(AppColors.line)
      Row({ space: 10 }) {
        Text($r('app.string.ui_vp_samples')).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
        Text(`${(this.sampleBytes / 1048576).toFixed(1)} MB`).fontSize(13).fontColor(AppColors.sub)
        Text(this.confirmKind === 'clips' ? $r('app.string.ui_vp_sample_clear') : $r('app.string.ui_clear')).fontSize(14)
          .fontColor(this.sampleBytes > 0 ? AppColors.danger : AppColors.faint).padding(6)
          .enabled(this.sampleBytes > 0 && !this.busy && Access.canUse(Feature.Voiceprint))
          .onClick(() => { if (this.confirmKind === 'clips') this.clearAudio(); else this.confirmKind = 'clips'; })
      }.width('100%')
      Text($r('app.string.ui_vp_sample_hint')).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
    }
  }

  build() {
    Column({ space: 12 }) {
      SettingsBar({ inset: true,
        title: this.selectedName ? this.selectedName : UiLanguage.text($r('app.string.ui_voiceprint')),
        onBack: () => { this.handleBack(); }
      })

      Scroll() {
        Column({ space: 12 }) {
          if (this.status !== '准备就绪') {
            Text(this.status).fontSize(13).fontColor(AppColors.primary).width('100%')
          }
          if (this.selected() !== undefined) {
            this.PersonDetail(this.selected() as PersonView)
          } else {
            this.myVoice()
            SectionCard() {
              Text(this.adding ? UiLanguage.text($r('app.string.ui_cancel')) : UiLanguage.text($r('app.string.ui_vp_added'))).fontSize(16).fontWeight(500)
                .fontColor(AppColors.primary).width('100%').padding({ top: 6, bottom: 6 })
                .onClick(() => { this.adding = !this.adding; this.newName = ''; this.renaming = false; })
              if (this.adding) {
                Row({ space: 8 }) {
                  TextInput({ placeholder: '输入人物名（1–30 字）', text: this.newName })
                    .layoutWeight(1).height(38).fontSize(12)
                    .backgroundColor(AppColors.cardSoft).border({ width: 1, color: AppColors.line }).borderRadius(19)
                    .onChange((v: string) => {
                      this.newName = v;
                    })
                  Button('保存')
                    .height(38).fontSize(12).backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(19)
                    .onClick(() => {
                      this.saveNewPerson();
                    })
                }.width('100%')
              }

              Column({ space: 8 }) {
                ForEach(this.others, (p: PersonView) => {
                  Column() {
                    Row({ space: 10 }) {
                      Stack() {
                        Circle({ width: 40, height: 40 })
                          .fill(this.avatarColor(p))
                        Text(p.name.charAt(0))
                          .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
                      }.width(40).height(40)
                      Column({ space: 3 }) {
                        Row({ space: 6 }) {
                          Text(p.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
                          if (p.me) {
                            StatusPill({ label: '本人', tone: 'primary' })
                          }
                        }
                        Text(this.statusText(p)).fontSize(11).fontColor(AppColors.sub)
                      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                      if (this.selectedName === p.name) {
                        Text('已选').fontSize(10).fontColor(AppColors.primary)
                      }
                    }.width('100%').padding(4)
                    .onClick(() => {
                      this.choosePerson(p.name);
                    })
                  }
                }, (p: PersonView) => `${p.id}:${p.name}`)
              }.width('100%')
            }

            this.personOptions()
            SectionCard({ title: $r('app.string.ui_speaker_again'), hint: '只改说话人，不动文字与音频；人工标过的保留' }) {
              Row({ space: 8 }) {
                this.DayChip('今天', 1)
                this.DayChip('7 天', 7)
                this.DayChip('30 天', 30)
              }.width('100%')
              Button(this.rejudging ? $r('app.string.ui_speaker_loading') : $r('app.string.ui_speaker_again'))
                .width('100%').height(44).fontSize(14)
                .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(22)
                .enabled(!this.rejudging && !this.busy)
                .onClick(() => {
                  this.startRejudge();
                })
              if (this.rejudgeResult !== '') {
                Text(this.rejudgeResult).fontSize(11).fontColor(AppColors.sub).width('100%').lineHeight(18)
              }
              Text('按当前声纹与档案规则，把录音还在的原话重判一遍；拿不准的不会硬贴人名。')
                .fontSize(10).fontColor(AppColors.faint).width('100%')
            }
          }
        }.width('100%').padding({ bottom: 24 + this.bottomPad })
      }.width('100%').layoutWeight(1).align(Alignment.TopStart).scrollBar(BarState.Off)
    }
    .padding({ left: 16, right: 16 })
    .width('100%')
    .height('100%')
    .backgroundColor(AppColors.bg)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder DayChip(label: string, days: number) {
    Button(label)
      .layoutWeight(1).height(34).fontSize(12)
      .backgroundColor(this.rejudgeDays === days ? AppColors.primary : AppColors.card)
      .fontColor(this.rejudgeDays === days ? AppColors.onAccent : AppColors.sub).borderRadius(10)
      .onClick(() => {
        this.rejudgeDays = days;
      })
  }

  @Builder PersonDetail(p: PersonView) {
    SectionCard({ title: p.name, hint: this.statusText(p), tone: p.me ? 'amber' : 'plain' }) {
      if (this.samplePath) {
        Button(this.listening ? $r('app.string.ui_stop') : $r('app.string.ui_vp_sample_play')).fontSize(14).width('100%')
          .enabled(!this.busy).backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary)
          .onClick(() => { this.playSample(); })
      }
      Text($r('app.string.ui_vp_sample_tip')).fontSize(12).lineHeight(17).fontColor(AppColors.sub).width('100%')
      // 学习进度：段数 / 时长双门槛。
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(`${p.samples} / ${MIN_SAMPLES} 段`).fontSize(11).fontColor(AppColors.sub)
          Progress({ value: Math.min(p.samples / MIN_SAMPLES, 1) * 100, total: 100, type: ProgressType.Linear })
            .width(110).color(AppColors.primary)
        }.layoutWeight(1)
        Column({ space: 4 }) {
          Text(`${p.seconds} / ${MIN_SECONDS} 秒`).fontSize(11).fontColor(AppColors.sub)
          Progress({ value: Math.min(p.seconds / MIN_SECONDS, 1) * 100, total: 100, type: ProgressType.Linear })
            .width(110).color(AppColors.primary)
        }.layoutWeight(1)
      }.width('100%')

      if (p.me) {
        Text(`朗读：${READ_PASSAGES[p.samples % READ_PASSAGES.length]}`)
          .fontSize(10).fontColor(AppColors.faint).width('100%').lineHeight(15)
      }

      Button(this.recording && this.recName === p.name ? `录入中 ${this.recSec} / ${RECORD_SECONDS} 秒…` : `录入 ${RECORD_SECONDS} 秒声音`)
        .width('100%').height(44).fontSize(14)
        .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(22)
        .enabled(!this.busy)
        .onClick(() => {
          this.stopSample();
          this.startEnroll(p.name);
        })

      if (!p.me) {
        Row({ space: 8 }) {
          Button('改名')
            .layoutWeight(1).height(38).fontSize(12)
            .backgroundColor(AppColors.cardSoft).fontColor(AppColors.sub).borderRadius(19)
            .onClick(() => {
              this.renaming = !this.renaming;
              this.renameName = p.name;
              this.confirmKind = '';
            })
          Button('删除人物')
            .layoutWeight(1).height(38).fontSize(12)
            .backgroundColor(AppColors.dangerSoft).fontColor(AppColors.danger).borderRadius(19)
            .onClick(() => {
              this.confirmKind = this.confirmKind === 'delete' ? '' : 'delete';
              this.renaming = false;
            })
        }.width('100%')
      } else {
        Button('清空我的声纹')
          .width('100%').height(38).fontSize(12)
          .backgroundColor(AppColors.dangerSoft).fontColor(AppColors.danger).borderRadius(19)
          .onClick(() => {
            this.confirmKind = this.confirmKind === 'reset' ? '' : 'reset';
          })
      }

      if (this.renaming && !p.me) {
        Row({ space: 8 }) {
          TextInput({ placeholder: '新名字', text: this.renameName })
            .layoutWeight(1).height(38).fontSize(12)
            .backgroundColor(AppColors.cardSoft).border({ width: 1, color: AppColors.line }).borderRadius(19)
            .onChange((v: string) => {
              this.renameName = v;
            })
          Button('保存').height(38).fontSize(12).backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(19)
            .onClick(() => {
              this.saveRename();
            })
        }.width('100%')
      }

      if (this.confirmKind === 'delete' && !p.me) {
        Row({ space: 8 }) {
          Text(`删除「${p.name}」？其样本库清空，原话称呼改回未知。`).fontSize(11).fontColor(AppColors.danger).layoutWeight(1)
          Button('确认删除').height(34).fontSize(12).backgroundColor(AppColors.danger).fontColor(AppColors.onAccent).borderRadius(17)
            .onClick(() => {
              this.confirmDelete();
            })
        }.width('100%')
      }

      if (this.confirmKind === 'reset' && p.me) {
        Row({ space: 8 }) {
          Text('清空「我」的声纹样本与认人结果？原话文字记忆保留。').fontSize(11).fontColor(AppColors.danger).layoutWeight(1)
          Button('确认清空').height(34).fontSize(12).backgroundColor(AppColors.danger).fontColor(AppColors.onAccent).borderRadius(17)
            .onClick(() => {
              this.confirmResetMe();
            })
        }.width('100%')
      }

      Text('拿不准时会显示“可能是某人？”；至少 3 段、累计 30 秒声音才会自动认人。每次标注只收一段一致的声音；太像的不重复存，满库先淘汰最旧且重复的模板，自动档案不回灌。')
        .fontSize(10).fontColor(AppColors.faint).width('100%')
    }
  }
}
