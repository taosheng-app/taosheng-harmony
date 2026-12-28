import { BusinessError } from '@kit.BasicServicesKit';
import { Permissions, common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { allAllowed, requestPermissions } from '../platform/Permission';
import { Recorder } from '../core/Recorder';
import { CaptureMark } from '../core/CaptureMark';
import { AppFlags } from '../core/Settings';
import { LocationStore, LocationTracker } from '../core/LocationStore';
import { Quiet } from '../core/Quiet';
import { log } from './CaptureLog';

export interface CaptureActivity {
  recording: boolean;
  sleeping: boolean;
  autoSleepOn: boolean;
}

/** 由一次录音页面会话持有。普通录音和夜间监测共享常驻麦克风和系统长时任务。 */
export class CaptureRuntime {
  private context: () => common.UIAbilityContext;
  private activity: () => CaptureActivity;
  private autoLog: (key: string, value: string | number) => void;
  private keeperRecorder: Recorder = new Recorder();
  private keeperOn: boolean = false;
  /** 常驻采集启动的单飞锁：两条启动路径（aboutToAppear 定时器 / 开始录音）必须共用一次 init+start。 */
  private keeperStarting: Promise<void> | undefined = undefined;
  private longTaskOn: boolean = false;
  /** 当前长时任务实际携带的模式（逗号分隔），与 desiredLongTaskModes() 比较后做热更新。 */
  private longTaskModes: string = '';
  private longTaskBusy: boolean = false;

  constructor(context: () => common.UIAbilityContext, activity: () => CaptureActivity,
    autoLog: (key: string, value: string | number) => void, bindMicGap: (rec: Recorder) => void) {
    bindMicGap(this.keeperRecorder);
    this.context = context;
    this.activity = activity;
    this.autoLog = autoLog;
  }

  owns(rec: Recorder): boolean {
    return this.keeperRecorder === rec;
  }

  get backgroundActive(): boolean {
    return this.longTaskOn;
  }

  get keeperActive(): boolean {
    return this.keeperOn;
  }

  keeperRunning(): boolean {
    return this.keeperRecorder.isRunning();
  }

  sinkCount(): number {
    return this.keeperRecorder.sinkCount();
  }

  /** 交接时以底层采集状态为准。失效的采集不再分给前台录音或夜间监测。 */
  sharedRecorder(): Recorder | undefined {
    if (!this.keeperRecorder.isRunning()) {
      this.keeperOn = false;
      return undefined;
    }
    return this.keeperRecorder;
  }

  checkLongTask(): void {
    if (!this.longTaskOn) {
      log('watchdog_bg_missing', 1);
      this.requestLongTask();
    } else if (this.longTaskModes !== this.desiredLongTaskModes().join(',')) {
      // 兜底：位置开关/系统授权变化没有触发 AppStorage 通知时，也在下一轮看门狗同步模式。
      log('watchdog_bg_mode_sync', `${this.longTaskModes}->${this.desiredLongTaskModes().join(',')}`);
      this.syncLongTaskModes().catch((e: Error) => {
        log('bg_sync_error', e.message);
      });
    }
  }

  async ensureMic(): Promise<boolean> {
    const permissions: Permissions[] = ['ohos.permission.MICROPHONE'];
    let ok: boolean = await allAllowed(permissions);
    if (!ok) {
      ok = await requestPermissions(permissions);
    }
    log('mic_perm', ok ? 'granted' : 'denied');
    return ok;
  }

  /** 长时任务应带模式：只有“记录全天位置”已开且已有定位权限时才附带 location。 */
  private desiredLongTaskModes(): string[] {
    const wantLoc: boolean = AppFlags.locationOn && LocationStore.hasPermission();
    return wantLoc ? ['audioRecording', 'location'] : ['audioRecording'];
  }

  resetLongTaskState(): void {
    this.longTaskOn = false;
    this.longTaskModes = '';
  }

  private async startLongTask(): Promise<void> {
    try {
      const ctx = this.context();
      const info: wantAgent.WantAgentInfo = {
        wants: [{ bundleName: ctx.abilityInfo.bundleName, abilityName: ctx.abilityInfo.name }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1007,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      const modes: string[] = this.desiredLongTaskModes();
      let applied: string[] = modes;
      let started: boolean = false;
      try {
        await backgroundTaskManager.startBackgroundRunning(ctx, modes, agent);
        started = true;
        log('bg_modes', modes.join(','));
      } catch (e) {
        const err = e as BusinessError;
        log('bg_start_error', `${err.code}:${err.message}`);
        // 位置长时任务失败时退回纯录音保活，不能因为定位拖掉录音。
        if (modes.length > 1) {
          try {
            await backgroundTaskManager.startBackgroundRunning(ctx, ['audioRecording'], agent);
            applied = ['audioRecording'];
            started = true;
            log('bg_modes', 'audioRecording');
          } catch (e2) {
            const err2 = e2 as BusinessError;
            log('bg_start_error', `${err2.code}:${err2.message}`);
          }
        }
      }
      if (started) {
        this.longTaskOn = true;
        this.longTaskModes = applied.join(',');
        log('bg_start', 'ok');
      } else {
        this.resetLongTaskState();
      }
    } catch (e) {
      const err = e as BusinessError;
      log('bg_start_error', `${err.code}:${err.message}`);
      this.resetLongTaskState();
    }
  }

  async requestLongTask(): Promise<void> {
    if (this.longTaskOn || this.longTaskBusy) {
      return;
    }
    this.longTaskBusy = true;
    try {
      await this.startLongTask();
    } finally {
      this.longTaskBusy = false;
    }
  }

  /**
   * 已在运行的长时任务按最新位置设置热更新模式：
   * updateBackgroundRunning 原地更新（不打断录音）；系统不支持/失败时再停掉重建，
   * 重建仍失败则看门狗下一轮继续重试。这样“先开录音、后开全天位置”也能在锁屏后继续拿到定位。
   */
  async syncLongTaskModes(): Promise<void> {
    if (!this.longTaskOn || this.longTaskBusy) {
      return;
    }
    const want: string[] = this.desiredLongTaskModes();
    const wantKey: string = want.join(',');
    if (wantKey === this.longTaskModes) {
      return;
    }
    this.longTaskBusy = true;
    try {
      const ctx = this.context();
      try {
        await backgroundTaskManager.updateBackgroundRunning(ctx, want);
        this.longTaskModes = wantKey;
        log('bg_update', 'ok');
        log('bg_modes', wantKey);
        return;
      } catch (e) {
        const err = e as BusinessError;
        log('bg_update_error', `${err.code}:${err.message}`);
      }
      try {
        await backgroundTaskManager.stopBackgroundRunning(ctx);
      } catch (e2) {
        const err2 = e2 as BusinessError;
        log('bg_stop_error', `${err2.code}:${err2.message}`);
      }
      this.resetLongTaskState();
      log('bg_mode_rebuild', wantKey);
      await this.startLongTask();
    } finally {
      this.longTaskBusy = false;
    }
  }

  async stopLongTask(): Promise<void> {
    if (!this.longTaskOn) {
      return;
    }
    try {
      const ctx = this.context();
      await backgroundTaskManager.stopBackgroundRunning(ctx);
      log('bg_stop', 'ok');
    } catch (e) {
      const err = e as BusinessError;
      log('bg_stop_error', `${err.code}:${err.message}`);
    }
    this.resetLongTaskState();
  }

  /**
   * 常驻采集：一次授权后保持一路 16k PCM 的 AudioCapturer 会话，
   * 夜间只把 sink 切给 SleepTracker，不再在锁屏后新建麦克风。
   * 常驻采集是麦克风的唯一 owner：普通录音和夜间监测都是挂在它上面的消费者。
   * 单飞（in-flight Promise）+ 以 capturer 真实状态为准，避免两条启动路径并发
   * init/start 同一个 capturer 触发 6800301 illegal state，也不能因为一半失败
   * 就把已经在跑的采集标记成未运行。
   */
  async startKeeper(): Promise<void> {
    if (Quiet.active(Date.now()) !== null) {
      // 停录时段内常驻采集也不该起来：否则“不录音”只停了一半，麦克风仍在占着。
      log('quiet_keeper_skip', 1);
      return;
    }
    const state: CaptureActivity = this.activity();
    if (state.sleeping || !state.autoSleepOn) {
      return;
    }
    if (this.keeperRecorder.isRunning()) {
      if (!this.keeperOn) {
        this.keeperOn = true;
        log('sleep_keeper_recover', 1);
        this.autoLog('keeper_recover', 1);
      }
      return;
    }
    const inflight: Promise<void> | undefined = this.keeperStarting;
    if (inflight !== undefined) {
      await inflight;
      return;
    }
    this.keeperStarting = this.openKeeper();
    try {
      await this.keeperStarting;
    } finally {
      this.keeperStarting = undefined;
    }
  }

  private async openKeeper(): Promise<void> {
    const ctx = this.context();
    const granted: boolean = await this.ensureMic();
    if (!granted) {
      log('sleep_keeper_denied', 1);
      return;
    }
    await this.requestLongTask();
    try {
      if (!this.keeperRecorder.isRunning()) {
        await this.keeperRecorder.init();
        await this.keeperRecorder.start();
      }
      this.keeperOn = true;
      CaptureMark.markActive(ctx, 'keeper');
      log('sleep_keeper_start', 1);
      this.autoLog('keeper_start', 1);
      LocationTracker.start(ctx).catch((e: Error) => {
        log('location_keeper_start_error', e.message);
      });
    } catch (e) {
      if (this.keeperRecorder.isRunning()) {
        // 另一条路径已经把它拉起来了：以现实为准，不当失败处理。
        this.keeperOn = true;
        log('sleep_keeper_recover', `${e}`);
        this.autoLog('keeper_recover', `${e}`);
        return;
      }
      log('sleep_keeper_error', `${e}`);
      this.autoLog('keeper_error', `${e}`);
      this.keeperOn = false;
      await this.stopLongTask();
    }
  }

  async stopKeeper(): Promise<void> {
    if (!this.keeperOn) {
      return;
    }
    // 普通录音或睡眠检测还在用这一路采集时不能拔掉，否则它们会一起断。
    const state: CaptureActivity = this.activity();
    if (state.recording || state.sleeping) {
      log('sleep_keeper_busy', `${state.recording ? 1 : 0}:${state.sleeping ? 1 : 0}`);
      return;
    }
    this.keeperOn = false;
    try {
      await this.keeperRecorder.release();
    } catch (e) {
      log('sleep_keeper_stop_error', `${e}`);
    }
    log('sleep_keeper_stop', 1);
    this.autoLog('keeper_stop', 1);
    const after: CaptureActivity = this.activity();
    if (!after.recording && !after.sleeping) {
      LocationTracker.stop();
      CaptureMark.markClean(this.context());
    }
  }
}
