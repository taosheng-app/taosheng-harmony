import { Modules, Part } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from '../AtomicFile';
import { utf8 } from '../official/OfficialCrypto';
import { objectRequest } from '../push/ObjectStorage';
import { Outgoing } from '../push/PushHttp';
import { ArchiveLedger } from './ArchiveLedger';
import { backupName } from './BackupCatalog';
import { CloudLogin, CloudProfiles, cloudKey } from './CloudProfile';
import { BackupResponse, INDEX_LIMIT, transferBackup } from './BackupTransport';
import { fileHash, MAX_UNPACKED } from './VolumeFiles';

const HISTORY = 'history/';
const INDEX = HISTORY + 'index.jsonl';

export interface RemoteEntry {
  name: string;
  bytes: number;
  at: number;
  remote: boolean;
  sha256?: string;
  base?: string;
}

export function historyRows(text: string): RemoteEntry[] {
  const seen = new Set<string>();
  const rows: RemoteEntry[] = [];
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    const row = JSON.parse(line) as RemoteEntry;
    if (!row || !backupName(row.name) || !Number.isSafeInteger(row.bytes) || row.bytes <= 0 || row.bytes > MAX_UNPACKED ||
      !Number.isSafeInteger(row.at) || row.at <= 0 || (row.sha256 !== undefined && !/^[a-f0-9]{64}$/.test(row.sha256)) ||
      (row.base && !backupName(row.base))) throw new Error('index');
    if (!seen.has(row.name)) rows.push(row);
    seen.add(row.name);
  }
  return rows;
}

/** One immutable destination per operation, including the access identity and path style. */
export class RemoteArchive {
  readonly key: string;
  private readonly values: Record<string, string>;
  private readonly folder: string;
  private readonly indexPath: string;
  private readonly ledger: ArchiveLedger;
  private readonly directory: string;
  private static ready = '';

  constructor(ctx: common.Context, login: CloudLogin) {
    const p = login.profile;
    this.key = cloudKey(p);
    this.directory = ctx.filesDir + '/backups';
    this.indexPath = this.directory + '/history-' + this.key + '.jsonl';
    this.ledger = new ArchiveLedger(this.directory + '/owned-' + this.key + '.json');
    if (p.kind === 's3') {
      const values: Record<string, string> = { 'backend': 's3', 'preset': p.preset, 'endpoint': p.endpoint, 'bucket': p.bucket, 'region': p.region,
        'style': p.pathStyle ? 'path' : 'virtual', 'accessId': p.account, 'secret': login.secret };
      this.values = values;
      this.folder = (p.prefix ? p.prefix + '/' : '') + 'Resound-Backup/';
    } else {
      const values: Record<string, string> = { 'backend': 'webdav', 'url': p.endpoint, 'account': p.account, 'password': login.secret };
      this.values = values;
      this.folder = p.prefix ? '' : 'Resound-Backup/';
    }
  }

  static open(ctx: common.Context): RemoteArchive | undefined {
    if (!Modules.has(Part.BackupCloud)) return undefined;
    try {
      const login = new CloudProfiles(ctx).login();
      return login ? new RemoteArchive(ctx, login) : undefined;
    } catch (_) {
      return undefined;
    }
  }

  private request(path: string, method: string, condition: string = '', body?: Uint8Array, hash: string = ''): Outgoing {
    const type = hash ? 'application/zip' : body ? 'application/x-ndjson; charset=utf-8' : '';
    return objectRequest(this.values, this.folder + path, method, body, type, new Date(), condition, hash, true);
  }

  private async ensure(): Promise<void> {
    if (this.values['backend'] === 's3' || RemoteArchive.ready === this.key) return;
    if (this.folder) {
      const root = objectRequest(this.values, this.folder.slice(0, -1), 'MKCOL', undefined, '', new Date(), '', '', true);
      await transferBackup(root);
    }
    await transferBackup(this.request('history', 'MKCOL'));
    RemoteArchive.ready = this.key;
  }

  private cache(text: string): void {
    if (!fileIo.accessSync(this.directory)) fileIo.mkdirSync(this.directory, true);
    AtomicFile.writeText(this.indexPath, text || '\n');
  }

  entries(): RemoteEntry[] {
    try {
      return historyRows(AtomicFile.readText(this.indexPath));
    } catch (_) {
      return [];
    }
  }

