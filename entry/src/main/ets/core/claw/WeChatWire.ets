import { hexDigest, utf8 } from '../official/OfficialCrypto';

export interface Login {
  host: string;
  token: string;
  owner: string;
}

export interface Incoming {
  id: string;
  text: string;
  context: string;
  time: number;
}

export interface Batch {
  cursor: string;
  messages: Incoming[];
}

interface TextPart {
  text?: string;
}

interface MessagePart {
  type?: number;
  text_item?: TextPart;
}

export interface Message {
  message_id?: string | number;
  from_user_id?: string;
  group_id?: string;
  message_type?: number;
  create_time_ms?: number;
  context_token?: string;
  item_list?: MessagePart[];
}

export interface WeChatResponse {
  errcode?: number;
  ret?: number;
  status?: string;
  qrcode_img_content?: string;
  qrcode?: string;
  redirect_host?: string;
  baseurl?: string;
  bot_token?: string;
  ilink_user_id?: string;
  msgs?: Message[];
  get_updates_buf?: string;
  upload_full_url?: string;
  upload_param?: string;
  message_id?: string | number;
}

export class WeChatFailure extends Error {
  reason: string;
  constructor(reason: string) {
    super(reason);
    this.reason = reason;
  }
}

export function nonempty(value: string | undefined, limit: number = 8192): string {
  if (typeof value !== 'string' || !value.trim() || value.length > limit || /[\u0000-\u001f\u007f]/.test(value)) {
    throw new WeChatFailure('invalid');
  }
  return value;
}

export function trustedHost(name: string): string {
  if (typeof name !== 'string' || name.length > 253 ||
    !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+weixin\.qq\.com$/i.test(name)) {
    throw new WeChatFailure('host');
  }
  return name.toLowerCase();
}

export function urlHost(url: string): string {
  if (typeof url !== 'string' || /[\s\\#\u0000-\u001f]/.test(url)) throw new WeChatFailure('host');
  const match = /^https:\/\/([A-Za-z0-9.-]+)(?::443)?(?:\/|$)/.exec(url);
  if (!match) throw new WeChatFailure('host');
  return trustedHost(match[1]);
}

export function qrAddress(qr: string): string {
  if (urlHost(qr) !== 'liteapp.weixin.qq.com' || qr.length > 512) throw new WeChatFailure('host');
  return qr;
}

export function loginFor(data: WeChatResponse, server: string): Login {
  return { host: data.baseurl ? urlHost(data.baseurl) : trustedHost(server),
    token: nonempty(data.bot_token, 4096), owner: nonempty(data.ilink_user_id, 512) };
}

export function uploadAddress(data: WeChatResponse, key: string): string {
  if (data.upload_full_url) {
    urlHost(nonempty(data.upload_full_url));
    return data.upload_full_url;
  }
  return 'https://novac2c.cdn.weixin.qq.com/c2c/upload?encrypted_query_param=' +
    encodeURIComponent(nonempty(data.upload_param)) + '&filekey=' + encodeURIComponent(key);
}

export function parseResponse(status: number, raw: string): WeChatResponse {
  if (status === 401) throw new WeChatFailure('expired');
  if (status < 200 || status >= 300) throw new WeChatFailure('network');
  const response = JSON.parse(raw) as WeChatResponse;
  if (!response || typeof response !== 'object' || Array.isArray(response)) throw new WeChatFailure('invalid');
  if (response.ret === -14 || response.errcode === -14) throw new WeChatFailure('expired');
  if ((response.ret !== undefined && response.ret !== 0) ||
    (response.errcode !== undefined && response.errcode !== 0)) throw new WeChatFailure('network');
  return response;
}

/** 只接受已配对人的单条私聊文本，回复地址永远由登录结果决定。 */
export function receive(m: Message, owner: string, since: number, now: number): Incoming | undefined {
  if (!m || !owner.trim() || m.from_user_id !== owner || m.message_type !== 1 ||
    (m.group_id !== undefined && m.group_id !== '') || !Number.isSafeInteger(since) ||
    !Number.isSafeInteger(now) || !Array.isArray(m.item_list) || m.item_list.length !== 1) return undefined;
  const time = m.create_time_ms ?? 0;
  const token = m.context_token;
  if (!Number.isSafeInteger(time) || time < since || time < now - 86400000 || time > now + 30000 ||
    typeof token !== 'string' || !token.trim() || token.length > 8192) return undefined;
  const part = m.item_list[0];
  if (!part || (part.type !== undefined && part.type !== 1) || typeof part.text_item?.text !== 'string') return undefined;
  const text = part.text_item.text.trim();
  if (!text) return undefined;
  const value = m.message_id;
  const id = (typeof value === 'string' || (typeof value === 'number' && Number.isSafeInteger(value)))
    ? String(value).trim() : '';
  const key = id && id !== '0' ? 'm:' + id : 't:' + time + ':' + text;
  return { id: hexDigest(utf8(key)), text: text, context: token, time: time };
}

export function readMessages(data: WeChatResponse, owner: string, cursor: string, since: number, now: number): Batch {
  const messages: Incoming[] = [];
  if (data.msgs !== undefined && !Array.isArray(data.msgs)) throw new WeChatFailure('invalid');
  for (const item of data.msgs ?? []) {
    const incoming = receive(item, owner, since, now);
    if (incoming) messages.push(incoming);
  }
  const next = data.get_updates_buf;
  return { cursor: next ? nonempty(next) : cursor, messages: messages };
}
