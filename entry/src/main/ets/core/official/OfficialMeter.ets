import { Modules } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { OfficialAccount } from './OfficialAccount';
import { OfficialRequest } from './OfficialSession';
import { DeviceFiles } from './DeviceFiles';
import { ServiceFailure } from './OfficialWire';
import { WorkJournal } from './WorkJournal';
import { purposeGroup } from './ServiceInfo';
import { validAmount } from './Wallet';

interface ChargeParts {
  trial: number;
  creditPack: number;
  subscription: number;
}

interface Receipt {
  requestId: string;
  chargedMillicredits: number;
  sources: ChargeParts;
  entitlements: Object;
}

interface Result {
  taoecho_credit_charge?: Receipt;
}

export interface LedgerRun {
  id: string;
  action: string;
  name?: string;
  stage?: string;
  part?: number;
  total?: number;
}

export interface Permission {
  revision: string;
  version: number;
  owner: string;
  purpose: string;
  explicit: boolean;
  trial: boolean;
}

export function verifyReceipt(raw: string, id: string): boolean {
  let res: Result;
  try { res = JSON.parse(raw) as Result; } catch (_) { throw new ServiceFailure('INVALID_REPLY'); }
  const r = res?.taoecho_credit_charge;
  if (!r) return false;
  const parts = r.sources;
  if (r.requestId !== id || !r.entitlements || !parts || !validAmount(r.chargedMillicredits) ||
    ![parts.trial, parts.subscription, parts.creditPack].every(validAmount) ||
    parts.trial + parts.subscription + parts.creditPack !== r.chargedMillicredits) {
    throw new ServiceFailure('INVALID_RECEIPT');
  }
  return true;
}

/** 用同一个服务账户执行。提交前再次检查授权，旧任务的回包不能写入新账户。 */
export class OfficialMeter {
  private static instance?: OfficialMeter;
  readonly account: OfficialAccount;
  readonly journal: WorkJournal;

  static get(ctx: common.Context): OfficialMeter {
    if (!OfficialMeter.instance) OfficialMeter.instance = new OfficialMeter(ctx.getApplicationContext());
    return OfficialMeter.instance;
  }

  constructor(ctx: common.Context) {
    this.account = OfficialAccount.get(ctx);
    this.journal = new WorkJournal(new DeviceFiles(ctx));
  }

  private validate(p: Permission): void {
    if (!Modules.purpose(purposeGroup(p.purpose))) throw new ServiceFailure('FEATURE_DISABLED');
    this.account.requireAccount();
    if (this.account.paused(p.purpose)) throw new ServiceFailure('CHOICE_PAUSED');
    if (p.version !== this.account.version || p.revision !== this.account.consent ||
      this.account.wallet.supportId !== p.owner || (!p.explicit && !this.account.selected(p.purpose))) {
      throw new ServiceFailure('CONSENT_REQUIRED');
    }
  }

  async authorize(purpose: string, explicit: boolean = false): Promise<Permission> {
    const group = purposeGroup(purpose);
    if (!group) throw new ServiceFailure('INVALID_REQUEST');
    const p: Permission = { revision: this.account.consent, version: this.account.version,
      owner: this.account.wallet.supportId, purpose: purpose, explicit: explicit, trial: false };
    this.validate(p);
    const config = await this.account.api.endpoint();
    if ((config.switches?.[purpose] ?? config.switches?.[group]) !== true) throw new ServiceFailure('FEATURE_DISABLED');
    const policy = await this.account.preview();
    if (policy.revision !== p.revision) throw new ServiceFailure('PROCESSORS_CHANGED');
    p.trial = !policy.trialAllowedPurposes || policy.trialAllowedPurposes.includes(purpose);
    this.validate(p);
    return p;
  }

  async send(permit: Permission, id: string, input: OfficialRequest, check?: () => void): Promise<string> {
    this.validate(permit);
    const headers: Record<string, string> = input.headers ?? {};
    headers['X-TaoEcho-Processors-Revision'] = permit.revision;
    input.headers = headers;
    let charged = false;
    input.beforeSend = (): void => {
      this.validate(permit);
      check?.();
    };
    input.receive = (text: string): void => {
      if (!text.trim().startsWith('{')) return;
      if (verifyReceipt(text, id)) {
        this.account.settle(text, permit.version);
        charged = true;
      }
    };
    const raw = await this.account.api.request(input);
    if (!charged) throw new ServiceFailure('INVALID_RECEIPT');
    return raw;
  }
}
