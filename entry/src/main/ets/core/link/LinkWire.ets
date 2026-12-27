import { asText } from '../official/OfficialCrypto';
import { validJob, validLink, validPack } from './LinkRules';

export interface LinkTicket {
  access: string;
  ticket: string;
  expiresAt: number;
  memberUntil: number;
  maxLinks: number;
  relay: string;
  public: string;
}

export interface RemoteLink {
  id: string;
  name: string;
  createdAt: number;
  pairedAt: number;
  lastReadAt: number;
  wantAt: number;
}

interface LinkList {
  links: RemoteLink[];
}

export interface LinkMessage {
  job: string;
  link: string;
  kind: string;
  pack: string;
  offset: number;
  name: string;
}

export type LinkReceiver = (type: string, data: LinkMessage) => void;

export class LinkFailure extends Error {
  readonly status: number;
  constructor(status: number) {
    super('link_http');
    this.status = status;
  }
}

function instant(at: number): number {
  return Number.isSafeInteger(at) && at > 0 ? at : 0;
}

export function displayName(name: string): string {
  return typeof name === 'string' ? name.replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, '').trim().slice(0, 80) : '';
}

export function linkList(text: string): RemoteLink[] {
  const list = JSON.parse(text) as LinkList;
  if (!list || !Array.isArray(list.links) || list.links.length > 100) throw new Error('link_invalid');
  const result: RemoteLink[] = [];
  for (const r of list.links) {
    if (!r || !validLink(r.id) || result.some((other: RemoteLink): boolean => r.id === other.id)) {
      throw new Error('link_invalid');
    }
    result.push({ id: r.id, name: displayName(r.name), createdAt: instant(r.createdAt),
      pairedAt: instant(r.pairedAt), lastReadAt: instant(r.lastReadAt), wantAt: instant(r.wantAt) });
  }
  return result;
}

function endpoint(url: string): string {
  const path = typeof url === 'string' ? url.replace(/\/+$/, '') : '';
  if (!/^https:\/\/[A-Za-z0-9][a-zA-Z0-9.-]*(?::[1-9]\d{0,4})?(?:\/[a-zA-Z0-9_-]+)*$/.test(path) ||
    path.includes('..') || path.length > 512) throw new Error('link_invalid');
  return path;
}

export function readTicket(text: string): LinkTicket {
  const t = JSON.parse(text) as LinkTicket;
  if (!t || !['member', 'expired', 'none'].includes(t.access) || !Number.isInteger(t.maxLinks) ||
    t.maxLinks < 1 || t.maxLinks > 100) throw new Error('link_invalid');
  const accepted = t.access === 'member';
  if (accepted && (typeof t.ticket !== 'string' || !/^[A-Za-z0-9._-]{1,4096}$/.test(t.ticket) ||
    t.ticket === 'null' || !instant(t.expiresAt) || !instant(t.memberUntil))) throw new Error('link_invalid');
  return { access: t.access, ticket: accepted ? t.ticket : '',
    expiresAt: accepted ? Math.min(t.expiresAt, t.memberUntil) : 0, memberUntil: instant(t.memberUntil),
    maxLinks: t.maxLinks, relay: accepted ? endpoint(t.relay) : '', public: accepted ? endpoint(t.public) : '' };
}

/** 先按字节切行，不把一次网络回调当成一个完整 UTF-8 字符或事件。 */
export class LinkEvents {
  private readonly receive: LinkReceiver;
  private readonly line: Uint8Array = new Uint8Array(16384);
  private length: number = 0;
  private size: number = 0;
  private type: string = '';
  private data: string = '';

  constructor(receive: LinkReceiver) {
    this.receive = receive;
  }

  push(data: Uint8Array): void {
    for (const byte of data) {
      if (byte === 10) {
        const end = this.length > 0 && this.line[this.length - 1] === 13 ? this.length - 1 : this.length;
        const text = end ? asText(this.line.slice(0, end)) : '';
        this.size += this.length;
        this.length = 0;
        if (this.size > 32768) throw new Error('link_invalid');
        if (!text) {
          if (this.type && this.data) this.dispatch();
          this.type = '';
          this.data = '';
          this.size = 0;
        } else if (text.startsWith('event:')) this.type = text.slice(6).trim();
        else if (text.startsWith('data:')) this.data += text.slice(5).trimStart() + '\n';
      } else {
        if (this.length >= this.line.length) throw new Error('link_invalid');
        this.line[this.length++] = byte;
      }
    }
  }

  private dispatch(): void {
    if (!['paired', 'job', 'cancel'].includes(this.type)) return;
    const msg = JSON.parse(this.data) as LinkMessage;
    if (!msg) throw new Error('link_invalid');
    if (this.type === 'paired') {
      if (!validLink(msg.link)) throw new Error('link_invalid');
      msg.name = displayName(msg.name);
    } else {
      if (!validJob(msg.job)) throw new Error('link_invalid');
      if (this.type === 'job') {
        if (!validLink(msg.link) || !['updates', 'pack'].includes(msg.kind) ||
          !Number.isSafeInteger(msg.offset) || msg.offset < 0 || msg.offset >= 32 * 1024 * 1024 ||
          (msg.kind === 'pack' ? !validPack(msg.pack) : msg.offset !== 0)) throw new Error('link_invalid');
        if (msg.kind === 'updates') msg.pack = '';
      }
    }
    this.receive(this.type, msg);
  }
}
