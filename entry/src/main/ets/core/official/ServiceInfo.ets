import { ServiceFailure, ServiceNotice } from './OfficialWire';
import { Wallet, validAmount } from './Wallet';

export interface Processor {
  role: string;
  country: string;
  name?: string;
  privacyUrl?: string;
}

export interface Disclosure {
  revision: string;
  processors: Processor[];
  trainingUse: string;
  trialAllowedPurposes?: string[];
}

export interface TrialInfo {
  available: boolean;
  credits: number;
}

export function disclosure(raw: string): Disclosure {
  const parsed = JSON.parse(raw) as Disclosure;
  if (!parsed || typeof parsed.revision !== 'string' || !parsed.revision || parsed.revision.length > 256 ||
    typeof parsed.trainingUse !== 'string' || !Array.isArray(parsed.processors) ||
    !parsed.processors.length || !parsed.processors.every(row => !!row && typeof row.role === 'string' &&
      typeof row.country === 'string') || (parsed.trialAllowedPurposes !== undefined &&
      (!Array.isArray(parsed.trialAllowedPurposes) || !parsed.trialAllowedPurposes.every(v => typeof v === 'string')))) {
    throw new ServiceFailure('INVALID_REPLY');
  }
  return parsed;
}

export function trialInfo(raw: string): TrialInfo {
  const parsed = JSON.parse(raw) as TrialInfo;
  if (!parsed || typeof parsed.available !== 'boolean' || !validAmount(parsed.credits)) {
    throw new ServiceFailure('INVALID_REPLY');
  }
  return { available: parsed.available && parsed.credits > 0, credits: parsed.credits };
}

export function notices(values: ServiceNotice[], now: number, wallet: Wallet,
  history: boolean, dismissed: string[]): ServiceNotice[] {
  const rows: ServiceNotice[] = [];
  const seen = new Set<string>();
  for (const n of values) {
    if (!n || typeof n.id !== 'string' || n.id === '' || seen.has(n.id) || typeof n.text !== 'string' ||
      (n.title && typeof n.title !== 'string') || (n.endsAt && n.endsAt <= now)) continue;
    if (!history && (dismissed.includes(n.id) || (n.effectiveAt && n.effectiveAt > now))) continue;
    if (n.audience === 'paid' && wallet.paid <= 0 && !wallet.hasRecoveryCode) continue;
    if (n.audience === 'trial' && (!wallet.trialClaimed || wallet.paid > 0 || wallet.hasRecoveryCode)) continue;
    if (n.audience && !['all', 'paid', 'trial'].includes(n.audience)) continue;
    seen.add(n.id);
    rows.push(n);
  }
  return rows.sort((a: ServiceNotice, b: ServiceNotice): number => (b.effectiveAt ?? 0) - (a.effectiveAt ?? 0));
}

export function purposeGroup(purpose: string): string {
  if (purpose === 'ask' || purpose === 'asr') return purpose;
  return ['digest', 'review', 'skill', 'draft', 'topic', 'todo', 'things'].includes(purpose) ? 'digest' : '';
}
