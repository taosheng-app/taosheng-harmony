import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { AtomicFile } from '../AtomicFile';
import { textHash } from '../backup/VolumeFiles';
import { DeviceVault } from '../DeviceVault';
import { BEAN, SONI, TAG, RecorderPeer, SavedRecorder, sameRecorder } from './Discovery';
import { Pairing } from './TagDriver';

export function cardDirectory(ctx: common.Context): string {
  const root = ctx.filesDir + '/device-private/recorders';
  if (!fileIo.accessSync(root)) fileIo.mkdirSync(root, true);
  return root;
}

export function partialPath(root: string, id: string, key: string): string {
  if (!/^[0-9a-f]{64}$/.test(key)) throw new Error('card_store');
  return root + '/' + textHash(id) + '-' + key + '.part';
}

/** 断点只用于近期续传。已入队的原声、提交日志及其工作目录不参与按时间清理。 */
export function prunePartials(root: string, id: string = '', now: number = Date.now()): void {
  const prefix = id ? textHash(id) + '-' : '';
  if (!fileIo.accessSync(root)) return;
  const until = now - 7 * 86400000;
  for (const name of fileIo.listFileSync(root)) {
    if (!/^[0-9a-f]{64}-[0-9a-f]{64}\.part$/.test(name) || !name.startsWith(prefix)) continue;
    const path = root + '/' + name;
    const done = root + '/' + name.slice(65, 129) + '.done';
    if (id || fileIo.accessSync(done) || fileIo.statSync(path).mtime * 1000 < until) fileIo.unlinkSync(path);
  }
}

export function readCardState(path: string): string {
  const raw = AtomicFile.readText(path);
  if (!raw && (fileIo.accessSync(path) || fileIo.accessSync(path + '.bak'))) throw new Error('card_store');
  return raw;
}

function validate(rows: SavedRecorder[]): void {
  if (!Array.isArray(rows)) throw new Error('card_store');
  const seen = new Set<string>();
  for (const row of rows) {
    if (!row || typeof row.id !== 'string' || !/^[0-9a-f-]{36}$/.test(row.id) || seen.has(row.id) ||
      ![BEAN, SONI, TAG].includes(row.kind) || typeof row.name !== 'string' || typeof row.handle !== 'string' ||
      !row.handle || typeof row.identity !== 'string' || typeof row.auto !== 'boolean' ||
      (row.auto && !['local', 'custom', 'doubao', 'official'].includes(row.autoSource ?? '')) ||
      (row.held !== undefined && typeof row.held !== 'boolean') ||
      (row.autoTarget && !/^[0-9a-f]{64}$/.test(row.autoTarget)) ||
      !Number.isSafeInteger(row.lastSync) || !Number.isSafeInteger(row.pairedAt) ||
      (row.vaultRef !== undefined && !/^[0-9a-f-]{36}$/.test(row.vaultRef)) ||
      (row.serial !== undefined && typeof row.serial !== 'string')) throw new Error('card_store');
    seen.add(row.id);
  }
}

export class RecorderBook {
  private path: string;
  private ctx: common.Context;
  constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.path = ctx.filesDir + '/device-private/recorders/paired.json';
  }

  all(): SavedRecorder[] {
    const raw = readCardState(this.path);
    if (!raw) return [];
    const rows = JSON.parse(raw) as SavedRecorder[];
    validate(rows);
    return rows;
  }

  peer(item: RecorderPeer): SavedRecorder {
    const rows = this.all();
    const saved = rows.find((d: SavedRecorder): boolean => sameRecorder(d, item));
    if (saved) {
      if (item.identity && !saved.identity) saved.identity = item.identity;
      saved.handle = item.handle;
      return saved;
    }
    if (rows.some((d: SavedRecorder): boolean => d.handle === item.handle)) throw new Error('card_identity');
    return { id: util.generateRandomUUID(), kind: item.kind, name: item.name, handle: item.handle,
      identity: item.identity, pairedAt: Date.now(), auto: false, lastSync: 0 };
  }

  save(record: SavedRecorder): void {
    const list = this.all().filter((d: SavedRecorder): boolean => d.id !== record.id);
    if (list.some((d: SavedRecorder): boolean => d.handle === record.handle ||
      (d.kind === record.kind && ((!!d.serial && d.serial === record.serial) ||
        (!!d.identity && d.identity === record.identity))))) throw new Error('card_identity');
    list.push(record);
    list.sort((a: SavedRecorder, b: SavedRecorder) => a.pairedAt - b.pairedAt);
    validate(list);
    cardDirectory(this.ctx);
    AtomicFile.writeText(this.path, JSON.stringify(list));
  }

  vault(item: SavedRecorder, allow: boolean, prompt: () => void): Pairing {
    const scope = 'recorder-' + item.id;
    return { allow: allow, prompt: prompt,
      read: (): string => item.vaultRef ? DeviceVault.get(scope, item.vaultRef) : '',
      save: (value: string): void => {
        const prior = item.vaultRef;
        const ref = DeviceVault.put(scope, value);
        item.vaultRef = ref;
        try { this.save(item); }
        catch (e) {
          item.vaultRef = prior;
          DeviceVault.release(ref);
          throw e as Error;
        }
        if (prior) DeviceVault.release(prior);
      }
    };
  }

  remove(id: string): void {
    const all = this.all();
    const item = all.find((rec: SavedRecorder): boolean => rec.id === id);
    if (!item) return;
    prunePartials(cardDirectory(this.ctx), id);
    const keep = all.filter((rec: SavedRecorder): boolean => rec.id !== id);
    AtomicFile.writeText(this.path, JSON.stringify(keep));
    if (item.vaultRef) DeviceVault.release(item.vaultRef);
  }
}
