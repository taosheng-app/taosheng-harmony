import { common } from '@kit.AbilityKit';
import { connection } from '@kit.NetworkKit';
import { AsrRouter } from './AsrRouter';
import { AsrResult } from './CloudAsr';
import { PendingJob } from './SegmentStore';
import { AppFlags } from './Settings';
import { LocalAsr, LocalAsrOptions } from './LocalAsr';
import { Runtime } from './Runtime';
import { UiLanguage } from '../i18n/UiLanguage';

interface Outage {
  since: number;
  next: number;
}

export function localPolicy(source: string): boolean {
  if (source === 'official') return true;
  if (source === 'custom') return AppFlags.customUseLocal;
  if (source === 'doubao') return AppFlags.doubaoUseLocal;
  return false;
}

export function automaticJob(job: PendingJob): boolean {
  return !job.source && !job.importId;
}

export class RecoveryWindow {
  private readonly outages: Map<string, Outage> = new Map();
  private network: number = -1;
  private batchAt: number = 0;
  private draining: boolean = false;

  waiting(source: string, now: number): boolean {
    const status = this.outages.get(source);
    return !!status && status.since <= now && status.next > now;
  }

  failed(source: string, now: number): void {
    if (this.waiting(source, now)) return;
    const since = Math.min(now, this.outages.get(source)?.since ?? now);
    this.outages.set(source, { since: since, next: now + Math.max(60000, Math.min(now - since, 960000)) });
  }

  recovered(source: string): void {
    this.outages.delete(source);
  }

  observe(id: number): void {
    if (id < 0) return;
    if (id > 0 && id !== this.network) this.outages.clear();
    this.network = id;
  }

  reset(): void {
    this.outages.clear();
    this.drained();
  }

  defer(now: number, idle: boolean): boolean {
    if (!idle) {
      this.drained();
      return false;
    }
    if (this.draining) return false;
    if (this.batchAt === 0 || now < this.batchAt - 600000) this.batchAt = now + 600000;
    if (now < this.batchAt) return true;
    this.draining = true;
    return false;
  }

  drained(): void {
    this.batchAt = 0;
    this.draining = false;
  }
}

export interface TranscribeOutcome {
  result?: AsrResult;
  waiting?: string;
  fallback?: boolean;
}

function retryLocal(response: AsrResult, attempts: number): boolean {
  if (response.unsent) return true;
  if ([401, 403].includes(response.httpCode) || response.protocolError) return true;
  return attempts >= 2 && (response.httpCode >= 500 || response.timedOut === true);
}

/** 只对自动任务临时改用随包本机模型。显式导入、重做均不改来源。 */
export class AsrRecovery {
  readonly window: RecoveryWindow = new RecoveryWindow();
  private offline: boolean = false;

  updateNetwork(): void {
    try {
      const net = connection.getDefaultNetSync();
      const id = net?.netId ?? 0;
      this.offline = id === 0;
      this.window.observe(id);
    } catch (_) {
      this.offline = false;
    }
  }

  canSelect(source: string, job: PendingJob, now: number): boolean {
    if (!AsrRouter.isCloud(source)) return true;
    if ((Runtime.asrForceRunOnce || !this.window.waiting(source, now)) && !this.offline) return true;
    return automaticJob(job) && localPolicy(source);
  }

  async run(ctx: common.Context, job: PendingJob, source: string, wifiBlocked: boolean, idle: boolean,
    allowed: () => boolean, localOptions?: LocalAsrOptions): Promise<TranscribeOutcome> {
    const cloud = AsrRouter.isCloud(source);
    const automatic = automaticJob(job);
    const canSwitch = automatic && localPolicy(source);
    const blocked = cloud && (this.offline || wifiBlocked || this.window.waiting(source, Date.now()));
    let failure: AsrResult | undefined = undefined;
    if (!blocked) {
      if (source === 'local' && automatic && this.window.defer(Date.now(), idle)) return { waiting: UiLanguage.text($r('app.string.ui_ar_batch')) };
      const result = await AsrRouter.transcribe(ctx, job.path, source, job.startMs, job.importKind, automatic, allowed, localOptions);
      if (!cloud) return { result: result };
      if (result.unsent || result.hold) this.window.failed(source, Date.now());
      else this.window.recovered(source);
      if (result.ok) return { result: result };
      if (!result.unsent && !result.hold && (!canSwitch || !retryLocal(result, job.attempts + 1))) return { result: result };
      if (!result.unsent && canSwitch) this.window.failed(source, Date.now());
      failure = result;
    }
    const held: TranscribeOutcome = failure?.hold ? { waiting: failure.err } : failure && !failure.unsent ? { result: failure } :
      { waiting: wifiBlocked ? UiLanguage.text($r('app.string.ui_ar_wifi')) : UiLanguage.text($r('app.string.ui_ar_deferred')) };
    if (!canSwitch || !allowed() || AsrRouter.current() !== source || !localPolicy(source)) return held;
    if (this.window.defer(Date.now(), idle)) return { waiting: UiLanguage.text($r('app.string.ui_ar_batch')) };
    try {
      if (!await LocalAsr.ensure(ctx) || !allowed() || !localPolicy(source) || AsrRouter.current() !== source) return held;
      const local = await LocalAsr.transcribe(ctx, job.path, localOptions);
      if (local.ok) return { result: local, fallback: true };
    } catch (_) {}
    return held;
  }
}
