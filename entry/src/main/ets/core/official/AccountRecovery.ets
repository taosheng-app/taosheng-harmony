import { Wallet, readWallet } from './Wallet';
import { DeviceFiles } from './DeviceFiles';
import { DeviceVault } from '../DeviceVault';
import { OfficialSession } from './OfficialSession';
import { ServiceFailure } from './OfficialWire';

interface RecoveryRecord {
  current: string;
  owner: string;
  pending: string;
  creating: boolean;
}

interface RecoveryReply {
  recoveryCode?: string;
  code?: string;
}

export interface RotatedCode {
  code: string;
  wallet?: Wallet;
}

export interface ChangedCode {
  code: string;
  saved: boolean;
}

function clean(value: string): string {
  return value.replace(/[\s\uFEFF-]/g, '').toUpperCase().replace(/[IL]/g, '1').replace(/O/g, '0');
}

/** Android 的恢复码文件也可用。遇到多个不同的码，要求用户自己选。 */
export function recoveryCode(text: string): string {
  if (!text || text.length > 32768) return '';
  const matches = text.match(/(?:^|[^A-Za-z0-9])[0-9A-TV-Z](?:[\s\uFEFF-]*[0-9A-TV-Z]){19}(?![A-Za-z0-9])/gi);
  if (!matches) return '';
  const codes = new Set<string>();
  for (const value of matches) codes.add(clean(value.replace(/^[^a-zA-Z0-9]/, '')));
  if (codes.size !== 1) return '';
  return Array.from(codes)[0];
}

export function groupedCode(code: string): string {
  return recoveryCode(code).match(/.{5}/g)?.join('-') ?? '';
}

export function redeemCode(text: string): string {
  if (/[^a-zA-Z0-9\s-]/.test(text) || text.length > 80) throw new ServiceFailure('REDEEM_INVALID');
  const code = clean(text);
  if (!/^[A-Z0-9]{16}(?:[A-Z0-9]{4})?$/.test(code)) throw new ServiceFailure('REDEEM_INVALID');
  return code;
}

const SCOPE = 'official.recovery';

/** 只有别名进入本机状态。接收端断线时允许用户手动重试同一个恢复操作。 */
export class AccountRecovery {
  private readonly files: DeviceFiles;
  private readonly api: OfficialSession;

  constructor(api: OfficialSession, files: DeviceFiles) {
    this.api = api;
    this.files = files;
  }

  private read(): RecoveryRecord {
    const raw = this.files.read('official-recovery');
    if (!raw) return { current: '', owner: '', pending: '', creating: false };
    const state = JSON.parse(raw) as RecoveryRecord;
    if (!state || typeof state.current !== 'string' || typeof state.owner !== 'string' ||
      typeof state.pending !== 'string' || typeof state.creating !== 'boolean') {
      throw new ServiceFailure('LOCAL_STATE_INVALID');
    }
    return state;
  }

  private write(previous: RecoveryRecord, next: RecoveryRecord): void {
    try {
      this.files.write('official-recovery', JSON.stringify(next));
    } catch (_) {
      if (next.current && next.current !== previous.current) DeviceVault.release(next.current);
      if (next.pending && next.pending !== previous.pending) DeviceVault.release(next.pending);
      throw new ServiceFailure('LOCAL_STATE_INVALID');
    }
    if (previous.current && previous.current !== next.current) DeviceVault.release(previous.current);
    if (previous.pending && previous.pending !== next.pending) DeviceVault.release(previous.pending);
  }

  uncertain(): boolean {
    const record = this.read();
    return !!record.pending || record.creating;
  }

  canRetry(): boolean {
    return !!this.read().pending;
  }

  canView(owner: string): boolean {
    const r = this.read();
    return !!owner && !!r.current && r.owner === owner && !r.pending && !r.creating;
  }

  view(owner: string): string {
    if (!this.canView(owner)) throw new ServiceFailure('RECOVERY_INVALID');
    return DeviceVault.get(SCOPE, this.read().current);
  }

  forget(): void {
    this.write(this.read(), { current: '', owner: '', pending: '', creating: false });
  }

  async change(input?: string, retry: boolean = false): Promise<RotatedCode> {
    const old = this.read();
    const restore = input !== undefined || retry;
    if (retry && !old.pending) throw new ServiceFailure('RECOVERY_INVALID');
    const code = retry ? DeviceVault.get(SCOPE + '.pending', old.pending) : recoveryCode(input ?? '');
    if (restore && !code) throw new ServiceFailure('RECOVERY_INVALID');
    if (old.pending && !retry) throw new ServiceFailure('RECOVERY_PENDING');
    const record: RecoveryRecord = { current: old.current, owner: old.owner, creating: !restore,
      pending: retry ? old.pending : (restore ? DeviceVault.put(SCOPE + '.pending', code) : '') };
    this.write(old, record);
    try {
      const raw = await this.api.request({ path: restore ? '/v1/recovery/restore' : '/v1/recovery/create',
        body: restore ? JSON.stringify({ code: code }) : '{}' });
      const result = JSON.parse(raw) as RecoveryReply;
      const next = recoveryCode(result.code ?? result.recoveryCode ?? '');
      if (!next) throw new ServiceFailure('INVALID_REPLY');
      if (restore) {
        try {
          return { code: next, wallet: readWallet(raw) };
        } catch (_) {}
      }
      return { code: next };
    } catch (e) {
      const err = e as ServiceFailure;
      if (err.status >= 400 && err.status < 500 && err.code !== 'SERVICE_FAILED' &&
        (!retry || err.code === 'RECOVERY_INVALID')) {
        this.write(record, { current: old.current, owner: old.owner, pending: '', creating: old.creating });
      }
      throw new ServiceFailure(err.code ?? 'SERVICE_FAILED', err.status, err.ref);
    }
  }

  finish(owner: string, code: string): ChangedCode {
    try {
      const previous = this.read();
      this.write(previous, { current: DeviceVault.put(SCOPE, code), owner: owner, pending: '', creating: false });
      return { code: code, saved: true };
    } catch (_) {
      return { code: code, saved: false };
    }
  }
}
