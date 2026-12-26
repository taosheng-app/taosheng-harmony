import { common } from '@kit.AbilityKit';
import { ErrorEvent, MessageEvents, worker } from '@kit.ArkTS';
import { AppliedSpeakers, applySpeakers, SpeakerBatch } from '../core/SpeakerUpdates';
import { UiLanguage } from '../i18n/UiLanguage';

/** 与页面生命周期分离。识别计算在专有线程，变更按日期在转写写入侧合并。 */
export class SpeakerReview {
  private static thread?: worker.ThreadWorker;

  static start(ctx: common.UIAbilityContext, days: number): void {
    if (SpeakerReview.thread || ![1, 7, 30].includes(days)) {
      return;
    }
    AppStorage.setOrCreate('speakerReviewing', true);
    AppStorage.setOrCreate('speakerReviewResult',
      UiLanguage.text($r('app.string.ui_speaker_running'), [days.toString()]));
    let seen: number = 0;
    let named: number = 0;
    let failed: boolean = false;
    const finish = (text: string): void => {
      const thread = SpeakerReview.thread;
      SpeakerReview.thread = undefined;
      AppStorage.setOrCreate('speakerReviewResult', text);
      AppStorage.setOrCreate('speakerReviewing', false);
      if (thread) {
        thread.terminate();
      }
    };
    const incomplete = (): void => {
      finish(seen > 0 ? UiLanguage.text($r('app.string.ui_speaker_partial'), [seen.toString()]) :
        UiLanguage.text($r('app.string.ui_speaker_failed')));
    };
    try {
      const thread = new worker.ThreadWorker('entry/ets/workers/SpeakerWorker.ets', { name: 'taosheng-rejudge' });
      SpeakerReview.thread = thread;
      thread.onmessage = (e: MessageEvents): void => {
        if (thread !== SpeakerReview.thread) {
          return;
        }
        const m = e.data as Record<string, Object>;
        if (m.msgType === 'ready') {
          if (m.ok !== true) {
            incomplete();
            return;
          }
          thread.postMessage({ msgType: 'rejudge', days: days });
        } else if (m.msgType === 'speakerBatch') {
          try {
            const stats: AppliedSpeakers = applySpeakers(ctx, e.data as SpeakerBatch);
            seen += stats.rows;
            named += stats.named;
          } catch (e) {
            failed = true;
          }
        } else if (m.msgType === 'rejudged') {
          if (failed || (m.ok !== true && !!m.err)) {
            incomplete();
          } else {
            const seconds: string = (Number(m.ms) / 1000).toFixed(1);
            finish(seen > 0 ? UiLanguage.text($r('app.string.ui_speaker_finished'),
              [seen.toString(), named.toString(), seconds]) : UiLanguage.text($r('app.string.ui_speaker_empty')));
          }
        }
      };
      thread.onerror = (err: ErrorEvent): void => {
        if (thread === SpeakerReview.thread) {
          incomplete();
        }
      };
      thread.onmessageerror = (e: MessageEvents): void => {
        if (thread === SpeakerReview.thread) {
          incomplete();
        }
      };
      thread.postMessage({ msgType: 'init', context: ctx });
    } catch (e) {
      incomplete();
    }
  }
}
