import { PushSub } from '../PushDaily';

export const CHANNEL_KINDS: string[] = ['PushPlus', 'WeCom', 'ServerChan', 'Feishu', 'DingTalk', 'Telegram',
  'Email', 'Notion', 'Ima', 'MarkdownFolder', 'LocalFolder', 'Webhook'];

export interface ChannelField {
  key: string;
  secret: boolean;
  optional: boolean;
  fallback: string;
}

export interface ChannelPlan {
  sub: PushSub;
  incremental: boolean;
  fullCheckAt: number;
  audio: string;
  audioText: string;
  audioLayout: string;
  wifiOnly: boolean;
  chargingOnly: boolean;
  imports: boolean;
  calls: boolean;
}

export interface PushChannel {
  id: string;
  revision: string;
  audioSince?: number;
  linkedKey?: string;
  kind: string;
  name: string;
  format: string;
  enabled: boolean;
  values: Record<string, string>;
  vaultRef: string;
  saved: string[];
  plan: ChannelPlan;
}

export interface ResolvedChannel {
  channel: PushChannel;
  values: Record<string, string>;
}

export function folderKind(kind: string): boolean {
  return kind === 'LocalFolder' || kind === 'MarkdownFolder';
}

export function supportsRecords(kind: string): boolean {
  return CHANNEL_KINDS.indexOf(kind) >= 5;
}

export function formats(kind: string): string[] {
  if (kind === 'Webhook') return ['Json', 'Markdown', 'Text'];
  if (folderKind(kind) || kind === 'Notion' || kind === 'Ima') return ['Markdown'];
  return ['Markdown', 'Text'];
}

function field(key: string, secret: boolean = false, optional: boolean = false, fallback: string = ''): ChannelField {
  return { key: key, secret: secret, optional: optional, fallback: fallback };
}

export function fields(kind: string, backend: string = ''): ChannelField[] {
  switch (kind) {
    case 'PushPlus': return [field('token', true), field('topic', false, true)];
    case 'WeCom': return [field('webhook', true)];
    case 'ServerChan': return [field('sendKey', true)];
    case 'Feishu':
    case 'DingTalk': return [field('webhook', true), field('signSecret', true, true)];
    case 'Telegram': return [field('token', true), field('chatId'), field('baseUrl', false, true, 'https://api.telegram.org')];
    case 'Email': return [field('host'), field('port', false, false, '465'), field('account'),
      field('password', true), field('to')];
    case 'Notion': return [field('token', true), field('databaseId'), field('dataSourceId', false, true)];
    case 'Ima': return [field('clientId', true), field('apiKey', true), field('folder', false, true)];
    case 'MarkdownFolder':
      if (backend === 'linked') return [field('folder', false, false, 'Resound-Memory')];
      if (backend === 's3') return [field('endpoint'), field('bucket'), field('region', false, false, 'us-east-1'),
        field('accessId', true), field('secret', true), field('folder', false, false, 'Resound-Memory')];
      return [field('url', false, false, 'https://dav.jianguoyun.com/dav/'), field('account'), field('password', true),
        field('folder', false, false, 'Resound-Memory')];
    case 'LocalFolder': return [field('treeUri'), field('folder', false, false, 'Resound-Memory')];
    case 'Webhook': return [field('url', true), field('authorization', true, true), field('headers', true, true),
      field('signSecret', true, true)];
    default: return [];
  }
}

export function defaults(kind: string, backend: string = ''): Record<string, string> {
  const result: Record<string, string> = {};
  if (kind === 'MarkdownFolder') result['backend'] = backend || 'webdav';
  for (const f of fields(kind, backend)) result[f.key] = f.fallback;
  return result;
}

