import { Modules, Part } from '../modules/Modules';
import { Access, Feature } from '../access/Access';
import { common } from '@kit.AbilityKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { MemoryStore } from '../MemoryStore';
import { catchUpDay, subscribedDay } from './AudioHold';
import { audioParts, deliverAudio } from './ChannelAudio';
import { ChannelDelivery } from './ChannelDelivery';
import { isDocument, publication } from './ChannelDiff';
import { PushChannel, folderKind } from './ChannelRules';
import { ChannelStore } from './ChannelStore';
import { collectContent, topicLabel } from './PushContent';
import { PushMessage, part, render } from './PushMessage';
import { blocked, emptySnapshot, isoDay, Snapshot, WindowKey, windows } from './PushSchedule';
import { channelError, Receipt, Receipts, remember } from './Receipts';

export interface Preview {
  topic: string;
  title: string;
  count: number;
  content: string;
  bytes: number;
}

export interface SendReport {
  completed: number;
  error: string;
  failures: number;
}

function receipt(row: PushChannel, task: WindowKey, count: number, error: string): Receipt {
  return { id: row.id, day: task.day, topic: task.topic, at: Date.now(), count: count, error: error };
}

function success(state: Snapshot, task: WindowKey, now: number): void {
  state.checked = now;
  state.completed = now;
  state.slot = Math.max(state.slot, task.slot);
  state.failed = 0;
  state.failures = 0;
  state.error = '';
}

function failed(state: Snapshot, reason: string, now: number): void {
  state.checked = now;
  state.failed = now;
  state.failures++;
  state.error = reason;
}

function testMessage(at: number): PushMessage {
  const day = isoDay(at);
  return { title: UiLanguage.text($r('app.string.ui_ch_test')), type: 'test', at: at, date: day,
    path: 'test/taosheng-test.md', markdown: UiLanguage.text($r('app.string.ui_ch_test_body')) };
}

function allowedDay(row: PushChannel, day: string, now: number): boolean {
  const range = row.plan.sub.rangeDays;
  const time = new Date(day + 'T12:00:00').getTime();
  return Number.isFinite(time) && isoDay(time) === day && day <= isoDay(now) && (!range || day >= isoDay(now, 1 - range));
}

export function historyDays(ctx: common.Context, row: PushChannel, limit: number, now: number): string[] {
  if (!isDocument(row.kind) || ![0, 7, 30, 90, 365].includes(limit)) throw new Error('fields');
  return MemoryStore.allDays(ctx).filter((day: string): boolean =>
    allowedDay(row, day, now) && day < isoDay(now) && (limit === 0 || day >= isoDay(now, -limit))).sort().reverse();
}

class Execution {
  private readonly ctx: common.Context;
  private readonly store: ChannelStore;
  private readonly row: PushChannel;
  private readonly ledger: Receipts;
  readonly delivery: ChannelDelivery;

  constructor(ctx: common.Context, row: PushChannel, sampleOnly: boolean) {
    this.ctx = ctx;
    this.store = new ChannelStore(ctx);
    const resolved = this.store.resolve(row.id, row.revision, sampleOnly);
    this.row = resolved.channel;
    this.delivery = new ChannelDelivery(ctx, resolved);
    this.ledger = new Receipts(ctx, resolved);
  }

  current(sampleOnly: boolean = false): void {
    const active = this.store.list().find(ch => ch.id === this.row.id);
    if (!active || (!active.enabled && !sampleOnly) || active.revision !== this.row.revision) throw new Error('changed');
  }

  tasks(now: number, day: string, only: string): WindowKey[] {
    if (day) {
      if (!allowedDay(this.row, day, now)) throw new Error('fields');
      this.ledger.load(day);
    } else {
      this.ledger.load(isoDay(now));
      this.ledger.load(isoDay(now, -1));
    }
    const tasks = windows(this.row.plan, now, this.ledger.rows, day, only);
    if (day) return tasks;
    const old = catchUpDay(this.ctx, this.row, now);
    if (old) {
      this.ledger.load(old);
      const state = this.ledger.rows.get(old + '/audio');
      if (!state || !blocked(state, now)) tasks.push({ topic: 'audio', day: old, verify: false, slot: 0 });
    }
    return tasks.filter(task => task.topic !== 'audio' || subscribedDay(this.row, task.day, now));
  }

  release(day: string): void {
    this.ledger.release(day);
  }

  async send(task: WindowKey, manual: boolean): Promise<Receipt> {
    this.current(task.topic === 'test');
    const row = this.row;
    const now = Date.now();
    const key = task.day + '/' + task.topic;
    const state = this.ledger.rows.get(key) ?? emptySnapshot(key);
    let count = 0;
    let inFlight = false;
    try {
      if (task.topic === 'test') {
        await this.delivery.deliver(testMessage(now), true);
        return receipt(row, task, 1, '');
      }
      if (task.topic === 'audio') {
        count = await deliverAudio(this.ctx, row, task.day, this.delivery, state, manual,
          (): void => this.current(), (): void => this.ledger.write(state));
        if (!count && !state.error) return receipt(row, task, 0, '');
      } else {
        const parts = await collectContent(this.ctx, task.day, task.topic, row.plan, now, folderKind(row.kind));
        // 晚到的内容下次仍有机会投递；空读不能清除已有文档或推进定时窗口。
        if (!parts.length) return receipt(row, task, 0, '');
        const pub = publication(row, task, parts, state, now, manual);
        const document = isDocument(row.kind);
        const skip = !pub.count || (!manual && pub.same && !(document && task.verify));
        if (skip && !task.slot && !state.error) return receipt(row, task, 0, '');
        if (!skip) {
          this.current();
          if (!document) {
            // 远端若已收件而本机中途退出，下次由用户确认，不自动重复发送。
            state.failed = now;
            state.error = 'uncertain';
            this.ledger.write(state);
            inFlight = true;
          }
          await this.delivery.deliver(pub.message, task.verify);
          count = pub.count;
        }
        state.ids = pub.ids;
        state.hashes = pub.hashes;
      }
      success(state, task, now);
      this.ledger.write(state);
      return receipt(row, task, count, '');
    } catch (e) {
      let reason = channelError(e as Error);
      if (inFlight && ['network', 'unavailable', 'local'].includes(reason)) reason = 'uncertain';
      if (task.topic !== 'test' && reason !== 'changed') {
        const old = state.error;
        failed(state, reason, now);
        this.ledger.write(state);
        if (!manual && old === reason && ['wifi', 'charge'].includes(reason)) return receipt(row, task, 0, '');
      }
      return receipt(row, task, 0, reason);
    }
  }
}

