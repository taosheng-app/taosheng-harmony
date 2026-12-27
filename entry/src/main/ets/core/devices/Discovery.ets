export const BEAN: string = 'd3200';
export const SONI: string = 'sonicloud';
export const TAG: string = 'dayotag';
export const BEAN_SERVICE: string = '020cf5da-0000-1000-8000-00805f9b34fb';
export const SONI_SERVICE: string = '0000ae20-0000-1000-8000-00805f9b34fb';
export const TAG_SERVICE: string = '12345678-1234-5678-1234-56789abcdef0';

export function recorderLabel(kind: string): string {
  if (kind === SONI) return 'SoniCloud';
  if (kind === TAG) return 'DayoTag';
  if (kind === BEAN) return 'D3200';
  return '';
}

export interface Advertisement {
  handle: string;
  name: string;
  services: string[];
  vendors: Map<number, Uint8Array>;
  ready: boolean;
  rssi: number;
}

export interface RecorderPeer {
  kind: string;
  handle: string;
  identity: string;
  name: string;
  ready: boolean;
  rssi: number;
}

export interface SavedRecorder {
  serial?: string;
  vaultRef?: string;
  id: string;
  kind: string;
  handle: string;
  identity: string;
  name: string;
  pairedAt: number;
  lastSync: number;
  auto: boolean;
  autoSource?: string;
  autoTarget?: string;
  held?: boolean;
}

/** 安克 / 飞书录音豆。与安卓 D3200 驱动一致，只接受唯一的厂商字段。 */
function beanIdentity(fields: Map<number, Uint8Array>): string {
  if (fields.size !== 1) return '';
  let address = '';
  fields.forEach((payload: Uint8Array, company: number) => {
    if (payload.length < 4 || company < 0 || company > 65535) return;
    const bytes = [company & 255, (company >> 8) & 255, payload[0], payload[1], payload[2], payload[3]];
    if (bytes.every((v: number): boolean => v === 0) || bytes.every((v: number): boolean => v === 255)) return;
    address = bytes.map((v: number): string => v.toString(16).padStart(2, '0')).join(':').toUpperCase();
  });
  return address;
}

export function recognize(ad: Advertisement): RecorderPeer | undefined {
  if (!ad.handle || ad.handle.length > 128) return undefined;
  const service = ad.services.map((s: string): string => s.toLowerCase());
  const name = ad.name.replace(/[\u0000-\u001f]/g, '').trim().slice(0, 64);
  const peer: RecorderPeer = { kind: '', handle: ad.handle, identity: '', name: name,
    ready: ad.ready, rssi: ad.rssi };
  if (service.includes(BEAN_SERVICE)) {
    peer.kind = BEAN;
    peer.identity = beanIdentity(ad.vendors);
    if (!peer.name) peer.name = 'D3200';
  } else if (service.includes(SONI_SERVICE)) {
    peer.kind = SONI;
    if (!/QS668|sonicloud/i.test(name)) peer.name = ('SoniCloud ' + name).trim();
  } else if (service.includes(TAG_SERVICE) && /^Micband(-[0-9A-Fa-f]{4})?$/.test(name)) {
    peer.kind = TAG;
    peer.name = ('DayoTag ' + name.slice(8).toUpperCase()).trim();
  } else return undefined;
  return peer;
}

/** 蓝牙扫描响应可能后到。只在一次有时限的扫描中合并同一设备的两个广播。 */
export class Discovery {
  private records: Map<string, Advertisement> = new Map();
  private latest: Map<string, RecorderPeer> = new Map();

  update(ad: Advertisement): RecorderPeer | undefined {
    const old = this.records.get(ad.handle);
    if (old) {
      if (!ad.name) ad.name = old.name;
      if (!ad.services.length) ad.services = old.services;
      if (!ad.vendors.size) ad.vendors = old.vendors;
    }
    if (this.records.size >= 256 && !old) {
      this.records.delete(Array.from(this.records.keys())[0]);
    }
    this.records.set(ad.handle, ad);
    const peer = recognize(ad);
    if (!peer) {
      this.latest.delete(ad.handle);
      return undefined;
    }
    this.latest.set(peer.handle, peer);
    return peer;
  }

  list(): RecorderPeer[] {
    const visible = new Map<string, RecorderPeer>();
    this.latest.forEach((peer: RecorderPeer) => {
      if (peer.ready) visible.set(peer.kind + '/' + (peer.identity || peer.handle), peer);
    });
    return Array.from(visible.values()).sort((a: RecorderPeer, b: RecorderPeer): number => b.rssi - a.rssi);
  }
}

export function sameRecorder(saved: SavedRecorder, peer: RecorderPeer): boolean {
  if (saved.kind !== peer.kind) return false;
  if (saved.identity && peer.identity) return saved.identity === peer.identity;
  return saved.handle === peer.handle;
}

/** 只在连接时解析临时地址，配对、同步和续传始终索引本机分配的 id。 */
export class RouteLookup {
  private saved: SavedRecorder;
  private conflict: boolean = false;
  private unavailable: boolean = false;
  constructor(saved: SavedRecorder) { this.saved = saved; }

  match(peer: RecorderPeer): boolean {
    if (this.saved.kind !== peer.kind) return false;
    if (!sameRecorder(this.saved, peer)) {
      if (this.saved.handle === peer.handle) this.conflict = true;
      return false;
    }
    if (!peer.ready) this.unavailable = true;
    if (this.conflict && !peer.identity && peer.handle === this.saved.handle) return false;
    return peer.ready;
  }

  fallback(): string {
    if (this.conflict) throw new Error('card_identity');
    if (this.unavailable) throw new Error('card_disconnected');
    return this.saved.handle;
  }
}