export function safeFolder(input: string): boolean {
  return input.length > 0 && input.length < 256 && input.split('/').every((s: string): boolean =>
    s.trim() !== '' && s !== '.' && s !== '..' && s === s.trim() && !/[\\\x00-\x1F:*?"<>|%#]/.test(s));
}

export function customHeaders(value: string): Record<string, string> {
  const result: Record<string, string> = {};
  if (value.trim() === '') return result;
  const lines = value.split(/\r?\n/);
  if (lines.length > 5) throw new Error('headers');
  const reserved: string[] = ['host', 'content-length', 'content-type', 'connection', 'transfer-encoding', 'te',
    'trailer', 'upgrade', 'expect', 'authorization', 'proxy-authorization', 'proxy-connection', 'accept-encoding',
    'constructor', 'prototype', '__proto__'];
  const used: string[] = [];
  for (const line of lines) {
    const colon = line.indexOf(':');
    const key = line.substring(0, colon).trim();
    const name = key.toLowerCase();
    const content = line.substring(colon + 1).trim();
    if (colon < 1 || !/^[A-Za-z0-9!#$%&'*+.^_`|~-]+$/.test(key) || name.startsWith('x-resound-') ||
      reserved.includes(name) || used.includes(name) || /[^\x20-\x7E]/.test(content)) throw new Error('headers');
    used.push(name);
    result[key] = content;
  }
  return result;
}

function privateHost(host: string): boolean {
  if (host === 'localhost' || host === '[::1]') return true;
  const parts = host.split('.');
  if (parts.length !== 4 || !parts.every((n: string): boolean =>
    /^(0|[1-9]\d{0,2})$/.test(n) && Number(n) < 256)) return false;
  const a = Number(parts[0]);
  const b = Number(parts[1]);
  return a === 10 || a === 127 || (a === 192 && b === 168) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 100 && b >= 64 && b <= 127);
}

export function channelUrl(input: string, local: boolean = false, query: boolean = false): boolean {
  const m = /^(https?):\/\/([A-Za-z0-9.-]+|\[::1\])(?::(\d{1,5}))?([/?][^\s\\#]*)?$/.exec(input);
  if (!m || m[2].includes('..') || m[2].startsWith('.') || /[\x00-\x1f\x7f]/.test(input)) return false;
  if (m[3] && (Number(m[3]) === 0 || Number(m[3]) > 65535)) return false;
  if (input.includes('?') && !query) return false;
  return m[1] === 'https' || (local && privateHost(m[2]));
}

export function databaseId(input: string): string {
  if (typeof input !== 'string') return '';
  const id = input.split('?')[0].replace(/\/+$/, '').split('/').pop() ?? '';
  const match = /([a-fA-F0-9]{32}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12})$/.exec(id);
  return match ? match[1].replace(/-/g, '').toLowerCase() : '';
}

/** 错误只携带稳定字段名。任何凭据、完整地址和服务回包都不进入推送日志。 */
export function checkFields(kind: string, values: Record<string, string>): string {
  if (!CHANNEL_KINDS.includes(kind)) return 'kind';
  const backend = values['backend'] ?? '';
  for (const f of fields(kind, backend)) {
    const v = values[f.key] ?? '';
    if (typeof v !== 'string' || (!f.optional && !v.trim()) || v.length > 2048 ||
      (f.key !== 'headers' && /[\x00-\x1f\x7f]/.test(v))) return f.key;
  }
  const hook = values['webhook'] ?? '';
  if (hook && !channelUrl(hook, false, true)) return 'webhook';
  if (kind === 'WeCom' && !/^https:\/\/qyapi\.weixin\.qq\.com(?::443)?\/cgi-bin\/webhook\/send\?key=[A-Za-z0-9_-]+$/.test(hook)) {
    return 'webhook';
  }
  if (kind === 'Feishu' && !/^https:\/\/open\.(feishu\.cn|larksuite\.com)(?::443)?\/open-apis\/bot\/v2\/hook\/[A-Za-z0-9_-]+$/.test(hook)) {
    return 'webhook';
  }
  if (kind === 'DingTalk' && !/^https:\/\/oapi\.dingtalk\.com(?::443)?\/robot\/send\?access_token=[A-Za-z0-9_-]+$/.test(hook)) {
    return 'webhook';
  }
  if (kind === 'PushPlus' && !/^[A-Za-z0-9_-]+$/.test(values['token'])) return 'token';
  if (kind === 'ServerChan' && !/^[A-Za-z0-9_-]+$/.test(values['sendKey'])) return 'sendKey';
  if (kind === 'Telegram') {
    if (!/^\d+:[A-Za-z0-9_-]+$/.test(values['token'])) return 'token';
    if (!/^(-?\d+|@[A-Za-z0-9_]+)$/.test(values['chatId'])) return 'chatId';
    if (values['baseUrl'] && !channelUrl(values['baseUrl'])) return 'baseUrl';
  }
  if (kind === 'Email') {
    if (!/^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(values['host']) || values['host'].includes('..')) return 'host';
    if (!/^\d{1,5}$/.test(values['port']) || Number(values['port']) < 1 || Number(values['port']) > 65535) return 'port';
    for (const name of ['account', 'to']) {
      if (!/^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/.test(values[name])) return name;
    }
  }
  if (kind === 'Webhook') {
    if (!channelUrl(values['url'], true, true)) return 'url';
    try { customHeaders(values['headers'] ?? ''); } catch (_) { return 'headers'; }
  }
  if (kind === 'Ima' || kind === 'Notion' || kind === 'Webhook') {
    for (const name of ['clientId', 'apiKey', 'token', 'authorization']) {
      if (/[^\x20-\x7e]/.test(values[name] ?? '')) return name;
    }
  }
  if (kind === 'Notion' && !databaseId(values['databaseId'])) return 'databaseId';
  if (kind === 'Notion' && values['dataSourceId'] && !databaseId(values['dataSourceId'])) return 'dataSourceId';
  if (kind === 'LocalFolder' && !/^file:\/\/[^\s\\?#]+$/.test(values['treeUri'])) return 'treeUri';
  if (kind === 'MarkdownFolder') {
    if (!['webdav', 'linked', 's3'].includes(backend)) return 'backend';
    if (backend === 'webdav' && !channelUrl(values['url'])) return 'url';
    if (backend === 's3') {
      if (!channelUrl(values['endpoint']) || !/^https:\/\/[a-zA-Z0-9.-]+(:\d+)?\/?$/.test(values['endpoint'])) return 'endpoint';
      if (!/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/.test(values['bucket']) || values['bucket'].includes('..')) return 'bucket';
      if (!/^[A-Za-z0-9-]+$/.test(values['region'])) return 'region';
    }
  }
  if (folderKind(kind) && !safeFolder(values['folder'])) return 'folder';
  return '';
}
