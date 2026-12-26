import { common } from '@kit.AbilityKit';
import { AppColors } from '../common/AppUi';
import { waveLoudness } from '../common/HomeWave';
import { SheetAction } from '../common/SheetAction';
import { Digest, DigestEvent, DigestResult } from '../core/Digest';
import { MemoryStore } from '../core/MemoryStore';
import { Pause } from '../core/Pause';
import { Providers } from '../core/Providers';
import { Quiet } from '../core/Quiet';
import { SegmentStore, TranscriptRow } from '../core/SegmentStore';
import { AppFlags } from '../core/Settings';
import { GuideCard, guideHeading, GuideLayout } from './GuideLayout';

@Component
struct SpeechLevel {
  @StorageProp('homeMicLevel') rms: number = 0;
  @StorageProp('recordRunning') running: boolean = false;

  build() {
    Row({ space: 6 }) {
      ForEach([0.5, 0.8, 1, 0.7, 0.9, 0.6, 0.4], (k: number) => {
        Text('').width(8).height(10 + 60 * (this.running ? waveLoudness(this.rms) : 0) * k)
          .borderRadius(4).backgroundColor(AppColors.primary)
          .animation({ duration: 80, curve: Curve.EaseOut })
      }, (k: number): string => k.toString())
    }.height(72).width('100%').justifyContent(FlexAlign.Center).margin({ top: 28, bottom: 20 })
  }
}

@Component
export struct TrySpeech {
  @Prop since: number = 0;
  next: () => void = () => {};
  @StorageProp('recordRunning') running: boolean = false;
  @StorageProp('sleepMonitorOn') sleeping: boolean = false;
  @State transcript: string = '';
  @State ready: boolean = false;
  @State organizing: boolean = false;
  @State title: string = '';
  @State summary: string = '';
  @State items: string[] = [];
  @State message: string = '';
  @State preview: boolean = false;
  private row: TranscriptRow | undefined = undefined;
  private poll: number = -1;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.ready = Providers.ordered().length > 0;
    this.refresh();
    this.poll = setInterval(() => this.refresh(), 1100);
  }

  aboutToDisappear(): void {
    this.alive = false;
    if (this.poll >= 0) {
      clearInterval(this.poll);
      this.poll = -1;
    }
  }

  private waitingText(): string {
    if (this.sleeping) {
      return '夜间监测中。可以先跳过，回到今天页再切换到录音。';
    }
    if (Pause.active() || Quiet.active(Date.now()) !== null) {
      return '当前处于暂停或停录时段，可以跳过这一步。';
    }
    if (!this.running) {
      return AppFlags.autoStart ? '正在等待麦克风就绪…' : '录音未开启，可在今天页手动开始。';
    }
    return '等你说话…说完等一会儿，原话会显示在这里。';
  }

  private refresh(): void {
    if (!this.alive || this.organizing) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const day: string = MemoryStore.today();
      const rows: TranscriptRow[] = SegmentStore.loadTranscripts(ctx, day);
      let candidate: TranscriptRow | undefined = undefined;
      for (let r of rows) {
        if (r.startMs >= this.since && r.text.trim() && (!candidate || r.startMs > candidate.startMs)) {
          candidate = r;
        }
      }
      if (!candidate) {
        return;
      }
      if (this.row?.id !== candidate.id || this.transcript !== candidate.text) {
        this.row = candidate;
        this.transcript = candidate.text;
        this.title = '';
        this.summary = '';
        this.items = [];
        this.message = '';
        // 重看引导时只预览新的一句，不能重算或覆盖用户之前的记录。
        this.preview = AppFlags.onboarded || rows.some((r: TranscriptRow) => r.startMs < this.since);
      }
    } catch (e) {
      this.message = '原话暂时无法读取，稍后可以在今天页查看。';
    }
  }

  private async organize(): Promise<void> {
    const row: TranscriptRow | undefined = this.row;
    if (!row || !this.ready || this.organizing) {
      return;
    }
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.organizing = true;
    this.message = '';
    try {
      const result: DigestResult = this.preview ?
        await Digest.run(ctx, [row], row.day, [], [], [], false) : await MemoryStore.runDigest(ctx, row.day);
      if (!this.alive) {
        return;
      }
      const event: DigestEvent | undefined = result.events[result.events.length - 1];
      this.title = event?.title ?? '';
      this.summary = event?.summary ?? '';
      const entries: string[] = [];
      for (let item of result.items) {
        if (!item.rowId || item.rowId === row.id) {
          entries.push(item.content);
        }
      }
      this.items = entries;
      if (!event && !entries.length) {
        this.message = '这句没有提取出事件或待办，换一句具体的安排试试。';
      }
    } catch (e) {
      if (this.alive) {
        this.message = '暂时没有整理成功。原话已保留，可以稍后重试。';
      }
    } finally {
      if (this.alive) {
        this.organizing = false;
      }
    }
  }

  @Builder
  content() {
    Blank().height(20)
    guideHeading('说句话试试', '比如：“明天下午三点和老王开会。”说完停一两秒。')
    SpeechLevel()
    GuideCard({ inset: 16 }) {
      Text('转写').fontSize(12).lineHeight(16).fontColor(AppColors.faint)
      Text(this.transcript || this.waitingText()).fontSize(15).lineHeight(21)
        .fontColor(this.transcript ? AppColors.text : AppColors.faint).margin({ top: 6 })
      if (this.transcript && this.ready) {
        Divider().strokeWidth(0.5).color(AppColors.line).margin({ top: 14, bottom: 14 })
        Text(this.preview ? '整理预览' : '整理').fontSize(12).lineHeight(16).fontColor(AppColors.faint)
        if (this.title || this.items.length > 0) {
          Text(this.title).fontSize(15).lineHeight(21).fontWeight(FontWeight.Medium)
            .fontColor(AppColors.text).margin({ top: 6 })
          Text(this.summary).fontSize(12).lineHeight(16).fontColor(AppColors.sub).maxLines(3)
          ForEach(this.items, (item: string) => {
            Text('• ' + item).fontSize(12).lineHeight(16).fontColor(AppColors.primary).margin({ top: 4 })
          }, (item: string, index: number): string => index.toString() + item)
        } else {
          Text(this.organizing ? '正在整理…' : (this.preview ? '预览这句的整理结果' : '整理成事件和待办'))
            .fontSize(13).lineHeight(18).fontColor(this.organizing ? AppColors.sub : AppColors.primary)
            .padding({ top: 10, bottom: 8 }).onClick(() => { this.organize(); })
        }
      }
    }
    if (this.transcript && !this.ready) {
      Text('在“设置 → 整理模型”里配好模型，就能把原话整理成事件和待办。')
        .fontSize(12).lineHeight(16).fontColor(AppColors.faint).margin({ top: 10 })
    }
    if (this.message) {
      Text(this.message).fontSize(13).fontColor(AppColors.amber).margin({ top: 10 })
    }
  }

  @Builder
  actions() {
    SheetAction({ label: this.transcript.length > 0 ? '下一步' : '跳过，下一步',
      run: (): void => this.next() })
  }

  build() {
    GuideLayout({ content: this.content, actions: this.actions })
  }
}
