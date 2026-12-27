import { common } from '@kit.AbilityKit';
import { DeviceFiles } from '../official/DeviceFiles';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { ResolvedChannel } from './ChannelRules';

export interface DocumentState {
  key: string;
  hash: string;
  etag: string;
  remoteId: string;
  touched: number;
  pendingId: string;
  pendingHash: string;
  pendingCount: number;
  parts: string[];
}

interface Journal {
  version: number;
  records: DocumentState[];
}

export function targetKey(input: ResolvedChannel): string {
  const v = input.values;
  const names = ['url', 'account', 'treeUri', 'endpoint', 'bucket', 'folder', 'databaseId', 'dataSourceId', 'clientId'];
  const values = names.map((k: string): string => v[k] ?? '');
  return hexDigest(utf8(input.channel.kind + '\n' + JSON.stringify(values)));
}

/** 只记录同步过的目标、远端标识和内容指纹。不依赖原文缓存判断文件归属。 */
export class DocumentJournal {
  private readonly files: DeviceFiles;
  private readonly prefix: string;
  private name: string = '';
  private readonly target: string;
  private rows: DocumentState[] = [];

  constructor(ctx: common.Context, input: ResolvedChannel) {
    this.files = new DeviceFiles(ctx);
    this.prefix = 'sync-' + input.channel.id;
    this.target = targetKey(input);
  }

  // 录音按日、其余文档按月分开，单次写入不随全部历史的长度增长。
  private load(path: string): void {
    const date = path.match(/(?:^|[\/])(\d{4}-\d{2}-\d{2})/);
    const bucket = date ? '-' + date[1].replace(/-/g, '').slice(0, path.startsWith('录音/') ? 8 : 6) : '';
    const name = this.prefix + bucket;
    if (name === this.name) return;
    this.name = '';
    this.rows = [];
    const raw = this.files.read(name);
    if (!raw) {
      this.name = name;
      return;
    }
    const doc = JSON.parse(raw) as Journal;
    if (doc.version !== 1 || !Array.isArray(doc.records) ||
      !doc.records.every(row => typeof row.key === 'string' && typeof row.hash === 'string' &&
        typeof row.etag === 'string' && typeof row.remoteId === 'string' && typeof row.pendingId === 'string' &&
        typeof row.pendingHash === 'string' && Number.isInteger(row.pendingCount) && Number.isSafeInteger(row.touched) &&
        Array.isArray(row.parts))) throw new Error('channel_state');
    this.rows = doc.records;
    this.name = name;
  }

  find(path: string): DocumentState {
    this.load(path);
    const key = hexDigest(utf8(this.target + '\n' + path));
    const item = this.rows.find(row => row.key === key);
    if (item) return item;
    return { key: key, hash: '', etag: '', remoteId: '', touched: 0, pendingId: '', pendingHash: '',
      pendingCount: 0, parts: [] };
  }

  track(state: DocumentState): void {
    state.touched = Date.now();
    const at = this.rows.findIndex(row => row.key === state.key);
    if (at >= 0) this.rows[at] = state;
    else this.rows.push(state);
    const next: Journal = { version: 1, records: this.rows };
    this.files.write(this.name, JSON.stringify(next));
  }

  finish(state: DocumentState, hash: string, remoteId: string = '', etag: string = ''): void {
    state.hash = hash;
    state.remoteId = remoteId;
    state.etag = etag;
    state.pendingId = '';
    state.pendingHash = '';
    state.pendingCount = 0;
    this.track(state);
  }
}