  private async read(): Promise<BackupResponse> {
    const current = await transferBackup(this.request(INDEX, 'GET'));
    // An HTML login page or an unreadable index must never replace the last valid copy.
    if (current.status !== 404 && (!current.text.trim() || current.text.includes('\uFFFD'))) throw new Error('index');
    return current;
  }

  async refresh(): Promise<number> {
    const result = await this.read();
    const rows = historyRows(result.text);
    this.cache(result.text);
    return rows.length;
  }

  async verify(): Promise<void> {
    // A missing history file alone cannot prove that the bucket exists or access is granted.
    const s3 = this.values['backend'] === 's3';
    const probe = s3 ? objectRequest(this.values, '', 'HEAD', undefined, '', new Date(), '', '', true) :
      this.request(INDEX, 'GET');
    if (!s3) {
      probe.url = this.values['url'].replace(/\/+$/, '') + '/';
      probe.method = 'PROPFIND';
      probe.headers['Depth'] = '0';
    }
    const result = await transferBackup(probe);
    if (result.status === 404) throw new Error('missing');
  }

  /** Use the server's current index, not another device's stale local list. */
  async record(row: RemoteEntry): Promise<boolean> {
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        const current = await this.read();
        const rows = historyRows(current.text);
        const prior = rows.find((it: RemoteEntry): boolean => it.name === row.name);
        if (prior) {
          if (!prior.sha256 || prior.sha256 !== row.sha256) return false;
          this.cache(current.text);
          return true;
        }
        const text = current.text.trimEnd() + (current.text ? '\n' : '') + JSON.stringify(row) + '\n';
        const bytes = utf8(text);
        if (bytes.length > INDEX_LIMIT) return false;
        const condition = current.status === 404 ? '*' : current.etag;
        await transferBackup(this.request(INDEX, 'PUT', condition, bytes));
        this.cache(text);
        return true;
      } catch (e) {
        if ((e as Error).message !== 'conflict') return false;
      }
    }
    return false;
  }

  private async trim(keep: number): Promise<void> {
    if (!this.ledger.expired(keep).length) return;
    const current = await this.read();
    if (!/^"[^"\x00-\x1f]{1,180}"$/.test(current.etag)) return;
    const rows = historyRows(current.text);
    const expired = this.ledger.expired(keep, rows).filter(row => /^"[^"\x00-\x1f]{1,180}"$/.test(row.version));
    if (!expired.length) return;
    const names = expired.map(row => row.name);
    const kept = rows.filter(row => !names.includes(row.name));
    if (!kept.length) return;
    const text = kept.map((row: RemoteEntry): string => JSON.stringify(row)).join('\n') + '\n';
    await transferBackup(this.request(INDEX, 'PUT', current.etag, utf8(text)));
    this.cache(text);
    for (const row of expired) {
      // Never remove a replaced object. Servers without strong version tags retain old files.
      try {
        await transferBackup(this.request(HISTORY + row.name, 'DELETE', row.version));
      } catch (_) {}
    }
    this.ledger.forget(names);
  }

  async upload(name: string, path: string, base: string, keep: number = 0): Promise<number> {
    if (!backupName(name) || (base && !backupName(base))) throw new Error('fields');
    await this.ensure();
    const digest = fileHash(path);
    const response = await transferBackup(this.request(HISTORY + name, 'PUT', '*', undefined, digest), path);
    const row: RemoteEntry = { name: name, bytes: fileIo.statSync(path).size, at: Date.now(), remote: true, sha256: digest };
    if (base) row.base = base;
    if (!await this.record(row)) throw new Error('index_upload');
    try {
      this.ledger.add(name, digest, response.etag || '', base);
      await this.trim(keep);
    } catch (_) {
      // Retention is secondary. Both archive and history already succeeded.
    }
    return response.status;
  }

  async download(name: string, destination: string): Promise<void> {
    if (!backupName(name)) throw new Error('fields');
    const entry = this.entries().find((row: RemoteEntry): boolean => row.name === name);
    if (!entry) throw new Error('missing');
    await transferBackup(this.request(HISTORY + name, 'GET'), '', destination);
    if (fileIo.statSync(destination).size !== entry.bytes || (entry.sha256 && fileHash(destination) !== entry.sha256)) {
      throw new Error('integrity');
    }
  }
}
