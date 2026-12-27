import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { PromptPack } from '../../i18n/ContentLanguage';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentLink } from './AgentLink';
import { LinkRange, LinkDay, LinkSelection, linkDay, measureLink, nextDay } from './LinkRules';
import { AgentView, AgentWeek } from './LinkState';
import { LinkFailure } from './LinkWire';

export async function copyPairing(ctx: common.Context, agent: AgentLink): Promise<void> {
  const offer = agent.state().pending;
  if (!offer) throw new Error('link_changed');
  const value = agent.pairing();
  const prompt = PromptPack.fill(new PromptPack(ctx).template('agent_link'), {
    'CODE': value.code, 'ADDRESS': value.address, 'ENCRYPT': value.keys.encryption, 'AUTH': value.keys.authentication,
    'UNTIL': new Date(offer.expiresAt).toISOString().slice(0, 19).replace('T', ' ')
  });
  const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, prompt);
  const property = data.getProperty();
  property.shareOption = pasteboard.ShareOption.LOCALDEVICE;
  data.setProperty(property);
  await pasteboard.getSystemPasteboard().setData(data);
}

export function linkError(code: string, max: number): string {
  if (code === 'link_review') return UiLanguage.text($r('app.string.ui_al_recheck'));
  switch (code) {
    case 'link_storage': return UiLanguage.text($r('app.string.ui_al_storage'));
    case 'link_size': return UiLanguage.text($r('app.string.ui_al_oversize'));
    case 'link_changed':
    case 'link_gone': return UiLanguage.text($r('app.string.ui_al_lost'));
    case 'link_removal': return UiLanguage.text($r('app.string.ui_al_disconnected'));
    case 'link_limit': return UiLanguage.text($r('app.string.ui_al_limit'), [String(max)]);
    default: return UiLanguage.text($r('app.string.ui_al_failed'));
  }
}

export function linkFailure(error: Error, max: number): string {
  if (error instanceof LinkFailure && (error.status === 429 || error.status === 409)) return linkError('link_limit', max);
  return linkError(error.message, max);
}

export function rangeName(range: LinkRange): string {
  switch (range.span) {
    case 'month': return UiLanguage.text($r('app.string.ui_al_month'));
    case 'quarter': return UiLanguage.text($r('app.string.ui_al_quarter'));
    case 'half': return UiLanguage.text($r('app.string.ui_al_half'));
    case 'all': return UiLanguage.text($r('app.string.ui_al_all'));
    default: return range.since ? UiLanguage.text($r('app.string.ui_al_since_line'), [range.since]) : UiLanguage.text($r('app.string.ui_al_since'));
  }
}

export function scopeLabel(selection: LinkSelection): string {
  const requested = selection.requested;
  const scope = selection.available;
  const types: string[] = [rangeName(selection.range)];
  if (requested.transcript) types.push(UiLanguage.text($r('app.string.ui_imp_origin')));
  if (requested.places && scope.places) types.push(UiLanguage.text($r('app.string.ui_location')));
  if (requested.sleep && scope.sleep) types.push(UiLanguage.text($r('app.string.ui_al_sleep')));
  if (requested.screen && scope.screen) types.push(UiLanguage.text($r('app.string.ui_sc_src')));
  return types.join(' · ');
}

export function weekName(week: AgentWeek): string {
  const thursday = nextDay(week.to, -3);
  return UiLanguage.text($r('app.string.ui_al_week'), [thursday.slice(0, 4), String(Number(thursday.slice(5, 7))),
    String(Math.ceil(Number(thursday.slice(-2)) / 7))]);
}

export function sizeLabel(days: LinkDay[], selection: LinkSelection, range: LinkRange): string {
  const bytes = measureLink(days, range, linkDay(Date.now()));
  const amount = bytes.digest + (selection.requested.transcript ? bytes.transcript : 0);
  if (amount === 0) return '';
  return amount < 1048576 ? String(Math.ceil(amount / 1024)) + ' KB' : (amount / 1048576).toFixed(1) + ' MB';
}

export function linkDate(at: number): string {
  const date = new Date(at);
  return linkDay(at) + ' ' + String(date.getHours()).padStart(2, '0') + ':' + String(date.getMinutes()).padStart(2, '0');
}

export function agentLine(row: AgentView): string {
  if (row.syncedUntil > 0) return UiLanguage.text($r('app.string.ui_al_synced'), [linkDate(row.syncedUntil)]);
  if (row.lastReadAt > 0) return UiLanguage.text($r('app.string.ui_al_read'), [linkDate(row.lastReadAt)]);
  return UiLanguage.text($r('app.string.ui_al_paired'));
}

export function progressText(row: AgentView): string {
  const progress = row.progress;
  if (!progress) return '';
  const count = progress.weeks.filter((w: AgentWeek): boolean => w.stage === 'done').length;
  const pieces: string[] = [UiLanguage.text($r('app.string.ui_al_progress'), [String(count), String(progress.weeks.length)])];
  if (progress.transcriptsLeft) pieces.push(UiLanguage.text($r('app.string.ui_al_transcript_left'), [String(progress.transcriptsLeft)]));
  if (progress.paused) pieces.push(UiLanguage.text($r('app.string.ui_al_paused')));
  else if (progress.more) pieces.push(UiLanguage.text($r('app.string.ui_al_more')));
  return pieces.join(' · ');
}

export function question(n: number): string {
  if (n === 1) return UiLanguage.text($r('app.string.ui_al_q_two'));
  if (n === 2) return UiLanguage.text($r('app.string.ui_al_q_three'));
  return UiLanguage.text($r('app.string.ui_al_q_one'));
}
