import { ProvidersFile } from '../ProviderStorage';
import { NativeSnapshot } from './NativeSnapshot';
import { VolumePreferences } from './VolumeWriter';
import { transferProviders } from './ProviderTransfer';
import { Values } from './VolumeSchema';

interface PreferencesFile {
  prefs: Values;
}

interface HotwordFile {
  words: string[];
}

interface NightWindow {
  id: string;
  name: string;
  enabled: boolean;
  auto?: boolean;
  startMinute: number;
  endMinute: number;
}

function setValue(settings: Values, group: string, name: string, type: string, value: Object | undefined): void {
  if (value === undefined) return;
  if (type === 'int' || type === 'long') {
    if (typeof value !== 'number' || !Number.isSafeInteger(value)) return;
    if (type === 'int' && (value < -2147483648 || value > 2147483647)) return;
  } else if (typeof value !== type) return;
  if (settings[group] === undefined) {
    const empty: Record<string, Object> = {};
    settings[group] = empty;
  }
  const row: Record<string, Object> = { 'type': type, 'value': value };
  const target = settings[group] as Values;
  target[name] = row;
}

function minute(v: Object | undefined, fallback: number): number {
  return typeof v === 'number' && Number.isInteger(v) && v >= 0 && v < 1440 ? v : fallback;
}

function timePoints(text: string): string {
  const times = new Set<number>();
  for (const point of text.split(/[,，;；\s]+/)) {
    const parts = point.match(/^([01]?\d|2[0-3]):([0-5]\d)$/);
    if (parts) times.add(Number(parts[1]) * 60 + Number(parts[2]));
  }
  return Array.from(times).sort((a: number, b: number): number => a - b).join(',');
}

function nightPreferences(settings: Values, src: Values): void {
  if (!Object.keys(src).some((key: string) => key.startsWith('night') || key === 'autoSleep')) return;
  const start = minute(src['nightStartMin'], 1200);
  const end = minute(src['nightEndMin'], 720);
  const windows: Record<string, Object>[] = [];
  const main: Record<string, Object> = {
    'id': 'night', 'kind': 'Night', 'name': '夜里', 'enabled': true,
    'auto': src['nightAuto'] !== false, 'startMinute': start, 'endMinute': end
  };
  const nap: Record<string, Object> = {
    'id': 'nap', 'kind': 'Nap', 'name': '午睡', 'enabled': src['nightNap'] === true,
    'auto': false, 'startMinute': minute(src['nightNapStartMin'], 720), 'endMinute': minute(src['nightNapEndMin'], 900)
  };
  windows.push(main, nap);
  const extras = src['nightCustomWindows'];
  if (typeof extras === 'string' && extras.trim()) {
    const custom = JSON.parse(extras) as NightWindow[];
    for (const w of custom.slice(0, 3)) {
      if (!w.id || !w.name) continue;
      const row: Record<string, Object> = {
        'id': w.id, 'kind': 'Custom', 'name': w.name, 'enabled': w.enabled === true, 'auto': false,
        'startMinute': minute(w.startMinute, 480), 'endMinute': minute(w.endMinute, 960)
      };
      windows.push(row);
    }
  }
  const night: Record<string, Object> = {
    'enabled': src['autoSleep'] === true, 'windowStartMinute': start, 'windowEndMinute': end, 'windows': windows
  };
  for (const field of ['fullNight', 'sharedRoom', 'lowBatteryReminder', 'includeInPush', 'weeklyReport',
    'dreamPrompt', 'personalModel', 'breakReminder']) {
    const key = field === 'breakReminder' ? field : 'night' + field.charAt(0).toUpperCase() + field.substring(1);
    if (typeof src[key] === 'boolean') night[field] = src[key];
  }
  setValue(settings, 'night', 'settings', 'string', JSON.stringify(night));
}

