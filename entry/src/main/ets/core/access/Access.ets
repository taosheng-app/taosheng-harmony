import { Modules } from '../modules/Modules';
// Stable action identifiers. Do not use page names, payment product IDs or wallet balances here.
export enum Feature {
  Record = 'record',
  Transcribe = 'transcribe',
  Accelerate = 'accelerate',
  History = 'history',
  Export = 'export',
  Restore = 'restore',
  Backup = 'backup',
  Voiceprint = 'voiceprint',
  Environment = 'environment',
  Sleep = 'sleep',
  Skills = 'skills',
  CustomModel = 'custom_model',
  AutoPush = 'auto_push',
  Recorder = 'recorder',
  CloudSchedule = 'cloud_schedule'
}

export enum GrantKind {
  Lifetime = 'lifetime',
  Single = 'single',
  Trial = 'trial',
  Subscription = 'subscription',
  Gift = 'gift'
}

// Only the verifier may produce these grants. Never deserialize from settings or a data backup.
export interface VerifiedGrant {
  kind: GrantKind;
  features: Feature[];
  expiresAt: number; // UTC ms, 0 for a permanent grant
}

export interface VerifiedRights {
  subject: string;
  grants: VerifiedGrant[];
}

// The adapter binds proof to the application, environment and account. An authoritative
// empty response clears revoked rights. Transport/verification errors must reject instead.
export interface RightsSource {
  offline(subject: string): Promise<VerifiedRights>;
  restore(subject: string): Promise<VerifiedRights>;
}

function grantsFeature(grant: VerifiedGrant, feature: Feature, now: number): boolean {
  if (!Number.isSafeInteger(grant.expiresAt) || grant.expiresAt < 0 ||
    (grant.expiresAt !== 0 && grant.expiresAt <= now)) return false;
  switch (grant.kind) {
    case GrantKind.Lifetime:
      return grant.expiresAt === 0;
    case GrantKind.Single:
      return grant.expiresAt === 0 && grant.features.length === 1 && grant.features[0] === feature;
    case GrantKind.Trial:
    case GrantKind.Subscription:
      return grant.expiresAt > 0 && grant.features.includes(feature);
    case GrantKind.Gift:
      return grant.features.includes(feature);
    default:
      return false;
  }
}

export class AccessPolicy {
  private readonly restricted: Feature[];
  private subject: string = '';
  private grants: VerifiedGrant[] = [];
  private revision: number = 0;

  constructor(restricted: Feature[]) {
    // The free baseline stays available even with an incorrect product configuration.
    const optional: Feature[] = [Feature.Voiceprint, Feature.Environment, Feature.Sleep, Feature.Skills,
      Feature.CustomModel, Feature.AutoPush, Feature.Recorder, Feature.CloudSchedule];
    this.restricted = optional.filter((item: Feature) => restricted.includes(item));
  }

  canUse(feature: Feature, now: number = Date.now()): boolean {
    if (!Modules.feature(feature)) return false;
    return !this.restricted.includes(feature) ||
      this.grants.some((grant: VerifiedGrant) => grantsFeature(grant, feature, now));
  }

  reset(): void {
    this.revision++;
    this.subject = '';
    this.grants = [];
  }

  async refresh(subject: string, source: RightsSource, offline: boolean = false): Promise<boolean> {
    if (subject !== this.subject || !subject) this.reset();
    if (!subject) return false;
    this.subject = subject;
    const revision = ++this.revision;
    try {
      const rights = offline ? await source.offline(subject) : await source.restore(subject);
      if (revision !== this.revision || rights.subject !== subject) return false;
      const next = rights.grants.map((grant: VerifiedGrant): VerifiedGrant => {
        return { kind: grant.kind, features: grant.features.slice(), expiresAt: grant.expiresAt };
      });
      this.grants = next;
      return true;
    } catch (_) {
      return false;
    }
  }
}

// Both distribution channels remain fully open. No preference, remote switch or debug override.
export const Access = new AccessPolicy([]);
