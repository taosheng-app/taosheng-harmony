import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { audioParts } from './ChannelAudio';
import { PushChannel } from './ChannelRules';
import { ChannelStore } from './ChannelStore';
import { isoDay } from './PushSchedule';
import { Receipts } from './Receipts';

export function subscribedDay(row: PushChannel, day: string, now: number): boolean {
  return row.enabled && row.plan.audio !== 'off' && !!row.audioSince && day >= isoDay(row.audioSince) &&
    day <= isoDay(now) && (!row.plan.sub.rangeDays || day >= isoDay(now, 1 - row.plan.sub.rangeDays));
}

const cursors = new Map<string, number>();

/** 每轮除今天、昨天外再轮转一个旧日期，离线多天后也能继续。 */
export function catchUpDay(ctx: common.Context, row: PushChannel, now: number): string {
  if (!row.audioSince || row.plan.audio === 'off' || isoDay(row.audioSince) >= isoDay(now, -1)) return '';
  const root = ctx.filesDir + '/segments';
  if (!fileIo.accessSync(root)) return '';
  const yesterday = isoDay(now, -1);
  const days = fileIo.listFileSync(root).filter(day => /^\d{4}-\d{2}-\d{2}$/.test(day) &&
    day < yesterday && subscribedDay(row, day, now)).sort();
  if (!days.length) return '';
  const index = (cursors.get(row.id) ?? 0) % days.length;
  cursors.set(row.id, index + 1);
  return days[index];
}

/** 只约束按保留时长清理的原声。用户发起的隐私删除不受上传状态阻拦。 */
export class AudioHold {
  private readonly ctx: common.Context;
  private readonly now: number;
  private readonly store: ChannelStore;
  private readonly channels: PushChannel[];
  private readonly receipts = new Map<string, Receipts>();

  constructor(ctx: common.Context, now: number) {
    this.ctx = ctx;
    this.now = now;
    this.store = new ChannelStore(ctx);
    this.channels = this.store.list().filter(ch => ch.enabled && ch.plan.audio !== 'off');
  }

  pending(day: string): Set<string> {
    const keep = new Set<string>();
    for (const row of this.channels) {
      if (!subscribedDay(row, day, this.now)) continue;
      let ledger = this.receipts.get(row.id);
      if (!ledger) {
        ledger = new Receipts(this.ctx, this.store.resolve(row.id, row.revision));
        this.receipts.set(row.id, ledger);
      }
      ledger.load(day);
      const state = ledger.rows.get(day + '/audio');
      const done = new Map<string, string>();
      if (state) {
        for (let i = 0; i < state.ids.length; i++) done.set(state.ids[i], state.hashes[i]);
      }
      for (const part of audioParts(this.ctx, day, row.plan)) {
        if (!part.clips.length || done.get(hexDigest(utf8(part.path))) === part.stamp) continue;
        for (const clip of part.clips) keep.add(clip.path);
      }
      ledger.release(day);
    }
    return keep;
  }
}
