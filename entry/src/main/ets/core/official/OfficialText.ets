import { UiLanguage } from '../../i18n/UiLanguage';
import { Disclosure } from './ServiceInfo';
import { ServiceFailure } from './OfficialWire';
import { Listing } from './Checkout';
import { validAmount, amount } from './Wallet';

export function explain(e: Error): string {
  const failure = e as ServiceFailure;
  return serviceError(failure.code ?? '') + (failure.ref ? ' · ' + failure.ref : '');
}

export function serviceError(code: string): string {
  switch (code) {
    case 'DEVICE_REMOVED': return UiLanguage.text($r('app.string.ui_of_replaced'));
    case 'WALLET_MOVED': return UiLanguage.text($r('app.string.ui_of_moved'));
    case 'DEVICE_NOT_REGISTERED': return UiLanguage.text($r('app.string.ui_of_moved'));
    case 'IDENTITY_INVALID': return UiLanguage.text($r('app.string.ui_of_moved'));
    case 'KEY_UNAVAILABLE': return UiLanguage.text($r('app.string.ui_of_moved'));
    case 'NETWORK': return UiLanguage.text($r('app.string.ui_of_connect'));
    case 'UPDATE_REQUIRED': return UiLanguage.text($r('app.string.ui_of_update'));
    case 'CLIENT_TOO_OLD': return UiLanguage.text($r('app.string.ui_of_update'));
    case 'REDEEM_INVALID': return UiLanguage.text($r('app.string.ui_of_bad_code'));
    case 'REDEEM_LOCKED': return UiLanguage.text($r('app.string.ui_of_limit'));
    case 'RECOVERY_INVALID': return UiLanguage.text($r('app.string.ui_of_invalid'));
    case 'RECOVERY_LIMIT': return UiLanguage.text($r('app.string.ui_of_limit'));
    case 'RECOVERY_PENDING': return UiLanguage.text($r('app.string.ui_of_uncertain'));
    case 'INSUFFICIENT_TOKENS': return UiLanguage.text($r('app.string.ui_of_low_credit'));
    case 'TRIAL_UNAVAILABLE': return UiLanguage.text($r('app.string.ui_of_no_trial'));
    case 'CHOICE_PAUSED': return UiLanguage.text($r('app.string.ui_oc_paused'));
    case 'TRIAL_RESTRICTED': return UiLanguage.text($r('app.string.ui_oc_trial_denied'));
    case 'LOCAL_STATE_INVALID': return UiLanguage.text($r('app.string.ui_of_local'));
    case 'INVALID_REQUEST': return UiLanguage.text($r('app.string.ui_of_failed'));
    case 'PRIVACY_FAILED': return UiLanguage.text($r('app.string.ui_of_private'));
    case 'FILE_FAILED': return UiLanguage.text($r('app.string.ui_of_badfile'));
    case 'BIND_EXPIRED': return UiLanguage.text($r('app.string.ui_of_expired'));
    case 'BIND_CANCELLED': return UiLanguage.text($r('app.string.ui_of_cancelled'));
    case 'WX_CODE_FAILED': return UiLanguage.text($r('app.string.ui_of_denied'));
    case 'WX_CODE_TIMEOUT': return UiLanguage.text($r('app.string.ui_of_denied'));
    case 'WX_RATE_LIMIT': return UiLanguage.text($r('app.string.ui_of_busy'));
    case 'ALREADY_BOUND': return UiLanguage.text($r('app.string.ui_of_bound'));
    case 'CONCURRENCY_LIMIT': return UiLanguage.text($r('app.string.ui_of_busy'));
    case 'DAILY_LIMIT': return UiLanguage.text($r('app.string.ui_of_limit'));
    case 'BUSY': return UiLanguage.text($r('app.string.ui_of_busy'));
    case 'FEATURE_DISABLED': return UiLanguage.text($r('app.string.ui_of_disabled'));
    case 'NOT_FOUND': return UiLanguage.text($r('app.string.ui_of_disabled'));
    case 'CLOCK_SKEW': return UiLanguage.text($r('app.string.ui_of_time'));
    case 'PROCESSORS_CHANGED': return UiLanguage.text($r('app.string.ui_of_revision'));
    case 'TEXT_INVALID': return UiLanguage.text($r('app.string.ui_oc_chat_format'));
    case 'TEXT_UNCERTAIN': return UiLanguage.text($r('app.string.ui_oc_chat_interrupted'));
    case 'INVALID_RECEIPT': return UiLanguage.text($r('app.string.ui_oc_charge'));
    case 'AUDIO_INVALID': return UiLanguage.text($r('app.string.ui_oc_invalid'));
    case 'AUDIO_UNCERTAIN': return UiLanguage.text($r('app.string.ui_oc_uncertain'));
    case 'CONSENT_REQUIRED': return UiLanguage.text($r('app.string.ui_of_login'));
    default: return UiLanguage.text($r('app.string.ui_of_failed'));
  }
}

export function points(value: number): string {
  return UiLanguage.text($r('app.string.ui_of_points'), [amount(value)]);
}

export function trialScope(info: Disclosure): string {
  const purposes = info.trialAllowedPurposes;
  if (!purposes) return '';
  const labels: string[] = [];
  if (purposes.includes('asr')) labels.push(UiLanguage.text($r('app.string.ui_transcript')));
  if (purposes.includes('digest')) labels.push(UiLanguage.text($r('app.string.ui_settings_digest')));
  if (purposes.includes('ask')) labels.push(UiLanguage.text($r('app.string.ui_ask')));
  return labels.length ? UiLanguage.text($r('app.string.ui_of_allowed'), [labels.join(' · ')]) : '';
}

export function listingValue(row: Listing): string {
  const p = row.product;
  if (p.kind === 'plan') return UiLanguage.text($r('app.string.ui_of_credits_month'), [String(p.creditsPerPeriod ?? 0)]);
  const n = (p.credits ?? 0) + (p.bonusCredits ?? 0);
  return validAmount(n) ? points(n * 1000) : '';
}

export function codeCountdown(expires: number, time: number): string {
  const left = Math.ceil((expires - time) / 1000);
  if (left <= 0) return UiLanguage.text($r('app.string.ui_of_wait'));
  return UiLanguage.text($r('app.string.ui_of_countdown'), [Math.floor(left / 60) + ':' + String(left % 60).padStart(2, '0')]);
}
