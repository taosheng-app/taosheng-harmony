import { Modules, Part } from '../modules/Modules';
import { systemDateTime } from '@kit.BasicServicesKit';
import { OfficialAccount } from '../official/OfficialAccount';
import { ServiceFailure } from '../official/OfficialWire';
import { WeChatFailure, nonempty } from './WeChatWire';

interface Permission {
  account: string;
  allowed: boolean;
  validForMs: number;
}

export function elapsed(): number {
  return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
}

export function authorized(a: OfficialAccount): boolean {
  return Modules.has(Part.WeChat) && !!a.wallet.supportId && a.accepted && !a.removed && !a.moved && a.wallet.features.includes('clawBot');
}

export function eligible(a: OfficialAccount, now: number): boolean {
  return authorized(a) && (a.wallet.expiresAt > now || (a.wallet.trial > 0 && a.wallet.trialExpires > now));
}

/** 支持编号只在本机比对，服务授权返回的账户标识另行核对。 */
export class ClawAccess {
  private a: OfficialAccount;
  private version: number;
  readonly supportId: string;
  private leaseEnd: number = 0;
  private account: string;
  private guard: () => void;

  constructor(a: OfficialAccount, account: string, supportId: string, guard: () => void) {
    this.a = a;
    this.version = a.version;
    this.supportId = supportId;
    this.account = account;
    this.guard = guard;
  }

  check(): void {
    this.guard();
    if (this.version !== this.a.version || this.a.wallet.supportId !== this.supportId) throw new WeChatFailure('switch');
    if (!authorized(this.a)) throw new WeChatFailure('blocked');
  }

  async verify(force: boolean = true): Promise<string> {
    this.check();
    const now = elapsed();
    if (!force && this.leaseEnd > now) return this.account;
    let raw: string;
    try {
      raw = await this.a.api.request({ path: '/v1/claw/access', body: '{}' });
    } catch (e) {
      this.check();
      if (e instanceof ServiceFailure && ['NOT_FOUND', 'DEVICE_REMOVED', 'DEVICE_NOT_REGISTERED',
        'CONSENT_REQUIRED', 'WALLET_MOVED'].includes(e.code)) throw new WeChatFailure('blocked');
      throw e as Error;
    }
    this.check();
    const result = JSON.parse(raw) as Permission;
    const id = nonempty(result.account, 512);
    if (this.account && this.account !== id) throw new WeChatFailure('switch');
    if (result.allowed !== true || !Number.isSafeInteger(result.validForMs) ||
      now + Math.min(120000, result.validForMs) <= elapsed()) throw new WeChatFailure('locked');
    this.leaseEnd = now + Math.min(120000, result.validForMs);
    this.account = id;
    return id;
  }
}
