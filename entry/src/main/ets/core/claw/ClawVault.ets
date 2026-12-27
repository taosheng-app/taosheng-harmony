import { common } from '@kit.AbilityKit';
import { DeviceVault } from '../DeviceVault';
import { DeviceFiles } from '../official/DeviceFiles';
import { Login, trustedHost, nonempty } from './WeChatWire';

const SCOPE = 'wechat-claw';

export interface ClawBinding {
  login: Login;
  account: string;
  supportId: string;
  cursor: string;
  handled: string[];
}

/** 已接收 ID 和游标随本机授权保存，收件内容、验证码和开放状态不落盘。 */
export function remember(binding: ClawBinding, id: string): boolean {
  if (!/^[a-f0-9]{64}$/.test(id) || binding.handled.includes(id)) return false;
  binding.handled.push(id);
  if (binding.handled.length > 128) binding.handled.shift();
  return true;
}

function valid(b: ClawBinding): void {
  if (!b || !b.login || trustedHost(b.login.host) !== b.login.host ||
    !nonempty(b.login.token, 4096) || !nonempty(b.login.owner, 512) ||
    !nonempty(b.account, 512) || !/^TS-[A-Z0-9]{4}-[A-Z0-9]{4}$/.test(b.supportId) ||
    typeof b.cursor !== 'string' || (b.cursor && !nonempty(b.cursor)) ||
    !Array.isArray(b.handled) || b.handled.length > 128 ||
    !b.handled.every((id: string): boolean => typeof id === 'string' && /^[a-f0-9]{64}$/.test(id))) {
    throw new Error('wechat_binding');
  }
}

export class ClawVault {
  private files: DeviceFiles;
  private ref: string;

  constructor(ctx: common.Context) {
    this.files = new DeviceFiles(ctx);
    this.ref = this.files.read(SCOPE);
  }

  bound(): boolean { return this.ref !== '' && this.ref !== '-'; }

  read(): ClawBinding {
    const b = JSON.parse(DeviceVault.get(SCOPE, this.ref)) as ClawBinding;
    valid(b);
    return b;
  }

  private replace(next: string): void {
    const prior = this.ref;
    try {
      this.files.write(SCOPE, next);
    } catch (_) {
      if (next !== '-') DeviceVault.release(next);
      throw new Error('wechat_storage');
    }
    this.ref = next;
    if (prior && prior !== '-') DeviceVault.release(prior);
  }

  save(b: ClawBinding): void {
    valid(b);
    this.replace(DeviceVault.put(SCOPE, JSON.stringify(b)));
  }

  remove(): void {
    if (this.bound()) this.replace('-');
  }
}
