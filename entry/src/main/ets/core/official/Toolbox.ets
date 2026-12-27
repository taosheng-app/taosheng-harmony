import { deviceInfo } from '@kit.BasicServicesKit';
import { DeviceFiles } from './DeviceFiles';
import { unbase64 } from './OfficialCrypto';
import { OfficialSession } from './OfficialSession';
import { ServiceFailure } from './OfficialWire';
import { Checkout, StoreView } from './Checkout';
import { validAmount } from './Wallet';

interface CodeReply {
  mime: string;
  imageBase64: string;
}

interface BindReply extends CodeReply, PendingBinding {
  checkCode: string;
}

export interface Binding {
  status: string;
  maskedOpenid?: string;
  deviceCount?: number;
  giftCredits?: number;
  grantedCredits?: number;
}

export interface PendingBinding {
  bindId: string;
  expiresAt: number;
}

export interface MiniCode {
  uri: string;
  check: string;
  expiresAt: number;
  store: boolean;
}

export function blankCode(): MiniCode {
  return { uri: '', check: '', expiresAt: 0, store: false };
}

function validTicket(data: PendingBinding): boolean {
  return /^[a-zA-Z0-9_-]{30}$/.test(data.bindId) && validAmount(data.expiresAt) && data.expiresAt > 0;
}

function imageUri(r: CodeReply): string {
  const text = r.imageBase64;
  const png = r.mime === 'image/png';
  if ((!png && r.mime !== 'image/jpeg') || typeof text !== 'string' || text.length > 1398104 ||
    !/^[A-Za-z0-9+/]+={0,2}$/.test(text)) throw new ServiceFailure('INVALID_REPLY');
  const data = unbase64(text);
  if (data.length < 8 || data.length > 1024 * 1024 ||
    (png ? data[0] !== 137 || data[1] !== 80 || data[2] !== 78 || data[3] !== 71 :
    data[0] !== 255 || data[1] !== 216 || data[2] !== 255)) throw new ServiceFailure('INVALID_REPLY');
  return 'data:' + r.mime + ';base64,' + text;
}

/** 图片和核对数字仅在当前页面存活，跨进程只保存轮询所需的标识。 */
export class Toolbox {
  private readonly api: OfficialSession;
  private readonly files: DeviceFiles;
  private readonly checkout: Checkout;

  constructor(api: OfficialSession, files: DeviceFiles, checkout: Checkout) {
    this.api = api;
    this.files = files;
    this.checkout = checkout;
  }

  pending(): PendingBinding | undefined {
    const raw = this.files.read('pending-bind');
    if (!raw) return undefined;
    const saved = JSON.parse(raw) as PendingBinding;
    if (!saved.bindId) return undefined;
    if (!validTicket(saved)) throw new ServiceFailure('LOCAL_STATE_INVALID');
    return saved;
  }

  clear(): void {
    this.files.write('pending-bind', '{}');
  }

  async status(ticket?: PendingBinding): Promise<Binding> {
    if (ticket && !validTicket(ticket)) throw new ServiceFailure('INVALID_REQUEST');
    const path = '/v1/bind/status' + (ticket ? '?bindId=' + ticket.bindId : '');
    const b = JSON.parse(await this.api.request({ path: path })) as Binding;
    if (!b || !['pending', 'bound', 'expired', 'cancelled'].includes(b.status) ||
      (b.maskedOpenid !== undefined && typeof b.maskedOpenid !== 'string') ||
      (b.deviceCount !== undefined && !validAmount(b.deviceCount)) ||
      !validAmount(b.giftCredits ?? 0) || !validAmount(b.grantedCredits ?? 0)) throw new ServiceFailure('INVALID_REPLY');
    return b;
  }

  async open(view: StoreView, buy: boolean, removed: boolean, replace: boolean = false): Promise<MiniCode> {
    if (buy) this.checkout.external(view, 'miniProgram');
    if (!view.bind && !removed) throw new ServiceFailure('FEATURE_DISABLED');
    const old = this.pending();
    if (old && !replace) return { uri: '', check: '', expiresAt: old.expiresAt, store: false };
    if (!removed && (await this.status()).maskedOpenid) {
      if (!buy) throw new ServiceFailure('ALREADY_BOUND');
      const r = await this.api.request({ path: '/v1/store/code', body: '{}' });
      return { uri: imageUri(JSON.parse(r) as CodeReply), check: '', expiresAt: 0, store: true };
    }
    const model = deviceInfo.productModel.replace(/[\x00-\x1f\x7f]/g, '').trim().slice(0, 60) || 'HarmonyOS';
    const payload: Record<string, string> = { 'deviceName': model };
    if (buy) payload['intent'] = 'buy';
    const r = await this.api.request({ path: '/v1/bind/start', body: JSON.stringify(payload) });
    const next = JSON.parse(r) as BindReply;
    if (!next || !validTicket(next) || typeof next.checkCode !== 'string' || !/^\d{4}$/.test(next.checkCode)) {
      throw new ServiceFailure('INVALID_REPLY');
    }
    const uri = imageUri(next);
    const saved: PendingBinding = { bindId: next.bindId, expiresAt: next.expiresAt };
    this.files.write('pending-bind', JSON.stringify(saved));
    return { uri: uri, check: next.checkCode, expiresAt: next.expiresAt, store: false };
  }
}
