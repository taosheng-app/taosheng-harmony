import { common } from '@kit.AbilityKit';
import { DeviceFiles } from './official/DeviceFiles';
import { AppFlags, Settings } from './Settings';
import { MemoryStore } from './MemoryStore';
import { Diary, ReviewDoc } from './Diary';
import { ReviewNotice } from './ReviewNotice';
import { reviewWindow, ReviewWindow, inReview } from './ReviewScope';
import { PendingJob, SegmentStore, TranscriptRow } from './SegmentStore';
import { futureTime, latestSlot, ReviewAttempt, reviewAttempt } from './WallClock';
import { Runtime } from './Runtime';

export interface ReviewResult {
  doc?: ReviewDoc;
  partial: boolean;
  busy: boolean;
}

/** 只预处理截止前的相关录音。同一天已有人工修改或还原事件时，不为出回顾强制重做整天。 */
async function prepare(ctx: common.Context, scope: ReviewWindow, now: number, manual: boolean): Promise<boolean> {
  const pending = (): boolean => SegmentStore.loadPending(ctx).some((j: PendingJob) =>
    !j.importId && inReview(scope, j.startMs));
  let partial = false;
  try {
    if (pending() && Runtime.reviewDrain) await Runtime.reviewDrain();
    partial = pending();
  } catch (_) {
    partial = true;
  }
  for (const day of [scope.first, scope.day]) {
    const rows = MemoryStore.transcripts(ctx, day);
    const candidates = rows.filter((row: TranscriptRow): boolean => !row.importId && !row.digestedAt &&
      !row.sourceEventId && row.playbackDigest !== 1 && inReview(scope, row.startMs));
    if (!candidates.length || MemoryStore.loadDay(ctx, day, true).events.length) continue;
    const ready = manual ? undefined : MemoryStore.autoReadyIds(ctx, day, now);
    if (ready && !candidates.some((r: TranscriptRow) => ready.includes(r.id))) {
      partial = true;
      continue;
    }
    try {
      const digest = await MemoryStore.runDigest(ctx, day, ready);
      if (!digest.events.length) partial = true;
    } catch (_) {
      partial = true;
    }
  }
  return partial;
}

/** 每次从本地截止时刻确定日期。延迟和重试只作用于该日，不能移动明天的计划。 */
export class ReviewDelivery {
  private static running: boolean = false;

  static due(now: number): number {
    const minutes = Settings.clockMin(AppFlags.autoDiaryAt);
    return latestSlot(now, minutes < 0 ? 1320 : minutes);
  }

  static async manual(ctx: common.Context, day: string, writing: () => void): Promise<ReviewResult> {
    if (ReviewDelivery.running) return { partial: false, busy: true };
    ReviewDelivery.running = true;
    try {
      const scope = reviewWindow(day);
      Diary.load(ctx, day, true);
      const partial = await prepare(ctx, scope, Date.now(), true);
      if (reviewWindow(day).end !== scope.end) throw new Error('review_changed');
      writing();
      return { doc: await Diary.generate(ctx, day), partial: partial, busy: false };
    } finally {
      ReviewDelivery.running = false;
    }
  }

  static async run(ctx: common.Context, now: number, force: boolean): Promise<string> {
    if (!AppFlags.autoDiary || ReviewDelivery.running) return '';
    const due = ReviewDelivery.due(now);
    if (futureTime(AppFlags.reviewSince, now)) Settings.startReviewClock(ctx);
    if (!force && due < AppFlags.reviewSince) return '';
    const day = SegmentStore.dayOf(force ? now : due);
    const scope = reviewWindow(day);
    ReviewDelivery.running = true;
    try {
      const old = Diary.load(ctx, day, true);
      if (old?.ok && (force || (old.at >= due && !futureTime(old.at, now)))) return '';
      if (!force) {
        const files = new DeviceFiles(ctx);
        const raw = files.read('review-schedule');
        const last = raw ? JSON.parse(raw) as ReviewAttempt : undefined;
        const attempt = reviewAttempt(last, due, now);
        if (!attempt) return '';
        files.write('review-schedule', JSON.stringify(attempt));
      }
      await prepare(ctx, scope, now, force);
      if (!AppFlags.autoDiary || (!force && (ReviewDelivery.due(Date.now()) !== due ||
        AppFlags.reviewSince > due))) return '';
      const current = Diary.load(ctx, day, true);
      if (current?.ok && current.at >= due && !futureTime(current.at, Date.now())) return '';
      const doc = await Diary.generate(ctx, day);
      if (doc.ok && !force && ReviewDelivery.due(Date.now()) === due && AppFlags.reviewSince <= due) {
        await ReviewNotice.publish(ctx, day);
      }
      return doc.ok ? 'diary=1' : 'diary=0';
    } finally {
      ReviewDelivery.running = false;
    }
  }
}
