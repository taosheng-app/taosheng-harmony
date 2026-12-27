/** 日程使用本地日历。时区或夏令时变化时，前一天同一时刻可能相隔 23 或 25 小时。 */
export function localSlot(now: number, minutes: number, offset: number = 0): number {
  const date = new Date(now);
  return new Date(date.getFullYear(), date.getMonth(), date.getDate() + offset,
    Math.floor(minutes / 60), minutes % 60, 0, 0).getTime();
}

export function latestSlot(now: number, minutes: number): number {
  const due = localSlot(now, minutes);
  return due > now ? localSlot(now, minutes, -1) : due;
}

/** 校时容差只用于可重新计时的信号和调度历史，不改录音、隐私水位或用户选定的时刻。 */
export function futureTime(value: number, now: number): boolean {
  return value > now + 60000;
}

export function signalTime(value: number, now: number): number {
  return futureTime(value, now) ? now : value;
}

export interface ReviewAttempt {
  due: number;
  at: number;
  count: number;
}

export function reviewAttempt(last: ReviewAttempt | undefined, due: number, now: number): ReviewAttempt | undefined {
  if (last && (!Number.isSafeInteger(last.at) || !Number.isSafeInteger(last.due) ||
    !Number.isSafeInteger(last.count) || last.count < 1 || last.count > 3)) throw new Error('review_attempt');
  const prior = last && last.due === due && !futureTime(last.at, now) ? last : undefined;
  const count = prior?.count ?? 0;
  if (prior && (count >= 3 || now < prior.at + (count === 1 ? 10 : 20) * 60000)) return undefined;
  return { due: due, at: now, count: count + 1 };
}
