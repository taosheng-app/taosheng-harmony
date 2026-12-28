/** 夜间短暂醒来不结束睡眠。连续安静 15 分钟后撤销待确认的起床时间。 */
export const AUTO_RESLEEP_MS: number = 15 * 60 * 1000;
const MORNING: number = 5 * 60;
const NIGHT: number = 18 * 60;

export function isMorningWakeMinute(minute: number): boolean {
  return minute >= MORNING && minute < NIGHT;
}

/** 凌晨已有活动时，至少等到本地时间 05:45 才确认持续清醒。 */
export function earlyWakeConfirmed(minute: number): boolean {
  return isMorningWakeMinute(minute) && minute >= MORNING + 45;
}

export function reslept(now: number, lastEvidence: number, snoring: boolean): boolean {
  return lastEvidence > 0 && (snoring ? now > lastEvidence : now - lastEvidence >= AUTO_RESLEEP_MS);
}
