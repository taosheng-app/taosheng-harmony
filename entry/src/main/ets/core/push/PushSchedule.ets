import { PushTiming } from '../PushDaily';
import { ChannelPlan } from './ChannelRules';
import { enabledTopics } from './Subscription';

export interface WindowKey {
  day: string;
  topic: string;
  slot: number;
  verify: boolean;
}

export interface Snapshot {
  key: string;
  ids: string[];
  hashes: string[];
  completed: number;
  checked: number;
  failed: number;
  failures: number;
  error: string;
  slot: number;
}

export function isoDay(at: number, offset: number = 0): string {
  const d = new Date(at);
  d.setDate(d.getDate() + offset);
  return String(d.getFullYear()) + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' +
    String(d.getDate()).padStart(2, '0');
}

function atMinute(now: number, minute: number): number {
  const d = new Date(now);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate(), Math.floor(minute / 60), minute % 60).getTime();
}

export function emptySnapshot(key: string): Snapshot {
  return { key: key, ids: [], hashes: [], completed: 0, checked: 0, failed: 0, failures: 0, error: '', slot: 0 };
}

export function topicTiming(plan: ChannelPlan, topic: string): PushTiming | undefined {
  if (topic === 'records') return plan.sub.recordsTiming;
  if (topic === 'lines') return plan.sub.linesTiming;
  if (topic === 'topics') return plan.sub.topicsTiming;
  if (topic === 'things') return plan.sub.thingsTiming;
  return undefined;
}

export function setTiming(plan: ChannelPlan, topic: string, value: PushTiming): void {
  if (topic === 'records') plan.sub.recordsTiming = value;
  if (topic === 'lines') plan.sub.linesTiming = value;
  if (topic === 'topics') plan.sub.topicsTiming = value;
  if (topic === 'things') plan.sub.thingsTiming = value;
}

export function blocked(previous: Snapshot, now: number): boolean {
  if (!previous.failed || now < previous.failed) return false;
  // 不确定是否已经送达的非幂等消息由用户决定是否重发。
  if (['auth', 'fields', 'authority', 'source', 'conflict', 'uncertain', 'vault', 'unlinked', 'size'].includes(previous.error)) {
    return true;
  }
  if (previous.error === 'wifi' || previous.error === 'charge') return false;
  const pause = Math.min(6 * 3600000, 300000 * Math.pow(2, Math.min(7, previous.failures - 1)));
  return now - previous.failed < pause;
}

function scheduled(topic: string, plan: ChannelPlan, now: number, previous: Snapshot, day: string): WindowKey | undefined {
  if (blocked(previous, now)) return undefined;
  const rule = topicTiming(plan, topic);
  const result: WindowKey = { topic: topic, day: day, slot: 0, verify: false };
  if (rule) {
    if (rule.type === 'manual') return undefined;
    if (rule.type === 'today' && rule.weekdays.length && !rule.weekdays.includes(new Date(now).getDay() || 7)) return undefined;
    if (rule.type === 'yesterday') result.slot = atMinute(now, rule.at);
    if (rule.type === 'today') {
      for (const m of rule.times) {
        const at = atMinute(now, m);
        if (at <= now) result.slot = Math.max(result.slot, at);
      }
    }
    const full = plan.fullCheckAt < 0 ? 0 : atMinute(now, plan.fullCheckAt);
    if (full && full <= now && previous.slot < full && rule.type !== 'yesterday' &&
      (rule.type === 'change' || result.slot > 0)) {
      result.verify = true;
      result.slot = Math.max(result.slot, full);
    }
    if (rule.type === 'change' && !result.verify) {
      const interval = now - previous.completed;
      if (previous.completed > 0 && interval >= 0 && interval < rule.gap * 60000) return undefined;
      return result;
    }
    if (!result.slot || result.slot > now || (previous.slot >= result.slot && previous.slot <= now)) return undefined;
    return result;
  }
  const minute = topic === 'footprint' ? plan.sub.footprintAt : topic === 'screenTime' ?
    plan.sub.screenTimeAt : topic === 'sleep' ? plan.sub.sleepAt : -1;
  if (minute >= 0) {
    result.slot = atMinute(now, minute);
    if (now < result.slot || previous.slot === result.slot) return undefined;
  }
  return result;
}

export function windows(plan: ChannelPlan, now: number, snapshots: Map<string, Snapshot>, manual: string = '',
  only: string = ''): WindowKey[] {
  const send: WindowKey[] = [];
  for (const topic of enabledTopics(plan)) {
    if (only && only !== topic) continue;
    if (manual) {
      send.push({ topic: topic, day: manual, slot: 0, verify: true });
      continue;
    }
    const yesterday = topicTiming(plan, topic)?.type === 'yesterday';
    const day = isoDay(now, yesterday ? -1 : 0);
    const key = day + '/' + topic;
    const task = scheduled(topic, plan, now, snapshots.get(key) ?? emptySnapshot(key), day);
    if (task) send.push(task);
    // 回顾、技能和夜间结果可能在跨日后才写入，昨天已有的内容按指纹去重。
    if (['dailyReview', 'weeklyReview', 'skillCards', 'sleep', 'audio'].includes(topic)) {
      const prior = isoDay(now, -1);
      const prev = prior + '/' + topic;
      const late = scheduled(topic, plan, now, snapshots.get(prev) ?? emptySnapshot(prev), prior);
      if (late) send.push(late);
    }
  }
  return send;
}
