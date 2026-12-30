import { ErrorEvent, MessageEvents, worker } from '@kit.ArkTS';
import { Context } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MediaBudget } from '../core/MediaBudget';
import { log } from './CaptureLog';
import { SpeakerInitMsg, SpeakerJobMsg, SpeakerReady, SpeakerResult } from './SpeakerMessages';

/** 维护分人线程和请求的对应关系。切到夜间或线程退出时仍要交还已完成的转写文本。 */
export class SpeakerAnalysis {
  private thread: worker.ThreadWorker | undefined = undefined;
  private sequence: number = 0;
  private pending: Map<number, (result: SpeakerResult) => void> = new Map<number, (result: SpeakerResult) => void>();

  static unavailable(reason: string, seq: number = -1): SpeakerResult {
    return {
      msgType: 'done', ok: false, seq: seq, ms: 0, diarMs: 0, turns: 0, speakers: 0, hasTurns: false,
      tag: [], overlap: [], who: [], score: [], multi: [], profile: [], err: reason,
    };
  }

  start(context: Context): void {
    this.stop();
    try {
      const thread = new worker.ThreadWorker('entry/ets/workers/SpeakerWorker.ets', { name: 'taosheng-speaker' });
      this.thread = thread;
      thread.onmessage = (event: MessageEvents): void => {
        if (this.thread !== thread) {
          return;
        }
        const type: string = (event.data as Record<string, string>).msgType;
        if (type === 'ready') {
          const ready = event.data as SpeakerReady;
          log('speaker_ready', `${ready.ok ? 1 : 0}:${ready.ms}`);
        } else if (type === 'done') {
          const result = event.data as SpeakerResult;
          const callback = this.pending.get(result.seq);
          if (callback !== undefined) {
            this.pending.delete(result.seq);
            callback(result);
          }
        }
      };
      thread.onexit = (code: number): void => {
        if (this.thread === thread) {
          this.thread = undefined;
          this.finishPending('worker_exit');
        }
      };
      thread.onerror = (event: ErrorEvent): void => {
        if (this.thread === thread) {
          this.stop('worker_error');
        }
      };
      thread.onmessageerror = (event: MessageEvents): void => {
        if (this.thread === thread) {
          this.finishPending('message_error');
        }
      };
      const init: SpeakerInitMsg = { msgType: 'init', context: context };
      thread.postMessage(init);
    } catch (e) {
      log('speaker_start_error', (e as BusinessError).code);
      this.stop('init_error');
    }
  }

  analyze(path: string, day: string, starts: number[], ends: number[], audio?: ArrayBuffer): Promise<SpeakerResult> {
    return new Promise<SpeakerResult>((resolve: (result: SpeakerResult) => void) => {
      const thread = this.thread;
      if (thread === undefined) {
        resolve(SpeakerAnalysis.unavailable('no_worker'));
        return;
      }
      const seq: number = ++this.sequence;
      const job: SpeakerJobMsg = { msgType: 'job', seq: seq, path: path, day: day, starts: starts, ends: ends,
        constrained: MediaBudget.constrained() };
      this.pending.set(seq, resolve);
      try {
        if (audio && audio.byteLength > 0) {
          try {
            job.audio = audio;
            thread.postMessage(job, [audio]);
            return;
          } catch (_) {
            job.audio = undefined;
          }
        }
        thread.postMessage(job);
      } catch (e) {
        this.pending.delete(seq);
        resolve(SpeakerAnalysis.unavailable('send_error', seq));
      }
    });
  }

  stop(reason: string = 'worker_stopped'): void {
    const previous = this.thread;
    this.thread = undefined;
    this.finishPending(reason);
    try {
      previous?.terminate();
    } catch (e) {
      log('spk_terminate_skip', (e as BusinessError).code);
    }
  }

  private finishPending(reason: string): void {
    this.pending.forEach((resolve: (result: SpeakerResult) => void, seq: number): void => {
      resolve(SpeakerAnalysis.unavailable(reason, seq));
    });
    this.pending.clear();
  }
}
