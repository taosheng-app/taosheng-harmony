import { Modules, Part } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { OfficialAccount } from '../official/OfficialAccount';
import { authorized, eligible } from './ClawAccess';
import { ClawBinding, ClawVault } from './ClawVault';
import { ClawView, clawView, ClawSession, failedReason } from './ClawSession';
import { WeChatClient } from './WeChatClient';

function errorText(reason: string): string {
  switch (reason) {
    case 'blocked': return UiLanguage.text($r('app.string.ui_wx_invalid'));
    case 'locked': return UiLanguage.text($r('app.string.ui_wx_locked'));
    case 'switch': return UiLanguage.text($r('app.string.ui_wx_switch'));
    case 'storage': return UiLanguage.text($r('app.string.ui_wx_save_err'));
    case 'expired': return UiLanguage.text($r('app.string.ui_wx_off'));
    case 'timeout_pair': return UiLanguage.text($r('app.string.ui_wx_expired'));
    case 'verification': return UiLanguage.text($r('app.string.ui_wx_extra'));
    default: return UiLanguage.text($r('app.string.ui_wx_conn'));
  }
}

export class ClawService {
  private static shared?: ClawService;
  private readonly ctx: common.Context;
  private readonly vault: ClawVault;
  private readonly account: OfficialAccount;
  private view: ClawView;
  private session?: ClawSession;

  private constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.vault = new ClawVault(ctx);
    this.account = OfficialAccount.get(ctx);
    this.view = this.vault.bound() ? clawView('paused', true) : clawView();
  }

  static get(ctx: common.Context): ClawService {
    if (!ClawService.shared) ClawService.shared = new ClawService(ctx);
    return ClawService.shared;
  }

  static current(): ClawService | undefined { return ClawService.shared; }

  static shutdown(): void {
    ClawService.shared?.pause();
    ClawService.shared = undefined;
  }

  refresh(): void {
    if (!Modules.has(Part.WeChat)) return;
    try { this.session?.check(); }
    catch (e) { this.stop(failedReason(e as Error)); }
  }

  state(): ClawView { return this.view; }

  visible(): boolean { return Modules.has(Part.WeChat) && (this.view.bound || authorized(this.account)); }

  allowed(): boolean { return eligible(this.account, Date.now()); }

  private update(state: ClawView): void {
    this.view = state;
    AppStorage.setOrCreate<number>('wechatRefresh', (AppStorage.get<number>('wechatRefresh') ?? 0) + 1);
  }

  private stop(reason: string = ''): void {
    const old = this.session;
    this.session = undefined;
    old?.close();
    if (reason === 'unpair' || reason === 'expired') {
      try { this.vault.remove(); } catch (_) { reason = 'storage'; }
    }
    const bound = this.vault.bound();
    if (!reason || reason === 'window' || reason === 'unpair' || reason === 'closed') {
      this.update(bound ? clawView('paused', true) : clawView());
    } else {
      const blocked = ['blocked', 'locked', 'switch'].includes(reason);
      this.update(clawView(blocked ? 'blocked' : 'error', bound, errorText(reason)));
    }
  }

  private start(pair: boolean): void {
    if (this.session || this.vault.bound() === pair) return;
    if (!authorized(this.account)) { this.stop('blocked'); return; }
    let b: ClawBinding | undefined;
    try { if (!pair) b = this.vault.read(); }
    catch (_) { this.stop('storage'); return; }
    const session = new ClawSession(this.ctx, this.vault, new WeChatClient(), this.account, b,
      (next: ClawView) => { if (session === this.session) this.update(next); },
      (reason: string) => { if (session === this.session) this.stop(reason); });
    this.session = session;
    session.run(b).catch(() => { if (session === this.session) this.stop('network'); });
  }

  pair(): void { this.start(true); }
  resume(): void { this.start(false); }
  pause(): void { this.stop(); }
  remove(): void { this.stop('unpair'); }

  cancelPairing(): void {
    if (this.session && !this.view.bound) this.stop();
  }
}
