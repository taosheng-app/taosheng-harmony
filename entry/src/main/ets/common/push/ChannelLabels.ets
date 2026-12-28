import { PushChannel } from '../../core/push/ChannelRules';
import { topicLabel } from '../../core/push/PushContent';
import { enabledTopics } from '../../core/push/Subscription';
import { UiLanguage } from '../../i18n/UiLanguage';

// Keep the badge and the selected tile in sync across the list and editor.
const CHANNEL_COLORS: Record<string, string> = {
  'PushPlus': '#2E9C93', 'WeCom': '#4F86C6', 'ServerChan': '#7E68C2', 'Webhook': '#B08A2E',
  'Feishu': '#3370FF', 'DingTalk': '#1F7AE0', 'Telegram': '#2AA3DF', 'Email': '#D0743C',
  'Notion': '#5F5A54', 'Ima': '#2C6BE0', 'MarkdownFolder': '#7C5CC4', 'LocalFolder': '#5E8C61'
};

export function channelTint(kind: string, alpha: string = 'FF'): string {
  const color = CHANNEL_COLORS[kind] ?? '#737373';
  return '#' + alpha + color.substring(1);
}

export function kindName(kind: string): string {
  switch (kind) {
    case 'WeCom': return UiLanguage.text($r('app.string.ui_ch_wecom'));
    case 'DingTalk': return UiLanguage.text($r('app.string.ui_ch_ding'));
    case 'Feishu': return UiLanguage.text($r('app.string.ui_ch_feishu'));
    case 'Email': return UiLanguage.text($r('app.string.ui_ch_mail'));
    case 'MarkdownFolder': return UiLanguage.text($r('app.string.ui_ps_drive'));
    case 'LocalFolder': return UiLanguage.text($r('app.string.ui_ps_files'));
    case 'Webhook': return UiLanguage.text($r('app.string.ui_ch_custom'));
    case 'ServerChan': return UiLanguage.text($r('app.string.ui_ch_server'));
    case 'Ima': return UiLanguage.text($r('app.string.ui_ps_ima'));
    default: return kind;
  }
}

export function fieldName(key: string, kind: string): string {
  if (key === 'folder' && kind === 'Ima') return UiLanguage.text($r('app.string.ui_ch_notebook'));
  if (key === 'url' && kind === 'MarkdownFolder') return UiLanguage.text($r('app.string.ui_bk_webdav_url'));
  switch (key) {
    case 'token': return UiLanguage.text($r('app.string.ui_ch_token'));
    case 'topic': return UiLanguage.text($r('app.string.ui_ch_topic'));
    case 'webhook': return 'Webhook';
    case 'sendKey': return 'SendKey';
    case 'signSecret': return UiLanguage.text($r('app.string.ui_ch_secret'));
    case 'chatId': return UiLanguage.text($r('app.string.ui_ch_chat'));
    case 'baseUrl': return UiLanguage.text($r('app.string.ui_provider_endpoint'));
    case 'host': return UiLanguage.text($r('app.string.ui_ch_host'));
    case 'port': return UiLanguage.text($r('app.string.ui_ch_port'));
    case 'account': return UiLanguage.text($r('app.string.ui_bk_webdav_acct'));
    case 'password': return UiLanguage.text($r('app.string.ui_bk_webdav_pass'));
    case 'to': return UiLanguage.text($r('app.string.ui_ch_to'));
    case 'databaseId': return UiLanguage.text($r('app.string.ui_ch_database'));
    case 'dataSourceId': return UiLanguage.text($r('app.string.ui_ch_source_id'));
    case 'clientId': return 'Client ID';
    case 'apiKey': return UiLanguage.text($r('app.string.ui_provider_key'));
    case 'folder': return UiLanguage.text($r('app.string.ui_ch_subdir'));
    case 'endpoint': return UiLanguage.text($r('app.string.ui_ch_endpoint'));
    case 'bucket': return UiLanguage.text($r('app.string.ui_ch_bucket'));
    case 'region': return UiLanguage.text($r('app.string.ui_ch_region'));
    case 'accessId': return 'Access Key ID';
    case 'secret': return 'Secret Access Key';
    case 'url': return UiLanguage.text($r('app.string.ui_provider_endpoint'));
    case 'authorization': return 'Authorization';
    case 'headers': return UiLanguage.text($r('app.string.ui_ch_headers'));
    case 'treeUri': return UiLanguage.text($r('app.string.ui_ch_local_pick'));
    default: return key;
  }
}

