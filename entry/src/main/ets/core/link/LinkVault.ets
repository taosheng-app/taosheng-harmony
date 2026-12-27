import { common } from '@kit.AbilityKit';
import { DeviceVault } from '../DeviceVault';
import { DeviceFiles } from '../official/DeviceFiles';
import { LinkKeys, keyMaterial } from './LinkCrypto';
import { RemoteLink, displayName } from './LinkWire';
import { LinkRange, LinkShares, defaultRange, defaultShares, validLink, validPack, validRange, validShares } from './LinkRules';

export interface AgentEntry extends RemoteLink {
  owner: string;
  secretRef: string;
  dismissedUntil: number;
  completed: string[];
  syncedUntil: number;
}

interface Revoked {
  owner: string;
  id: string;
}

interface Preferences {
  owner: string;
  requested: LinkShares;
  range: LinkRange;
}

interface OnDevice {
  entries: AgentEntry[];
  removed: Revoked[];
  choices: Preferences[];
}

function fresh(): OnDevice {
  return { entries: [], removed: [], choices: [] };
}

function validOwner(owner: string): boolean {
  return /^TS-[A-Z0-9]{4}-[A-Z0-9]{4}$/.test(owner);
}

function validRef(r: Revoked): boolean {
  return !!r && validLink(r.id) && validOwner(r.owner);
}

/** 只有资产服务保存密钥。一次性口令、临时通行证和通道的开放状态都不写入磁盘。 */
export class LinkVault {
  private readonly files: DeviceFiles;
  private data: OnDevice;

  constructor(ctx: common.Context) {
    this.files = new DeviceFiles(ctx);
    this.data = this.read();
  }

  private read(): OnDevice {
    const raw = this.files.read('agent-links');
    if (!raw) return fresh();
    const state = JSON.parse(raw) as OnDevice;
    if (!state || !Array.isArray(state.choices) || !state.choices.every((p: Preferences): boolean =>
      !!p && validOwner(p.owner) && validShares(p.requested) && validRange(p.range)) ||
      !Array.isArray(state.removed) || !state.removed.every(validRef) ||
      !Array.isArray(state.entries)) throw new Error('link_storage');
    const known = new Set<string>();
    for (const entry of state.entries) {
      if (!entry || !validRef({ id: entry.id, owner: entry.owner }) ||
        typeof entry.secretRef !== 'string' || !entry.secretRef || known.has(entry.id) ||
        !Array.isArray(entry.completed) || !entry.completed.every(validPack) ||
        !Number.isSafeInteger(entry.pairedAt)) throw new Error('link_storage');
      known.add(entry.id);
      entry.name = displayName(entry.name);
    }
    return state;
  }

  save(): void {
    try {
      this.files.write('agent-links', JSON.stringify(this.data));
    } catch (_) {
      this.data = this.read();
      throw new Error('link_storage');
    }
  }

  requested(owner: string): LinkShares {
    const saved = this.data.choices.find(p => p.owner === owner);
    return saved ? { transcript: saved.requested.transcript, places: saved.requested.places,
      sleep: saved.requested.sleep, screen: saved.requested.screen } : defaultShares();
  }

  range(owner: string): LinkRange {
    const saved = this.data.choices.find(p => p.owner === owner);
    return saved ? { span: saved.range.span, since: saved.range.since } : defaultRange();
  }

  select(owner: string, requested: LinkShares, range: LinkRange): void {
    if (!validOwner(owner) || !validShares(requested) || !validRange(range)) throw new Error('link_scope');
    this.data.choices = this.data.choices.filter(p => p.owner !== owner);
    this.data.choices.push({ owner: owner, range: { span: range.span, since: range.since },
      requested: { transcript: requested.transcript, places: requested.places, sleep: requested.sleep, screen: requested.screen } });
    for (const row of this.rows(owner)) {
      row.completed = [];
      row.syncedUntil = 0;
    }
    this.save();
  }

  rows(owner: string): AgentEntry[] {
    return this.data.entries.filter((row: AgentEntry): boolean => row.owner === owner);
  }

  find(owner: string, id: string): AgentEntry | undefined {
    return this.data.entries.find((row: AgentEntry): boolean => row.id === id && row.owner === owner);
  }

  create(owner: string, id: string, keys: LinkKeys): void {
    if (!validRef({ owner: owner, id: id }) || !keyMaterial(keys) ||
      this.data.entries.some((row: AgentEntry): boolean => row.id === id)) throw new Error('link_invalid');
    const ref = DeviceVault.put('agent-' + id, JSON.stringify(keys));
    const entry: AgentEntry = { id: id, owner: owner, name: '', createdAt: Date.now(), pairedAt: 0,
      lastReadAt: 0, wantAt: 0, completed: [], syncedUntil: 0, secretRef: ref, dismissedUntil: 0 };
    this.data.entries.push(entry);
    try {
      this.save();
    } catch (e) {
      DeviceVault.release(ref);
      throw e as Error;
    }
  }

  keys(owner: string, id: string): LinkKeys {
    const entry = this.find(owner, id);
    if (!entry || !validLink(id)) throw new Error('link_gone');
    const keys = JSON.parse(DeviceVault.get('agent-' + id, entry.secretRef)) as LinkKeys;
    if (!keyMaterial(keys)) throw new Error('link_storage');
    return keys;
  }

  pendingRemoval(owner: string): string[] {
    return this.data.removed.filter((row: Revoked): boolean => row.owner === owner).map((row: Revoked): string => row.id);
  }

  markRemoved(owner: string, id: string): void {
    this.data.removed = this.data.removed.filter((row: Revoked): boolean => row.id !== id || row.owner !== owner);
    this.save();
  }

  forget(owner: string, id: string, removeRemote: boolean = true): void {
    const row = this.find(owner, id);
    if (!row) return;
    this.data.entries = this.data.entries.filter((entry: AgentEntry): boolean => entry.id !== id);
    if (removeRemote && !this.pendingRemoval(owner).includes(id)) this.data.removed.push({ owner: owner, id: id });
    this.save();
    DeviceVault.release(row.secretRef);
  }

  paired(owner: string, id: string, name: string, at: number): void {
    const entry = this.find(owner, id);
    if (!entry || !(at > 0)) return;
    entry.name = displayName(name);
    entry.pairedAt = at;
    this.save();
  }

  merge(owner: string, rows: RemoteLink[], pending: string): void {
    for (const entry of this.rows(owner)) {
      const row = rows.find((r: RemoteLink): boolean => r.id === entry.id);
      if (!row || !row.pairedAt) {
        if (entry.id !== pending) this.forget(owner, entry.id, !!row);
        continue;
      }
      entry.name = row.name;
      entry.pairedAt = row.pairedAt;
      entry.lastReadAt = Math.max(entry.lastReadAt, row.lastReadAt);
      entry.wantAt = row.wantAt;
    }
    this.save();
  }
}
