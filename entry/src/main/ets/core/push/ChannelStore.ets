import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Nutstore } from '../Nutstore';
import { DeviceVault } from '../DeviceVault';
import { DeviceFiles } from '../official/DeviceFiles';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { CHANNEL_KINDS, ChannelPlan, PushChannel, ResolvedChannel, checkFields, defaults, fields,
  formats } from './ChannelRules';
import { defaultPlan, validPlan } from './Subscription';

interface ChannelIndex {
  version: number;
  channels: PushChannel[];
}

function scope(channel: PushChannel): string {
  return 'push:' + channel.id + ':' + channel.kind + ':' + hexDigest(utf8(JSON.stringify(channel.values)));
}

function destination(kind: string, values: Record<string, string>): string {
  const keys: string[] = kind === 'Email' ? ['host', 'port', 'account'] :
    kind === 'Telegram' ? ['baseUrl'] : kind === 'MarkdownFolder' ? ['backend', 'url', 'endpoint', 'account', 'bucket'] :
      kind === 'Webhook' ? ['url'] : ['webhook'];
  return JSON.stringify(keys.map((key: string): string => values[key] ?? ''));
}

function uuid(): string {
  return util.generateRandomUUID(false).toLowerCase();
}

function validRow(row: PushChannel): boolean {
  if (!row || !/^[0-9a-f-]{36}$/.test(row.id) || !/^[0-9a-f-]{36}$/.test(row.revision) ||
    !CHANNEL_KINDS.includes(row.kind) || !formats(row.kind).includes(row.format) ||
    (row.audioSince !== undefined && (!Number.isSafeInteger(row.audioSince) || row.audioSince <= 0)) ||
    typeof row.name !== 'string' || row.name.trim() === '' || typeof row.enabled !== 'boolean' ||
    typeof row.vaultRef !== 'string' || !row.values || !Array.isArray(row.saved) || !validPlan(row.kind, row.plan)) return false;
  const items = fields(row.kind, row.values['backend']);
  return Object.keys(row.values).every(k => (k === 'backend' || items.some(f => !f.secret && f.key === k)) &&
    typeof row.values[k] === 'string') && row.saved.every(k => items.some(f => f.secret && f.key === k)) &&
    (row.saved.length === 0) === (row.vaultRef === '');
}

export function newChannel(kind: string, name: string, backend: string = ''): PushChannel {
  return { id: uuid(), revision: '', kind: kind, name: name, format: formats(kind)[0], enabled: true,
    values: defaults(kind, backend), vaultRef: '', saved: [], plan: defaultPlan(kind) };
}

export class ChannelStore {
  private readonly ctx: common.Context;
  private readonly files: DeviceFiles;

  constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.files = new DeviceFiles(ctx);
  }

  list(): PushChannel[] {
    const raw = this.files.read('channels');
    if (!raw) return [];
    try {
      const index = JSON.parse(raw) as ChannelIndex;
      if (index.version === 1 && Array.isArray(index.channels) && index.channels.every(validRow) &&
        new Set(index.channels.map((row: PushChannel): string => row.id)).size === index.channels.length) {
        return index.channels;
      }
    } catch (_) {}
    throw new Error('channel_state');
  }

  private write(rows: PushChannel[]): void {
    if (!rows.every(validRow)) throw new Error('channel_state');
    const doc: ChannelIndex = { version: 1, channels: rows };
    this.files.write('channels', JSON.stringify(doc));
  }

  private unpack(row: PushChannel): Record<string, string> {
    const result = defaults(row.kind, row.values['backend']);
    if (row.vaultRef !== '') {
      const secrets = JSON.parse(DeviceVault.get(scope(row), row.vaultRef)) as Record<string, string>;
      for (const key of row.saved) {
        if (typeof secrets[key] !== 'string' || !secrets[key]) throw new Error('vault');
        result[key] = secrets[key];
      }
    }
    for (const key of Object.keys(row.values)) result[key] = row.values[key];
    return result;
  }

  private linkedKey(): string {
    if (!Nutstore.load(this.ctx) || !Nutstore.base.startsWith('https://')) throw new Error('unlinked');
    return hexDigest(utf8(Nutstore.base + '\n' + Nutstore.account));
  }

  resolve(id: string, revision: string, sampleOnly: boolean = false): ResolvedChannel {
    const row = this.list().find(ch => ch.id === id);
    if (!row || row.revision !== revision || (!row.enabled && !sampleOnly)) throw new Error('changed');
    const values = this.unpack(row);
    if (checkFields(row.kind, values)) throw new Error('fields');
    if (row.kind === 'MarkdownFolder' && values['backend'] === 'linked') {
      if (this.linkedKey() !== row.linkedKey) throw new Error('changed');
      values['url'] = Nutstore.base;
      values['account'] = Nutstore.account;
      values['password'] = Nutstore.password;
    }
    return { channel: row, values: values };
  }

  /** 编辑时界面只持有非密字段、密钥是否已填写，以及用户本次输入的新值。 */
  prepare(row: PushChannel, edits: Record<string, string>, cleared: string[]): Record<string, string> {
    const old = this.list().find(ch => ch.id === row.id);
    if ((old && (old.kind !== row.kind || old.revision !== row.revision)) || (!old && row.revision)) {
      throw new Error('changed');
    }
    if (!row.name.trim() || row.name.length > 60 || /[\x00-\x1F]/.test(row.name)) throw new Error('name');
    if (!validPlan(row.kind, row.plan) || !formats(row.kind).includes(row.format)) throw new Error('subscription');
    const form = fields(row.kind, row.values['backend']);
    const keep = form.filter(f => f.secret && !edits[f.key] && !cleared.includes(f.key) &&
      old !== undefined && old.saved.includes(f.key));
    const prior = old && keep.length > 0 ? this.unpack(old) : defaults(row.kind);
    const values = defaults(row.kind, row.values['backend']);
    for (const f of form) {
      const key = f.key;
      if (!f.secret) {
        values[key] = (row.values[key] || '').trim() || f.fallback;
      } else if (edits[key]) {
        values[key] = key === 'headers' ? edits[key].split('\n').filter(line => line.trim() !== '').join('\n') : edits[key];
      } else if (keep.some(item => item.key === key)) {
        values[key] = prior[key];
      }
    }
    if (keep.length > 0 && destination(row.kind, prior) !== destination(row.kind, values)) {
      throw new Error('destination');
    }
    const invalid = checkFields(row.kind, values);
    if (invalid) throw new Error('field:' + invalid);
    return values;
  }

  save(row: PushChannel, edits: Record<string, string>, cleared: string[]): PushChannel {
    const values = this.prepare(row, edits, cleared);
    const rows = this.list();
    const index = rows.findIndex(ch => ch.id === row.id);
    const oldRef = index < 0 ? '' : rows[index].vaultRef;
    const plain: Record<string, string> = {};
    const secrets: Record<string, string> = {};
    if (row.kind === 'MarkdownFolder') plain['backend'] = values['backend'];
    for (const f of fields(row.kind, values['backend'])) {
      if (!f.secret) plain[f.key] = values[f.key];
      else if (values[f.key]) secrets[f.key] = values[f.key];
    }
    const next: PushChannel = { id: row.id, revision: uuid(), kind: row.kind, name: row.name.trim(),
      enabled: row.enabled, format: row.format, values: plain, saved: Object.keys(secrets),
      vaultRef: '', plan: JSON.parse(JSON.stringify(row.plan)) as ChannelPlan };
    if (next.kind === 'MarkdownFolder' && plain['backend'] === 'linked') next.linkedKey = this.linkedKey();
    if (next.enabled && next.plan.audio !== 'off') {
      const old = index >= 0 ? rows[index] : undefined;
      next.audioSince = old?.enabled && old.audioSince && next.linkedKey === old.linkedKey &&
        JSON.stringify(old.values) === JSON.stringify(plain) ?
        old.audioSince : Date.now();
    }
    if (next.saved.length) next.vaultRef = DeviceVault.put(scope(next), JSON.stringify(secrets));
    try {
      if (next.vaultRef && DeviceVault.get(scope(next), next.vaultRef) !== JSON.stringify(secrets)) {
        throw new Error('vault');
      }
      if (index < 0) rows.push(next);
      else rows[index] = next;
      this.write(rows);
    } catch (e) {
      DeviceVault.release(next.vaultRef);
      throw new Error('channel_write');
    }
    DeviceVault.release(oldRef);
    return next;
  }

  toggle(id: string, enabled: boolean): void {
    const rows = this.list();
    const row = rows.find(ch => ch.id === id);
    if (!row) throw new Error('changed');
    if (enabled && !row.enabled && row.plan.audio !== 'off') row.audioSince = Date.now();
    row.enabled = enabled;
    row.revision = uuid();
    this.write(rows);
  }

  usesFolder(uri: string): boolean {
    return this.list().some(row => row.kind === 'LocalFolder' && row.values['treeUri'] === uri);
  }

  remove(id: string): void {
    const rows = this.list();
    const old = rows.find(ch => ch.id === id);
    if (!old) return;
    this.write(rows.filter(ch => ch.id !== id));
    DeviceVault.release(old.vaultRef);
    this.files.removeDeliveryState(id);
  }
}