export function channelProblem(code: string, kind: string = ''): string {
  if (code.startsWith('field:')) return UiLanguage.text($r('app.string.ui_ch_invalid'), [fieldName(code.substring(6), kind)]);
  switch (code) {
    case 'network': return UiLanguage.text($r('app.string.ui_ch_network'));
    case 'unavailable': return UiLanguage.text($r('app.string.ui_ch_network'));
    case 'limited': return UiLanguage.text($r('app.string.ui_ch_rate'));
    case 'conflict': return UiLanguage.text($r('app.string.ui_ch_conflict'));
    case 'auth': return UiLanguage.text($r('app.string.ui_ch_auth'));
    case 'fields': return UiLanguage.text($r('app.string.ui_ch_fields'));
    case 'path': return UiLanguage.text($r('app.string.ui_ch_fields'));
    case 'headers': return UiLanguage.text($r('app.string.ui_ch_fields'));
    case 'vault': return UiLanguage.text($r('app.string.ui_ch_auth'));
    case 'wifi': return UiLanguage.text($r('app.string.ui_ch_wait_wifi'));
    case 'charge': return UiLanguage.text($r('app.string.ui_ch_wait_charge'));
    case 'source': return UiLanguage.text($r('app.string.ui_ch_source'));
    case 'uncertain': return UiLanguage.text($r('app.string.ui_ch_uncertain'));
    case 'authority': return UiLanguage.text($r('app.string.ui_ch_authority'));
    case 'busy': return UiLanguage.text($r('app.string.ui_ch_busy'));
    case 'unlinked': return UiLanguage.text($r('app.string.ui_ch_link'));
    case 'changed': return UiLanguage.text($r('app.string.ui_ch_changed'));
    case 'size': return UiLanguage.text($r('app.string.ui_ch_size'));
    case 'missing': return UiLanguage.text($r('app.string.ui_ch_auth'));
    case 'channel_state': return UiLanguage.text($r('app.string.ui_ch_state'));
    case 'destination': return UiLanguage.text($r('app.string.ui_ch_dest_changed'));
    case 'name': return UiLanguage.text($r('app.string.ui_ch_fields'));
    case 'subscription': return UiLanguage.text($r('app.string.ui_ch_fields'));
    default: return UiLanguage.text($r('app.string.ui_ch_failed'));
  }
}

export function optionName(key: string): string {
  switch (key) {
    case 'linked': return UiLanguage.text($r('app.string.ui_ch_linked'));
    case 'webdav': return 'WebDAV';
    case 's3': return 'S3';
    case 'Json': return 'JSON';
    case 'Text': return UiLanguage.text($r('app.string.ui_ch_text'));
    case 'Markdown': return 'Markdown';
    case 'change': return UiLanguage.text($r('app.string.ui_ch_change'));
    case 'today': return UiLanguage.text($r('app.string.ui_ch_at_today'));
    case 'yesterday': return UiLanguage.text($r('app.string.ui_ch_at_yesterday'));
    case 'manual': return UiLanguage.text($r('app.string.ui_ch_manual'));
    case 'notify': return UiLanguage.text($r('app.string.ui_ch_notify'));
    case 'agent': return UiLanguage.text($r('app.string.ui_ch_agent'));
    case 'archive': return UiLanguage.text($r('app.string.ui_ch_archive'));
    case 'category': return UiLanguage.text($r('app.string.ui_ch_category'));
    case 'day': return UiLanguage.text($r('app.string.ui_ch_day'));
    case 'speech': return UiLanguage.text($r('app.string.ui_ch_audio_speech'));
    case 'all': return UiLanguage.text($r('app.string.ui_ch_audio_all'));
    case 'off': return UiLanguage.text($r('app.string.ui_ch_off'));
    case 'me': return UiLanguage.text($r('app.string.ui_ch_self'));
    case 'everyone': return UiLanguage.text($r('app.string.ui_ch_everyone'));
    case 'none': return UiLanguage.text($r('app.string.ui_ch_off'));
    case 'daily': return UiLanguage.text($r('app.string.ui_ch_audio_day'));
    case 'segments': return UiLanguage.text($r('app.string.ui_ch_audio_each'));
    case 'both': return UiLanguage.text($r('app.string.ui_ch_audio_both'));
    case 'split': return UiLanguage.text($r('app.string.ui_ch_audio_split'));
    case 'bundled': return UiLanguage.text($r('app.string.ui_ch_audio_bundle'));
    default: return key;
  }
}


export function summary(row: PushChannel, hasScreenHistory: boolean): string {
  const items = enabledTopics(row.plan, hasScreenHistory).map((k: string): string =>
    UiLanguage.text(k === 'screenTime' ? $r('app.string.ui_sc_src') : topicLabel(k)));
  if (row.plan.sub.lines === 'me') {
    const i = items.indexOf(UiLanguage.text(topicLabel('lines')));
    if (i >= 0) items[i] = optionName('me');
  }
  if (row.plan.audio !== 'off') {
    items.push(optionName(row.plan.audio));
    if (row.plan.audioText !== 'none') items.push(UiLanguage.text($r('app.string.ui_ch_audio_sidecar')));
    if (row.plan.calls) items.push(UiLanguage.text($r('app.string.ui_ch_audio_calls')));
    if (row.plan.imports) items.push(UiLanguage.text($r('app.string.ui_ch_audio_imports')));
  }
  return items.join(' · ');
}

export function channelTime(minute: number): string {
  if (minute < 0) return UiLanguage.text($r('app.string.ui_ch_auto_ready'));
  return String(Math.floor(minute / 60)).padStart(2, '0') + ':' + String(minute % 60).padStart(2, '0');
}
