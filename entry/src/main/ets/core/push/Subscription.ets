import { PushDaily, PushSub, PushTiming, PUSH_RECORD_KINDS } from '../PushDaily';
import { ChannelPlan, folderKind, supportsRecords } from './ChannelRules';

export function defaultPlan(kind: string): ChannelPlan {
  const records = supportsRecords(kind);
  const mail = kind === 'Email' || kind === 'Telegram';
  const sub = PushDaily.defaultSub();
  sub.records = records ? PUSH_RECORD_KINDS.slice() : [];
  sub.sleep = false;
  sub.reminders = !records || mail;
  sub.skillCards = records && !mail;
  sub.lines = 'off';
  if (mail) sub.recordsTiming = PushDaily.timingYesterday(22 * 60);
  return { sub: sub, incremental: records, fullCheckAt: records && !mail && kind !== 'Ima' ? 22 * 60 : -1,
    audio: 'off', audioText: 'none', audioLayout: 'segments', wifiOnly: true, chargingOnly: false,
    imports: false, calls: false };
}

export function preset(kind: string, mode: string): ChannelPlan {
  const plan = defaultPlan(kind);
  const sub = plan.sub;
  if (mode === 'notify') {
    sub.records = [];
    sub.reminders = true;
    sub.skillCards = true;
    plan.incremental = false;
    plan.fullCheckAt = -1;
  } else if (mode === 'archive' && supportsRecords(kind)) {
    sub.reminders = false;
    sub.skillCards = true;
    sub.recordsTiming = PushDaily.timingToday([1320]);
    sub.linesTiming = PushDaily.timingToday([1320]);
    sub.lines = 'all';
    sub.layout = 'day';
    plan.incremental = false;
    plan.fullCheckAt = -1;
  } else if (mode === 'agent' && supportsRecords(kind)) {
    sub.recordsTiming = PushDaily.timingChange(30);
    sub.reminders = false;
    sub.skillCards = true;
    plan.fullCheckAt = kind === 'Ima' ? -1 : 1320;
  }
  return plan;
}

function minute(n: number): boolean {
  return Number.isInteger(n) && n >= 0 && n < 1440;
}

function timingValid(t: PushTiming, yesterday: boolean): boolean {
  if (!t) return false;
  if (t.type === 'change') return Number.isInteger(t.gap) && t.gap >= 1 && t.gap <= 1440;
  if (t.type === 'manual') return true;
  if (t.type === 'yesterday') return yesterday && minute(t.at);
  return t.type === 'today' && Array.isArray(t.times) && t.times.length > 0 && t.times.length <= 24 &&
    t.times.every(minute) && Array.isArray(t.weekdays) && t.weekdays.every((n: number): boolean =>
      Number.isInteger(n) && n >= 1 && n <= 7);
}

export function validPlan(kind: string, plan: ChannelPlan): boolean {
  if (!plan || !plan.sub) return false;
  const sub = plan.sub;
  if (![sub.footprint, sub.dailyReview, sub.weeklyReview, sub.skillCards, sub.reminders, sub.topics,
    sub.things, sub.screenTime, sub.sleep, sub.excludeMedia, plan.incremental, plan.wifiOnly, plan.chargingOnly,
    plan.imports, plan.calls].every((v: boolean): boolean => typeof v === 'boolean')) return false;
  if (!Array.isArray(sub.records) || !sub.records.every((s: string): boolean => PUSH_RECORD_KINDS.includes(s)) ||
    !['off', 'me', 'all'].includes(sub.lines) || !['category', 'day'].includes(sub.layout) ||
    ![0, 7, 30, 90, 365].includes(sub.rangeDays) || !minute(sub.footprintAt) || !minute(sub.screenTimeAt) ||
    !(sub.sleepAt === -1 || minute(sub.sleepAt)) || !(plan.fullCheckAt === -1 || minute(plan.fullCheckAt))) return false;
  if (!supportsRecords(kind) && (sub.records.length || sub.lines !== 'off' || sub.topics || sub.things ||
    plan.incremental || plan.fullCheckAt !== -1)) return false;
  if (!['off', 'speech', 'all'].includes(plan.audio) || (plan.audio !== 'off' && !folderKind(kind)) ||
    !['daily', 'segments', 'both', 'none'].includes(plan.audioText) ||
    !['segments', 'bundled'].includes(plan.audioLayout)) return false;
  return timingValid(sub.recordsTiming, true) && timingValid(sub.linesTiming, true) &&
    timingValid(sub.topicsTiming, false) && timingValid(sub.thingsTiming, false);
}

export function enabledTopics(plan: ChannelPlan, hasScreenHistory: boolean = true): string[] {
  const s: PushSub = plan.sub;
  const list: string[] = [];
  if (s.dailyReview) list.push('dailyReview');
  if (s.weeklyReview) list.push('weeklyReview');
  if (s.skillCards) list.push('skillCards');
  if (s.reminders) list.push('reminders');
  if (s.records.length > 0) list.push('records');
  if (s.lines !== 'off') list.push('lines');
  if (s.topics) list.push('topics');
  if (s.things) list.push('things');
  if (s.footprint) list.push('footprint');
  if (s.screenTime && hasScreenHistory) list.push('screenTime');
  if (s.sleep) list.push('sleep');
  if (plan.audio !== 'off') list.push('audio');
  return list;
}
