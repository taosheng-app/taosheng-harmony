import { base64, hexDigest, utf8 } from '../official/OfficialCrypto';
import { channelUrl, safeFolder } from './ChannelRules';
import { bytesHex, mac256, Outgoing, PushHttp } from './PushHttp';
import { DocumentJournal } from './DocumentJournal';

function escapePath(path: string): string {
  if (!safeFolder(path)) throw new Error('path');
  return path.split('/').map((p: string): string => encodeURIComponent(p).replace(/!/g, '%21')
    .replace(/'/g, '%27').replace(/\(/g, '%28').replace(/\)/g, '%29').replace(/\*/g, '%2A')).join('/');
}

export function davHeaders(values: Record<string, string>): Record<string, string> {
  return { 'Authorization': 'Basic ' + base64(utf8(values['account'] + ':' + values['password'])) };
}

// Backups can stream a file through the system client instead of buffering it twice.
export function objectRequest(values: Record<string, string>, path: string, method: string,
  data: Uint8Array | undefined, type: string, date: Date, condition: string, fileSha: string = '',
  local: boolean = false): Outgoing {
  const s3 = values['backend'] === 's3';
  const endpoint = (s3 ? values['endpoint'] : values['url']).replace(/\/+$/, '');
  const virtual = s3 && values['style'] === 'virtual';
  const base = virtual ? endpoint.replace('://', '://' + values['bucket'] + '.') : endpoint;
  if (!channelUrl(base, local) || !['GET', 'HEAD', 'PUT', 'MKCOL', 'DELETE'].includes(method)) throw new Error('fields');
  if (method === 'DELETE' && (!condition || condition === '*')) throw new Error('conflict');
  if (s3 && (!/^https?:\/\/[^/]+$/.test(base) || !/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/.test(values['bucket']) ||
    values['bucket'].includes('..'))) throw new Error('fields');
  const bucketProbe = s3 && method === 'HEAD' && path === '';
  const relative = bucketProbe ? (virtual ? '/' : '/' + values['bucket'] + '/') :
    '/' + escapePath(s3 && !virtual ? values['bucket'] + '/' + path : path);
  const url = base + relative + (method === 'MKCOL' ? '/' : '');
  const headers: Record<string, string> = s3 ? {} : davHeaders(values);
  if (type !== '') headers['Content-Type'] = type;
  if (condition === '*') headers['If-None-Match'] = '*';
  else if (condition !== '') {
    if (!/^"[^"\x00-\x1f]{1,180}"$/.test(condition)) throw new Error('conflict');
    headers['If-Match'] = condition;
  }
  if (s3) {
    const stamp = date.toISOString().replace(/[:-]/g, '').substring(0, 15) + 'Z';
    const day = stamp.substring(0, 8);
    const region = values['region'];
    const secure = base.startsWith('https://');
    const host = base.substring(secure ? 8 : 7).toLowerCase().replace(secure ? /:443$/ : /:80$/, '');
    const obs = values['preset'] === 'obs' || /[.]myhuaweicloud[.]com(:[0-9]+)?$/.test(host);
    if ((obs && !secure) || (fileSha && (!/^[a-f0-9]{64}$/.test(fileSha) || !!data || method !== 'PUT'))) {
      throw new Error('fields');
    }
    const hash = obs ? 'UNSIGNED-PAYLOAD' : fileSha || hexDigest(data ?? new Uint8Array(0));
    headers['x-amz-content-sha256'] = hash;
    headers['x-amz-date'] = stamp;
    const canonical = 'host:' + host + '\nx-amz-content-sha256:' + hash + '\nx-amz-date:' + stamp + '\n';
    const names = 'host;x-amz-content-sha256;x-amz-date';
    const text = [method, relative, '', canonical, names, hash].join('\n');
    const scope = day + '/' + region + '/s3/aws4_request';
    const toSign = ['AWS4-HMAC-SHA256', stamp, scope, hexDigest(utf8(text))].join('\n');
    const key = mac256(mac256(mac256(mac256(utf8('AWS4' + values['secret']), day), region), 's3'), 'aws4_request');
    const signature = bytesHex(mac256(key, toSign));
    headers['Authorization'] = 'AWS4-HMAC-SHA256 Credential=' + values['accessId'] + '/' + scope +
      ', SignedHeaders=' + names + ', Signature=' + signature;
  }
  return { url: url, method: method, headers: headers, body: data };
}

export class ObjectStorage {
  private readonly folders: Set<string> = new Set();
  private readonly values: Record<string, string>;
  private readonly journal: DocumentJournal;

  constructor(values: Record<string, string>, journal: DocumentJournal) {
    this.values = values;
    this.journal = journal;
  }

  private async ensure(path: string): Promise<void> {
    const components = path.split('/');
    components.pop();
    let relative = '';
    for (const name of components) {
      relative = relative ? relative + '/' + name : name;
      if (this.folders.has(relative)) continue;
      await PushHttp.send(objectRequest(this.values, relative, 'MKCOL', undefined, '', new Date(), ''), [405], false);
      this.folders.add(relative);
    }
  }

  async write(path: string, bytes: Uint8Array, type: string, verify: boolean = false): Promise<void> {
    const row = this.journal.find(path);
    const hash = hexDigest(bytes);
    if (!verify && row.hash === hash) return;
    const relative = this.values['folder'] + '/' + path;
    if (this.values['backend'] !== 's3') await this.ensure(relative);
    let condition = '*';
    if (row.hash || row.pendingHash || verify) {
      const head = await PushHttp.send(objectRequest(this.values, relative, 'HEAD', undefined, '', new Date(), ''), [404], false);
      if (head.status !== 404) {
        if (head.etag && head.etag === row.etag && !row.pendingHash) {
          if (row.hash === hash) return;
          condition = head.etag;
        } else {
          // 无可以匹配的版本号时，先检查服务器当前内容，禁止覆盖未知版本。
          const current = await PushHttp.send(objectRequest(this.values, relative, 'GET', undefined, '', new Date(), ''),
            [], false, true);
          const existing = hexDigest(current.bytes);
          if (existing === hash) {
            this.journal.finish(row, hash, '', current.etag);
            return;
          }
          if (!row.hash || row.hash !== existing || !current.etag) throw new Error('conflict');
          condition = current.etag;
        }
      }
    }
    row.pendingHash = hash;
    this.journal.track(row);
    const reply = await PushHttp.send(objectRequest(this.values, relative, 'PUT', bytes, type, new Date(), condition), [], false);
    this.journal.finish(row, hash, '', reply.etag);
  }
}