function exportFlags(settings: Values, src: Values): void {
  if (['System', 'Dark', 'Light'].includes(src['theme'] as string)) {
    setValue(settings, 'ui', 'theme', 'string', src['theme']);
  }
  setValue(settings, 'quick_prefs', 'pauseMinutes', 'int', src['pauseMin']);
  setValue(settings, 'digest', 'pauseMinutes', 'int', src['digestPauseMin']);
  setValue(settings, 'digest', 'maxWaitMinutes', 'int', src['digestMaxWaitMin']);
  setValue(settings, 'digest', 'interval', 'int', src['autoDigestIntervalMin']);
  setValue(settings, 'digest', 'deepThinking', 'boolean', src['digestDeepThinking']);
  if (typeof src['digestDeepThinking'] === 'boolean') {
    setValue(settings, 'digest', 'deepThinkingDefaultOn', 'boolean', true);
  }
  setValue(settings, 'digest', 'includeSituation', 'boolean', src['includeSituation']);
  setValue(settings, 'digest', 'failoverEnabled', 'boolean', src['digestFailover']);
  if (src['autoDigestMode'] === 'time' && typeof src['autoDigestTimes'] === 'string') {
    const points = timePoints(src['autoDigestTimes'] as string);
    if (points) {
      setValue(settings, 'digest', 'digestMode', 'string', 'TimePoints');
      setValue(settings, 'digest', 'timePoints', 'string', points);
    }
  } else if (src['autoDigestMode'] === 'interval') {
    setValue(settings, 'digest', 'digestMode', 'string', 'Interval');
  }
  const lang = src['localLang'];
  if (typeof lang === 'string' && ['auto', 'zh', 'yue', 'ja', 'en', 'ko'].includes(lang)) {
    setValue(settings, 'transcribe', 'localLanguage', 'string', lang);
  }
  if (src['asrSource'] === 'local') setValue(settings, 'transcribe', 'source', 'string', 'Local');
  setValue(settings, 'transcribe', 'wifi', 'boolean', src['asrWifiOnly']);
  setValue(settings, 'transcribe', 'useLocal.Custom', 'boolean', src['customUseLocal']);
  setValue(settings, 'transcribe', 'useLocal.Doubao', 'boolean', src['doubaoUseLocal']);
  setValue(settings, 'transcribe', 'realtime', 'boolean', src['asrRealtime']);
  if (src['playbackMode'] !== undefined) {
    setValue(settings, 'transcribe', 'playbackMode', 'string', src['playbackMode']);
    setValue(settings, 'transcribe', 'playbackDefault085', 'boolean', true);
  }
  setValue(settings, 'transcribe', 'interval', 'int', src['asrIntervalMin']);
  if (typeof src['autoDiaryAt'] === 'string') {
    const at = timePoints(src['autoDiaryAt'] as string);
    if (at) setValue(settings, 'review', 'dailyAtMinutes', 'int', Number(at));
  }
  setValue(settings, 'review', 'pushEnabled', 'boolean', src['reviewNotify']);
  nightPreferences(settings, src);
}

export function exportPreferences(data: NativeSnapshot, encrypted: boolean): VolumePreferences {
  const settings: Record<string, Object> = {};
  const secrets: Record<string, Object> = {};
  const flags = data.json<PreferencesFile>('settings.json');
  if (flags?.prefs) exportFlags(settings, flags.prefs);
  const env = data.json<Values>('env-sound.json');
  if (env) {
    for (const key of ['enabled', 'tags', 'specialSounds', 'showInSummaries']) {
      setValue(settings, 'env-sound', key, 'boolean', env[key]);
    }
    setValue(settings, 'env-sound', 'media', 'string', env['media']);
    setValue(settings, 'env-sound', 'enabledAt', 'long', env['enabledAt']);
  }
  const marks = data.json<Values>('mark_settings.json');
  if (marks) {
    setValue(settings, 'marks', 'beforeMillis', 'long', marks['beforeMs']);
    setValue(settings, 'marks', 'afterMillis', 'long', marks['afterMs']);
  }
  const retention = data.json<Values>('retention.json');
  if (retention) {
    setValue(settings, 'transcribe', 'originalRetentionDays', 'int', retention['days']);
    setValue(settings, 'transcribe', 'originalKeepStarred', 'boolean', retention['keepStarred']);
  }
  const words = data.json<HotwordFile>('hotwords.json');
  if (words && Array.isArray(words.words)) {
    setValue(settings, 'transcribe', 'hotwords', 'string', JSON.stringify(words.words));
  }
  if (data.exists('digest_rules.txt')) {
    setValue(settings, 'digest', 'userRules', 'string', data.text('digest_rules.txt'));
  }
  if (encrypted) {
    const doc = data.json<ProvidersFile>('providers.json');
    const providers = doc ? transferProviders(doc) : undefined;
    if (providers) {
      setValue(settings, 'llm-providers', 'saved', 'string', providers.saved);
      setValue(settings, 'llm-providers', 'activeId', 'string', providers.primary);
      setValue(settings, 'llm-providers', 'placeholder', 'boolean', false);
      secrets['digest-secrets'] = providers.keys;
    }
  }
  return { settings: settings, secrets: secrets };
}
