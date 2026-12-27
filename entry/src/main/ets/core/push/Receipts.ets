import { common } from '@kit.AbilityKit';
import { DeviceFiles } from '../official/DeviceFiles';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { ResolvedChannel } from './ChannelRules';
import { targetKey } from './DocumentJournal';
import { Snapshot } from './PushSchedule';

export interface Receipt {
  id: string;
  day: string;
  topic: string;
  at: number;
  count: number;
  error: string;
}

interface StateFile {
  version: number;
  target: string;
  revision: string;
  snapshots: Snapshot[];
}

function validateId(id: string): void {
  if (!/^[a-f0-9-]{36}$/.test(id)) throw new Error('fields');
}

function valid(row: Snapshot, day: string): boolean {
  return row.key.startsWith(day + '/') && Array.isArray(row.ids) && Array.isArray(row.hashes) &&
    row.ids.length === row.hashes.length && row.ids.every(s => /^[a-f0-9]{64}$/.test(s)) &&
    row.hashes.every(s => /^[a-f0-9]{64}$/.test(s)) && typeof row.error === 'string' &&
    [row.slot, row.checked, row.completed, row.failed, row.failures].every(n => Number.isSafeInteger(n) && n >= 0);
}

export function channelError(problem: Error): string {
  const code = problem.message;
  return ['network', 'unavailable', 'limited', 'conflict', 'rejected', 'auth', 'fields', 'authority',
    'headers', 'vault', 'wifi', 'charge', 'path', 'source', 'uncertain', 'busy', 'unlinked', 'changed', 'size',
    'missing', 'channel_state'].includes(code) ? code : 'local';
}

export function recent(ctx: common.Context, id: string): Receipt[] {
  validateId(id);
  const raw = new DeviceFiles(ctx).read('history-' + id);
  if (!raw) return [];
  const list = JSON.parse(raw) as Receipt[];
  if (!Array.isArray(list) || !list.every(r => r.id === id && Number.isSafeInteger(r.at) &&
    Number.isSafeInteger(r.count) && typeof r.day === 'string' && typeof r.error === 'string' &&
    typeof r.topic === 'string')) throw new Error('channel_state');
  return list;
}

export function remember(ctx: common.Context, row: Receipt): void {
  const rows = recent(ctx, row.id);
  rows.unshift(row);
  new DeviceFiles(ctx).write('history-' + row.id, JSON.stringify(rows.slice(0, 100)));
  AppStorage.setOrCreate<number>('channelHistoryAt', row.at);
}

// 按目标和本地日期隔离进度。只保存单项指纹，不在历史或错误状态留原文和收件地址。
export class Receipts {
  private readonly files: DeviceFiles;
  private readonly id: string;
  private readonly revision: string;
  private readonly target: string;
  private readonly days = new Set<string>();
  readonly rows = new Map<string, Snapshot>();

  constructor(ctx: common.Context, remote: ResolvedChannel) {
    this.files = new DeviceFiles(ctx);
    this.id = remote.channel.id;
    validateId(this.id);
    this.revision = remote.channel.revision;
    const v = remote.values;
    const parts = ['to','host','webhook','token','topic','sendKey','chatId','baseUrl','backend'].map(k => v[k] ?? '');
    this.target = hexDigest(utf8(targetKey(remote) + '\n' + JSON.stringify(parts)));
  }

  private name(day: string): string {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) throw new Error('fields');
    return 'push-' + this.id + '-' + day.replace(/-/g, '');
  }

  load(day: string): void {
    if (this.days.has(day)) return;
    const raw = this.files.read(this.name(day));
    if (raw) {
      const doc = JSON.parse(raw) as StateFile;
      if (doc.version !== 1 || !Array.isArray(doc.snapshots) || !doc.snapshots.every(row => valid(row, day))) {
        throw new Error('channel_state');
      }
      if (doc.target === this.target) {
        for (const row of doc.snapshots) {
          if (doc.revision !== this.revision && row.error !== 'uncertain') {
            row.failed = 0;
            row.failures = 0;
            row.error = '';
          }
          this.rows.set(row.key, row);
        }
      }
    }
    this.days.add(day);
  }

  release(day: string): void {
    this.rows.forEach((row: Snapshot) => {
      if (row.key.startsWith(day + '/')) this.rows.delete(row.key);
    });
    this.days.delete(day);
  }

  write(row: Snapshot): void {
    const day = row.key.split('/')[0];
    if (!this.days.has(day) || !valid(row, day)) throw new Error('channel_state');
    this.rows.set(row.key, row);
    const snapshots: Snapshot[] = [];
    this.rows.forEach((value: Snapshot) => {
      if (value.key.startsWith(day + '/')) snapshots.push(value);
    });
    const doc: StateFile = { version: 1, target: this.target, revision: this.revision, snapshots: snapshots };
    this.files.write(this.name(day), JSON.stringify(doc));
  }
}
