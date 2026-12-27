import { ServiceFailure } from './OfficialWire';

export interface QueuedPlan {
  tier: string;
  tierName?: string;
  startsAt: number;
  endsAt: number;
}

export interface Wallet {
  revision: number;
  trial: number;
  paid: number;
  current: number;
  remaining: number;
  trialExpires: number;
  trialClaimed: boolean;
  hasRecoveryCode: boolean;
  subscription: string;
  subscriptionTotal: number;
  resetsAt: number;
  expiresAt: number;
  queue: QueuedPlan[];
  reminders: string[];
  processorsRevision: string;
  supportId: string;
  features: string[];
}

interface ServerWallet {
  revision: number;
  supportId?: string;
  trialTokensRemaining?: number;
  paidTokensRemaining?: number;
  trialMillicredits?: number;
  paidMillicredits?: number;
  allowanceUnit?: string;
  subscriptionActive?: boolean;
  subscriptionTierName?: string;
  subscriptionTier?: string;
  subscriptionMillicredits?: number;
  subscriptionTokensRemaining?: number;
  subscriptionPeriodTotal?: number;
  subscriptionPeriodResetsAt?: number;
  subscriptionExpiresAt?: number;
  subscriptionQueue?: QueuedPlan[];
  processorsRevision?: string;
  trialExpiresAt?: number;
  trialClaimed?: boolean;
  hasRecoveryCode?: boolean;
  features?: string[];
  reminders?: string[];
}

interface AccountReply extends ServerWallet {
  wallet?: ServerWallet;
}

interface Settlement {
  entitlements?: ServerWallet;
}

interface Completion {
  taoecho_credit_charge?: Settlement;
}

export function blankWallet(): Wallet {
  return { revision: -1, trial: 0, paid: 0, current: 0, remaining: 0, trialExpires: 0,
    trialClaimed: false, hasRecoveryCode: false, subscription: '', subscriptionTotal: 0, resetsAt: 0,
    expiresAt: 0, queue: [], reminders: [], processorsRevision: '', supportId: '', features: [] };
}

export function validAmount(n: number): boolean {
  return Number.isSafeInteger(n) && n >= 0;
}

function strings(values: string[]): boolean {
  return Array.isArray(values) && values.every(s => typeof s === 'string' && s.length < 128);
}

export function validWallet(w: Wallet): boolean {
  return !!w && [w.revision, w.trial, w.paid, w.current, w.remaining, w.trialExpires, w.resetsAt,
    w.subscriptionTotal, w.expiresAt].every(validAmount) &&
    w.trial + w.paid + w.current === w.remaining && typeof w.subscription === 'string' &&
    typeof w.processorsRevision === 'string' && typeof w.hasRecoveryCode === 'boolean' &&
    typeof w.trialClaimed === 'boolean' && (w.supportId === '' || /^TS-[0-9A-Z]{4}-[0-9A-Z]{4}$/.test(w.supportId)) &&
    strings(w.features) && strings(w.reminders) && Array.isArray(w.queue) && w.queue.every(q =>
      typeof q.tier === 'string' && validAmount(q.startsAt) && validAmount(q.endsAt) && q.endsAt >= q.startsAt);
}

function decode(w: ServerWallet, prior: Wallet): Wallet {
  const compact = w.trialTokensRemaining !== undefined;
  if (compact && w.allowanceUnit !== 'millicredit') throw new ServiceFailure('INVALID_REPLY');
  const trial = (compact ? w.trialTokensRemaining : w.trialMillicredits) ?? -1;
  const paid = (compact ? w.paidTokensRemaining : w.paidMillicredits) ?? -1;
  const active = w.subscriptionActive === true;
  const current = active ? w.subscriptionMillicredits ?? w.subscriptionTokensRemaining ?? -1 : 0;
  const support = w.supportId ?? '';
  const next: Wallet = { revision: w.revision, trial: trial, paid: paid, current: current,
    remaining: paid + current + trial, trialExpires: w.trialExpiresAt ?? prior.trialExpires,
    trialClaimed: w.trialClaimed ?? prior.trialClaimed, hasRecoveryCode: w.hasRecoveryCode ?? prior.hasRecoveryCode,
    subscription: active ? w.subscriptionTierName ?? w.subscriptionTier ?? '' : '',
    subscriptionTotal: active ? w.subscriptionPeriodTotal ?? current : 0,
    resetsAt: active ? w.subscriptionPeriodResetsAt ?? 0 : 0, expiresAt: active ? w.subscriptionExpiresAt ?? 0 : 0,
    queue: w.subscriptionQueue ?? [], reminders: w.reminders ?? [],
    processorsRevision: w.processorsRevision ?? prior.processorsRevision,
    supportId: /^TS-[0-9A-Z]{4}-[0-9A-Z]{4}$/.test(support) ? support : prior.supportId,
    features: w.features ?? prior.features };
  if (!validWallet(next)) throw new ServiceFailure('INVALID_REPLY');
  return next;
}

/** 换绑后从新账户开始。普通异步回包不能回退版本，旧回包不能覆盖新余额。 */
export function readWallet(raw: string, previous: Wallet = blankWallet()): Wallet {
  const reply = JSON.parse(raw) as AccountReply;
  const next = decode(reply.wallet ?? reply, previous);
  return next.revision < previous.revision ? previous : next;
}

export function settledWallet(raw: string, prior: Wallet): Wallet | undefined {
  const payload = raw.replace(/^data:\s*/, '').trim();
  if (!payload || payload === '[DONE]') return undefined;
  const item = (JSON.parse(payload) as Completion).taoecho_credit_charge?.entitlements;
  if (!item) return undefined;
  const next = decode(item, prior);
  if (next.supportId && prior.supportId && next.supportId !== prior.supportId) return undefined;
  return next.revision > prior.revision ? next : undefined;
}

export function amount(n: number): string {
  if (!Number.isSafeInteger(n)) return '—';
  const abs = Math.abs(n);
  const fraction = String(abs % 1000).padStart(3, '0').replace(/0+$/, '');
  return (n < 0 ? '−' : '') + String(Math.floor(abs / 1000)) + (fraction ? '.' + fraction : '');
}

export function serviceDate(ms: number, time: boolean = false): string {
  if (!ms || !validAmount(ms)) return '—';
  const d = new Date(ms);
  const day = String(d.getFullYear()) + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' +
    String(d.getDate()).padStart(2, '0');
  return time ? day + ' ' + String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0') : day;
}
