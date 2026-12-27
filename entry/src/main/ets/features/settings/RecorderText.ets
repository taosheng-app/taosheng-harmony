import { UiLanguage } from '../../i18n/UiLanguage';
import { RecorderState } from '../../core/devices/RecorderHub';
import { RecorderStatus, CardRecording } from '../../core/devices/RecorderDriver';

function cardError(code: string): string {
  switch (code) {
    case 'card_bluetooth': return UiLanguage.text($r('app.string.ui_cr_err_bt'));
    case 'card_permission': return UiLanguage.text($r('app.string.ui_cr_err_permission'));
    case 'card_busy':
    case 'card_writing': return UiLanguage.text($r('app.string.ui_cr_err_writing'));
    case 'card_overflow':
    case 'card_gap':
    case 'card_frame': return UiLanguage.text($r('app.string.ui_cr_err_checksum'));
    case 'card_checksum': return UiLanguage.text($r('app.string.ui_cr_err_full'));
    case 'card_store': return UiLanguage.text($r('app.string.ui_cr_err_store'));
    case 'card_storage': return UiLanguage.text($r('app.string.ui_cr_err_space'));
    case 'card_owner': return UiLanguage.text($r('app.string.ui_cr_err_owner'));
    case 'card_auth': return UiLanguage.text($r('app.string.ui_cr_err_auth'));
    case 'card_pair': return UiLanguage.text($r('app.string.ui_cr_err_pair'));
    case 'card_identity': return UiLanguage.text($r('app.string.ui_cr_err_device'));
    case 'card_decode': return UiLanguage.text($r('app.string.ui_cr_err_format'));
    case 'card_disconnected': return UiLanguage.text($r('app.string.ui_cr_err_link'));
    case 'card_clock': return UiLanguage.text($r('app.string.ui_cr_err_time'));
    case 'card_source': return UiLanguage.text($r('app.string.ui_cr_err_service'));
    case 'card_file':
    case 'card_duplicate': return UiLanguage.text($r('app.string.ui_cr_err_list'));
    case 'card_unconfirmed': return UiLanguage.text($r('app.string.ui_cr_err_send'));
    case 'card_queue': return UiLanguage.text($r('app.string.ui_cr_err_queue'));
    case 'card_timeout': return UiLanguage.text($r('app.string.ui_cr_err_btdata'));
    case 'card_type':
    case 'card_command':
    case 'card_firmware':
    case 'card_mtu': return UiLanguage.text($r('app.string.ui_cr_err_driver'));
    default: return UiLanguage.text($r('app.string.ui_cr_err_connection'));
  }
}

export function cardSize(bytes: number): string {
  if (bytes < 1024) return bytes + ' B';
  if (bytes < 1048576) return (bytes / 1024).toFixed(1) + ' KB';
  if (bytes < 1073741824) return (bytes / 1048576).toFixed(1) + ' MB';
  return (bytes / 1073741824).toFixed(1) + ' GB';
}

export function cardDate(at: number): string {
  const date = new Date(at);
  return date.toLocaleDateString() + ' ' + date.getHours().toString().padStart(2, '0') + ':' +
    date.getMinutes().toString().padStart(2, '0');
}

export function cardDescription(file: CardRecording): string {
  const text: string[] = [];
  if (file.start > 0) text.push(cardDate(file.start));
  if (file.duration > 0 && file.durationKnown !== false) {
    const seconds = Math.floor(file.duration / 1000);
    text.push(Math.floor(seconds / 60) + ':' + (seconds % 60).toString().padStart(2, '0'));
  }
  if (file.size > 0) text.push(cardSize(file.size));
  if (file.estimated) text.push(UiLanguage.text($r('app.string.ui_card_approx')));
  return text.join(' · ');
}

export function cardSummary(info: RecorderStatus): string {
  const text: string[] = [UiLanguage.text($r('app.string.ui_of_ready'))];
  if (info.state === 'recording') text.push(UiLanguage.text($r('app.string.ui_card_active')));
  else if (info.state === 'stopped') text.push(UiLanguage.text($r('app.string.ui_card_idle')));
  else if (info.state === 'paused') text.push(UiLanguage.text($r('app.string.ui_card_paused')));
  if (info.charging) text.push(UiLanguage.text($r('app.string.ui_card_charging')));
  if (info.percent >= 0) text.push(UiLanguage.text($r('app.string.ui_card_battery'), [info.percent.toString()]));
  if (info.casePercent >= 0) text.push(UiLanguage.text($r('app.string.ui_card_case'), [info.casePercent.toString()]));
  if (info.free >= 0 && info.total > 0) {
    text.push(UiLanguage.text($r('app.string.ui_card_capacity'), [cardSize(info.free), cardSize(info.total)]));
  }
  if (info.version) text.push(UiLanguage.text($r('app.string.ui_card_version'), [info.version]));
  return text.join(' · ');
}

export function cardStatus(view: RecorderState): string {
  switch (view.action) {
    case 'pair': return UiLanguage.text($r('app.string.ui_card_pair'));
    case 'scan': return UiLanguage.text($r('app.string.ui_card_scan'));
    case 'auto':
    case 'connect': return UiLanguage.text($r('app.string.ui_card_wait'));
    case 'sync': return view.bytes < 0 ? UiLanguage.text($r('app.string.ui_card_finishing')) : UiLanguage.text($r('app.string.ui_card_syncing'));
    case 'forget': return UiLanguage.text($r('app.string.ui_card_removing'));
  }
  if (view.action) return UiLanguage.text($r('app.string.ui_card_busy'));
  if (view.error) return cardError(view.error);
  switch (view.note) {
    case 'saved': return UiLanguage.text($r('app.string.ui_card_success'), [view.copied.toString()]);
    case 'current': return UiLanguage.text($r('app.string.ui_card_latest'));
    case 'empty': return UiLanguage.text($r('app.string.ui_card_empty'));
    case 'cancelled': return UiLanguage.text($r('app.string.ui_card_cancelled'));
    default: return '';
  }
}
