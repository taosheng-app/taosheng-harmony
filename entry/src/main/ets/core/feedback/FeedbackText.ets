import { UiLanguage } from '../../i18n/UiLanguage';
import { ServiceFailure } from '../official/OfficialWire';
import { FeedbackDraft, FeedbackTicket, unread } from './FeedbackData';
import { utf8 } from '../official/OfficialCrypto';

export function feedbackError(error: Error, fallback: Resource): string {
  if (!(error instanceof ServiceFailure)) return UiLanguage.text(fallback);
  if (error.code === 'LOCAL_STATE_INVALID') return UiLanguage.text($r('app.string.ui_fb_disk'));
  if (error.code === 'NETWORK' || error.code === 'SERVICE_UNAVAILABLE') return UiLanguage.text($r('app.string.ui_fb_reconnect'));
  if (error.code === 'KEY_UNAVAILABLE' || error.code === 'IDENTITY_INVALID' ||
    error.code === 'DEVICE_NOT_REGISTERED') return UiLanguage.text($r('app.string.ui_fb_identity'));
  if (error.code === 'CLOCK_SKEW') return UiLanguage.text($r('app.string.ui_fb_time'));
  if (error.status === 429 || error.code === 'RATE_LIMITED') return UiLanguage.text($r('app.string.ui_fb_later'));
  if (error.status === 413 || error.code === 'REQUEST_TOO_LARGE') return UiLanguage.text($r('app.string.ui_fb_large'));
  if (error.status === 404 || error.code === 'NOT_FOUND') return UiLanguage.text($r('app.string.ui_fb_missing'));
  if (error.status === 400 || error.code === 'INVALID_REQUEST') return UiLanguage.text($r('app.string.ui_fb_invalid'));
  return UiLanguage.text(fallback);
}

export function feedbackTitle(ticket: FeedbackTicket): string {
  const first = ticket.messages[0];
  return first.text.trim().replace(/\s+/g, ' ') || UiLanguage.text($r('app.string.ui_fb_attach'));
}

export function ticketStatus(ticket: FeedbackTicket): Resource {
  if (unread(ticket)) return $r('app.string.ui_fb_fresh');
  if (ticket.status === 'closed') return $r('app.string.ui_fb_closed');
  const last = ticket.messages[ticket.messages.length - 1];
  return last.from === 'team' ? $r('app.string.ui_fb_replied') : $r('app.string.ui_fb_pending');
}

export function feedbackTime(time: number): string {
  const d = new Date(time);
  return String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0') + ' ' +
    String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
}

export function isBlank(draft: FeedbackDraft): boolean {
  return draft.text === '' && !draft.screenshots.length && draft.diagnostics === '';
}

/** 预览和实际提交使用同一个快照。超出接口限制时只保留完整的行。 */
export function reportPreview(raw: string): string {
  const lines = raw.replace(/https?:\/\/[^\s，。]+/gi, '[URL]')
    .replace(/(authorization|proxy-authorization)\s*[:=][^\n]+/gi, '$1 [hidden]')
    .replace(/(bearer|access[_-]?token|api[_-]?key|password|secret)[\s"':=]+[^\s"',}]+/gi, '$1 [hidden]')
    .split('\n');
  // 未恢复的缺口往往在报告尾部，先为它和最近的中断留空间，再按原始顺序还原完整行。
  const selected = new Set<number>();
  let space = 65520;
  const keep = (index: number): void => {
    if (space <= 0 || selected.has(index)) return;
    const line = lines[index];
    if (line.length >= space) return;
    const size = utf8(line).length + 1;
    if (size > space) return;
    selected.add(index);
    space -= size;
  };
  for (let i = lines.length - 1; i >= 0; i--) {
    if (lines[i].includes('当前尚未恢复的心跳缺口')) keep(i);
  }
  for (let i = 0; i < Math.min(30, lines.length) && space > 57328; i++) {
    if (lines[i].length < 1024) keep(i);
  }
  for (let i = lines.length - 1; i >= 0; i--) {
    if (lines[i].includes('心跳缺口')) keep(i);
  }
  for (let i = 0; i < lines.length && space > 0; i++) keep(i);
  const kept = lines.filter((_line: string, index: number): boolean => selected.has(index));
  if (kept.length < lines.length) kept.push('…');
  return kept.join('\n');
}
