/**
 * 定时整理的调度规则（对齐原版 PipelineDue / PipelineRunRules / TimedDigestRecovery）。
 *
 * 纯规则，不读时钟、不碰 preferences，方便逐条自测：
 *  - 间隔模式：下一次 = 上次开始 + 间隔；可重试失败时按 5/10/20… 分钟退避，最长不超过间隔；
 *    密钥/额度这类阻塞错误不缩短间隔，仍按设定间隔再试，用户改好配置后无需手动点。
 *  - 时间点模式：以「配置代次 + 开始跟踪时间 + 本轮完成凭据」判断有没有漏点；
 *    同一代次里只补最近一个已到期的点；完成或阻塞后记完成凭据，旧代次的完成记录不会影响新配置。
 *  - 每次尝试开始先写 lastAttempt/failures（进程中途被杀也能接续），完成后用
 *    started 时刻作为下一次间隔的起点（不是完成时刻，避免每轮漂移）。
 */
export type DigestFailure = 'none' | 'retryable' | 'blocked';

export interface DigestHistory {
  lastAttempt: number;
  lastSuccess: number;
  failure: DigestFailure;
  failures: number;
}

export interface DigestTicket {
  generation: string;
  target: number;
}

export interface DigestDecision {
  due: boolean;
  dueAt: number;
  ticket?: DigestTicket;
}

export interface DigestTimedState {
  generation: string;
  since: number;
  completed: number;
}

export class DigestSchedule {
  /** 可重试失败的首次退避（分钟）；后续翻倍，封顶为整理间隔。 */
  static readonly RETRY_BASE_MS: number = 5 * 60 * 1000;

  static empty(): DigestHistory {
    return { lastAttempt: 0, lastSuccess: 0, failure: 'none', failures: 0 };
  }

  static normalizeInterval(intervalMinutes: number): number {
    if (Number.isNaN(intervalMinutes) || !Number.isFinite(intervalMinutes)) {
      return 30;
    }
    return Math.max(1, Math.floor(intervalMinutes));
  }

  /** 对齐 PipelineDue.nextAttemptAt：可重试失败指数退避（5m,10m,20m…），封顶一个间隔。 */
  static nextAttemptAt(mode: string, intervalMinutes: number, history: DigestHistory): number {
    const interval: number = DigestSchedule.normalizeInterval(intervalMinutes) * 60000;
    let delay: number = interval;
    if (history.failure === 'retryable') {
      const exp: number = Math.min(Math.max(history.failures - 1, 0), 30);
      delay = Math.min(interval, DigestSchedule.RETRY_BASE_MS * Math.pow(2, exp));
    }
    return history.lastAttempt + delay;
  }

  /** 一次定时尝试开始：先落 lastAttempt，并把在途状态标成 Retryable。 */
  static started(before: DigestHistory, at: number): DigestHistory {
    return {
      lastAttempt: at,
      lastSuccess: before.lastSuccess,
      failure: 'retryable',
      failures: before.failures + 1,
    };
  }

  /**
   * 一次定时尝试完成（对齐 PipelineRunRules.completed）：
   * 成功：lastSuccess=完成时刻，清失败计数；可重试/阻塞：保留旧 lastSuccess，失败计数 +1。
   * lastAttempt 保持本轮开始时刻，下一次间隔从开始时刻算，不随整理耗时漂移。
   */
  static completed(before: DigestHistory, startedAt: number, now: number,
    retry: boolean, blocked: boolean): DigestHistory {
    const failure: DigestFailure = blocked ? 'blocked' : (retry ? 'retryable' : 'none');
    return {
      lastAttempt: startedAt,
      lastSuccess: failure === 'none' ? now : before.lastSuccess,
      failure: failure,
      failures: failure === 'none' ? 0 : before.failures + 1,
    };
  }

  /** 时间点完成凭据：失败可重试时不消费（下轮重试同一点）；成功或阻塞消费。 */
  static consumeTicket(retry: boolean, blocked: boolean): boolean {
    return !retry || blocked;
  }

  /** 对齐 TimedDigestRecovery.pending：取 (max(开始跟踪, 已完成), now] 里最近的一个时间点。 */
  static pendingTimed(generation: string, enabled: boolean, since: number, completed: number,
    now: number, candidates: number[]): DigestTicket | null {
    if (!enabled || generation === '') {
      return null;
    }
    const watermark: number = Math.max(since, completed);
    let latest: number = -1;
    for (let i = 0; i < candidates.length; i++) {
      const t: number = candidates[i];
      if (t > watermark && t <= now && t > latest) {
        latest = t;
      }
    }
    if (latest < 0) {
      return null;
    }
    return { generation: generation, target: latest };
  }

  /** 对齐 DigestTime.recent：今天和昨天的所有时间点（更早的漏点合并进最近一次到期任务）。 */
  static recentPoints(points: number[], now: number): number[] {
    const d: Date = new Date(now);
    const out: number[] = [];
    for (let dayOff = 0; dayOff <= 1; dayOff++) {
      for (let i = 0; i < points.length; i++) {
        const m: number = points[i];
        if (m < 0 || m > 1439) {
          continue;
        }
        const t: number = new Date(d.getFullYear(), d.getMonth(), d.getDate() - dayOff,
          Math.floor(m / 60), m % 60, 0, 0).getTime();
        out.push(t);
      }
    }
    return out;
  }

  /** 对齐 DigestTime.next：严格晚于 now 的最近时间点，最多看今天起 3 天。找不到返回 0。 */
  static nextPoint(points: number[], now: number): number {
    const d: Date = new Date(now);
    let next: number = 0;
    for (let dayOff = 0; dayOff <= 2; dayOff++) {
      for (let i = 0; i < points.length; i++) {
        const m: number = points[i];
        if (m < 0 || m > 1439) {
          continue;
        }
        const t: number = new Date(d.getFullYear(), d.getMonth(), d.getDate() + dayOff,
          Math.floor(m / 60), m % 60, 0, 0).getTime();
        if (t > now && (next <= 0 || t < next)) {
          next = t;
        }
      }
    }
    return next;
  }

  /**
   * 对齐 PipelineDue.decide 的到点判断（Busy/Offline 由调用方在到点后再挡，保留 due 状态）：
   *  - 时间点模式没有待办点 → 不到点；
   *  - 正常：到点=时间点目标（或间隔模式 nextAttemptAt）；
   *  - 可重试失败：时间点模式取 max(目标, 下次重试)，间隔模式就是 nextAttemptAt。
   */
  static decide(mode: string, now: number, intervalMinutes: number, history: DigestHistory,
    ticket: DigestTicket | null): DigestDecision {
    const timed: boolean = mode === 'time';
    if (timed && ticket === null) {
      return { due: false, dueAt: 0 };
    }
    const retryAt: number = DigestSchedule.nextAttemptAt(mode, intervalMinutes, history);
    let dueAt: number = retryAt;
    if (timed && ticket !== null) {
      dueAt = history.failure === 'retryable' ? Math.max(ticket.target, retryAt) : ticket.target;
    }
    if (now < dueAt) {
      return { due: false, dueAt: dueAt };
    }
    if (timed && ticket !== null) {
      return { due: true, dueAt: dueAt, ticket: ticket };
    }
    return { due: true, dueAt: dueAt };
  }
}