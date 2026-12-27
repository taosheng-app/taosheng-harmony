import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { CleanupPlan, CleanupResult, StorageCleanup } from './StorageCleanup';

/** 录音设置、存储页和每日调度共用。0 代表关闭自动清理。 */
export const RETAIN_OPTIONS: number[] = [0, 1, 3, 7, 30];
export const RETAIN_MAX: number = 365;

export interface RetainPolicy {
  days: number;
  lastMs: number;
  keepStarred: boolean;
  lastNote: string;
  lastText: string;
  lastAt: number;
}

function initialPolicy(): RetainPolicy {
  return { days: 0, lastMs: 0, keepStarred: true, lastNote: '', lastText: '', lastAt: 0 };
}

export class Retention {
  private static path(ctx: common.Context): string {
    return ctx.filesDir + '/retention.json';
  }

  private static read(ctx: common.Context): RetainPolicy {
    const path: string = Retention.path(ctx);
    const raw: string = AtomicFile.readText(path);
    if (!raw.trim() && !fileIo.accessSync(path) && !fileIo.accessSync(path + '.bak')) {
      return initialPolicy();
    }
    const p: RetainPolicy = JSON.parse(raw) as RetainPolicy;
    if (!p || !Number.isInteger(p.days) || p.days < 0 || p.days > RETAIN_MAX ||
      (p.keepStarred !== undefined && typeof p.keepStarred !== 'boolean')) {
      throw new Error('invalid_retention_policy');
    }
    return {
      days: p.days, keepStarred: p.keepStarred ?? true,
      lastMs: Number.isFinite(p.lastMs) ? p.lastMs : 0, lastAt: Number.isFinite(p.lastAt) ? p.lastAt : 0,
      lastText: p.lastText ?? '', lastNote: p.lastNote ?? '',
    };
  }

  /** Only seed brand new installations. An existing library with no policy previously meant unlimited retention. */
  static initIfEmpty(ctx: common.Context): void {
    try {
      for (const path of ['retention.json', 'retention.json.bak', 'segments', 'sessions', 'transcripts', 'digest', 'backups']) {
        if (fileIo.accessSync(ctx.filesDir + '/' + path)) return;
      }
      Retention.configure(ctx, 3, true);
    } catch (_) {}
  }

  static load(ctx: common.Context): RetainPolicy {
    try {
      return Retention.read(ctx);
    } catch (e) {
      return initialPolicy();
    }
  }

  static configure(ctx: common.Context, days: number, keepStarred: boolean): boolean {
    if (!Number.isInteger(days) || days < 0 || days > RETAIN_MAX) {
      return false;
    }
    try {
      const p = Retention.read(ctx);
      p.days = days;
      p.keepStarred = keepStarred;
      p.lastMs = 0;
      AtomicFile.writeText(Retention.path(ctx), JSON.stringify(p));
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 计划仅包含已经有原文的录音段。整场会话仅在用户手动确认时清理。 */
  static plan(ctx: common.Context, days: number, keep: boolean, now: number = Date.now()): CleanupPlan {
    return StorageCleanup.plan(ctx, 'segments', days, keep, now);
  }

  static apply(ctx: common.Context, plan: CleanupPlan, now: number = Date.now()): CleanupResult {
    const p = Retention.load(ctx);
    if (p.days <= 0 || plan.kind !== 'segments' || p.days !== plan.age || p.keepStarred !== plan.keepStarred) {
      return { removed: 0, bytes: 0, skipped: plan.segs, failed: 0, blocked: true };
    }
    const result = StorageCleanup.apply(ctx, plan, now);
    if (result.blocked) {
      return result;
    }
    p.lastMs = now;
    p.lastAt = now;
    p.lastNote = `retain=${p.days}d:${result.removed}files:${result.bytes}bytes:${result.failed}failed`;
    p.lastText = '';
    try {
      AtomicFile.writeText(Retention.path(ctx), JSON.stringify(p));
    } catch (e) {
      // 删除已发生，仍返回实际数量。下次运行重新预览剩余文件。
    }
    return result;
  }

  static sweep(ctx: common.Context, now: number = Date.now()): string {
    const p = Retention.load(ctx);
    if (p.days <= 0 || (now >= p.lastMs && now - p.lastMs < 86400000)) {
      return '';
    }
    const plan = Retention.plan(ctx, p.days, p.keepStarred, now);
    const result = Retention.apply(ctx, plan, now);
    return result.blocked ? 'retain=deferred' :
      `retain=${p.days}d:${result.removed}files:${result.bytes}bytes:${result.failed}failed`;
  }
}