export class ChannelRunner {
  private static readonly active = new Set<string>();
  private static ticking: boolean = false;

  static busy(id: string): boolean {
    return ChannelRunner.active.has(id);
  }

  static tick(ctx: common.Context): void {
    if (!Access.canUse(Feature.AutoPush)) return;
    if (ChannelRunner.ticking) return;
    ChannelRunner.ticking = true;
    ChannelRunner.automatic(ctx).catch(() => {}).finally(() => { ChannelRunner.ticking = false; });
  }

  private static async automatic(ctx: common.Context): Promise<void> {
    const rows = new ChannelStore(ctx).list();
    for (const row of rows) {
      if (!row.enabled || ChannelRunner.busy(row.id)) continue;
      await ChannelRunner.run(ctx, row, [], '');
    }
  }

  static async preview(ctx: common.Context, row: PushChannel, day: string): Promise<Preview[]> {
    const now = Date.now();
    if (!allowedDay(row, day, now)) throw new Error('fields');
    const list: Preview[] = [];
    for (const task of windows(row.plan, now, new Map<string, Snapshot>(), day)) {
      if (task.topic === 'audio') {
        const files = audioParts(ctx, task.day, row.plan);
        const bytes = files.reduce((sum: number, file): number => sum + file.bytes, 0);
        if (files.length) list.push({ topic: task.topic, title: UiLanguage.text(topicLabel(task.topic)),
          count: files.length, bytes: bytes, content: '' });
        continue;
      }
      const parts = await collectContent(ctx, day, task.topic, row.plan, now, folderKind(row.kind));
      if (!parts.length) continue;
      const doc = publication(row, task, parts, emptySnapshot(''), now, true);
      list.push({ topic: task.topic, title: doc.message.title, count: doc.count, bytes: 0,
        content: part(render(doc.message, row.format), 8000) });
    }
    return list;
  }

  static async test(ctx: common.Context, row: PushChannel): Promise<SendReport> {
    return ChannelRunner.run(ctx, row, [isoDay(Date.now())], 'test');
  }

  static async manual(ctx: common.Context, row: PushChannel, day: string, only: string = ''): Promise<SendReport> {
    if (!day) throw new Error('fields');
    return ChannelRunner.run(ctx, row, [day], only);
  }

  static async backfill(ctx: common.Context, row: PushChannel, limit: number): Promise<SendReport> {
    const days = historyDays(ctx, row, limit, Date.now());
    if (!days.length) return { completed: 0, failures: 0, error: '' };
    return ChannelRunner.run(ctx, row, days, '', true);
  }

  private static async run(ctx: common.Context, row: PushChannel, days: string[], only: string,
    backfill: boolean = false): Promise<SendReport> {
    if (!Modules.has(Part.Push)) return { completed: 0, failures: 1, error: 'disabled' };
    if (ChannelRunner.busy(row.id)) return { completed: 0, failures: 1, error: 'busy' };
    ChannelRunner.active.add(row.id);
    AppStorage.setOrCreate<number>('channelHistoryAt', Date.now());
    let work: Execution | undefined = undefined;
    const result: SendReport = { completed: 0, failures: 0, error: '' };
    try {
      work = new Execution(ctx, row, only === 'test');
      for (const day of days.length ? days : ['']) {
        const now = Date.now();
        const tasks: WindowKey[] = only === 'test' ?
          [{ day: day, topic: 'test', slot: 0, verify: true }] : work.tasks(now, day, only);
        for (const task of tasks) {
          if (backfill && task.topic === 'reminders') continue;
          const sent = await work.send(task, day !== '');
          if (sent.error || sent.count) remember(ctx, sent);
          if (sent.error) {
            result.failures++;
            if (!result.error) result.error = sent.error;
            if (['changed', 'auth', 'vault', 'authority', 'limited', 'uncertain'].includes(sent.error)) return result;
          } else {
            result.completed += sent.count;
          }
        }
        if (backfill) work.release(day);
        if (backfill && result.failures) break;
      }
    } catch (e) {
      result.error = channelError(e as Error);
      result.failures++;
      try {
        remember(ctx, { id: row.id, day: days[0] ?? isoDay(Date.now()), topic: only, at: Date.now(),
          count: 0, error: result.error });
      } catch (_) {}
    } finally {
      try { if (work) await work.delivery.close(); } catch (_) {}
      ChannelRunner.active.delete(row.id);
      AppStorage.setOrCreate<number>('channelHistoryAt', Date.now());
    }
    return result;
  }
}
