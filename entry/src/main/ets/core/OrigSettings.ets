// 通用包只恢复可移植的偏好。联网、定位、推送、自动备份及其他本机授权由新设备决定。
import { restoreProviders } from './backup/ProviderTransfer';
import { Values } from './backup/VolumeSchema';

function rec(v: Object | undefined | null): Record<string, Object> {
  if (v === undefined || v === null) {
    const empty: Record<string, Object> = {};
    return empty;
  }
  return v as Record<string, Object>;
}

function text(v: Object | undefined | null): string {
  if (v === undefined || v === null) {
    return '';
  }
  return `${v}`;
}

function numOf(v: Object | undefined | null): number {
  if (v === undefined || v === null) {
    return 0;
  }
  if (typeof v === 'number') {
    return v as number;
  }
  const n: number = Number(`${v}`);
  return Number.isFinite(n) ? n : 0;
}

function asBool(v: Object | undefined | null): boolean {
  if (v === undefined || v === null) {
    return false;
  }
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  const s: string = `${v}`;
  return s === 'true' || s === '1';
}

function group(settings: Record<string, Object>, name: string): Record<string, Object> {
  return rec(settings[name]);
}

/** 原版单个配置项的 value（兼容直接值 / {type,value} 包装）。 */
function sv(g: Record<string, Object>, key: string): Object | undefined {
  const item: Object | undefined = g[key];
  if (item === undefined || item === null) {
    return undefined;
  }
  if (typeof item === 'object') {
    const o: Record<string, Object> = item as Record<string, Object>;
    if (o['value'] !== undefined) {
      return o['value'];
    }
  }
  return item;
}

function sStr(g: Record<string, Object>, key: string, d: string = ''): string {
  const v: Object | undefined = sv(g, key);
  return v === undefined || v === null ? d : text(v);
}

function sNum(g: Record<string, Object>, key: string): number | undefined {
  const v: Object | undefined = sv(g, key);
  if (v === undefined || v === null) {
    return undefined;
  }
  const n: number = numOf(v);
  return Number.isFinite(n) ? n : undefined;
}

function sBool(g: Record<string, Object>, key: string): boolean | undefined {
  const v: Object | undefined = sv(g, key);
  if (v === undefined || v === null) {
    return undefined;
  }
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  const s: string = text(v);
  if (s === 'true' || s === 'false') {
    return s === 'true';
  }
  return undefined;
}

/** 解析 JSON 字符串/对象；失败返回 undefined。 */
export function parseObj(v: Object | undefined | null): Record<string, Object> | undefined {
  if (v === undefined || v === null) {
    return undefined;
  }
  if (typeof v === 'object') {
    if (Array.isArray(v)) {
      return undefined;
    }
    return v as Record<string, Object>;
  }
  const s: string = `${v}`.trim();
  if (!s.startsWith('{')) {
    return undefined;
  }
  try {
    const o: Record<string, Object> = JSON.parse(s) as Record<string, Object>;
    return o;
  } catch (e) {
    return undefined;
  }
}

function clockOf(minutes: number): string {
  let m: number = Math.floor(minutes);
  if (!Number.isFinite(m) || m < 0) {
    m = 0;
  }
  m = m % 1440;
  const h: number = Math.floor(m / 60);
  const mm: number = m % 60;
  return `${h < 10 ? '0' + h : '' + h}:${mm < 10 ? '0' + mm : '' + mm}`;
}

function mapDigestTimes(v: Object | undefined | null): string {
  if (v === undefined || v === null) {
    return '';
  }
  const raw: string = text(v).trim();
  if (raw === '') {
    return '';
  }
  const parts: string[] = raw.replace(/[，;；]/g, ',').split(',');
  const mins: number[] = [];
  for (let i = 0; i < parts.length; i++) {
    const t: string = parts[i].trim();
    if (t === '') {
      continue;
    }
    let m: number = -1;
    if (t.indexOf(':') >= 0) {
      const hm: string[] = t.split(':');
      if (hm.length === 2) {
        const h: number = Number(hm[0]);
        const mm: number = Number(hm[1]);
        if (Number.isFinite(h) && Number.isFinite(mm) && h >= 0 && h <= 23 && mm >= 0 && mm <= 59) {
          m = Math.floor(h) * 60 + Math.floor(mm);
        }
      }
    } else {
      const n: number = Number(t);
      if (Number.isFinite(n)) {
        m = Math.floor(n);
      }
    }
    if (m >= 0 && m <= 1439 && mins.indexOf(m) < 0) {
      mins.push(m);
    }
  }
  mins.sort((a: number, b: number) => a - b);
  const out: string[] = [];
  for (let i = 0; i < mins.length; i++) {
    out.push(clockOf(mins[i]));
  }
  return out.join(',');
}

/** 原版设置 → 鸿蒙 taosheng_settings prefs。只翻译确实有对应项的键。 */
export function mapSettings(settings: Record<string, Object>): Record<string, Object> {
  const out: Record<string, Object> = {};
  const ui: Record<string, Object> = group(settings, 'ui');
  const theme: string = sStr(ui, 'theme', '');
  if (theme === 'Light' || theme === 'Dark' || theme === 'System') {
    out['theme'] = theme;
  }

  const quick: Record<string, Object> = group(settings, 'quick_prefs');
  const pauseQuick: number | undefined = sNum(quick, 'pauseMinutes');
  if (pauseQuick !== undefined && pauseQuick >= 1 && pauseQuick <= 60) {
    out['pauseMin'] = Math.floor(pauseQuick);
  }

  const digest: Record<string, Object> = group(settings, 'digest');
  const dPause: number | undefined = sNum(digest, 'pauseMinutes');
  if (dPause !== undefined && dPause >= 3 && dPause <= 60) {
    out['digestPauseMin'] = Math.floor(dPause);
  }
  const dMax: number | undefined = sNum(digest, 'maxWaitMinutes');
  if (dMax !== undefined && dMax >= 15 && dMax <= 240) {
    out['digestMaxWaitMin'] = Math.floor(dMax);
  }
  const dInterval: number | undefined = sNum(digest, 'interval');
  if (dInterval !== undefined && dInterval >= 5 && dInterval <= 240) {
    out['autoDigestIntervalMin'] = Math.floor(dInterval);
  }
  const dDeep: boolean | undefined = sBool(digest, 'deepThinking');
  if (dDeep !== undefined) {
    out['digestDeepThinking'] = dDeep;
  }
  const dSit: boolean | undefined = sBool(digest, 'includeSituation');
  if (dSit !== undefined) {
    out['includeSituation'] = dSit;
  }
  const dFail: boolean | undefined = sBool(digest, 'failoverEnabled');
  if (dFail !== undefined) {
    out['digestFailover'] = dFail;
  }
  const dMode: string = sStr(digest, 'digestMode', '');
  if (dMode === 'Interval') {
    out['autoDigestMode'] = 'interval';
  } else if (dMode === 'TimePoints') {
    out['autoDigestMode'] = 'time';
    const dTimes: string = mapDigestTimes(sv(digest, 'timePoints'));
    if (dTimes !== '') {
      out['autoDigestTimes'] = dTimes;
    }
  }

  const tr: Record<string, Object> = group(settings, 'transcribe');
  const playback = sStr(tr, 'playbackMode', '');
  if (['NoRecord', 'Skip', 'Transcribe', 'Digest'].includes(playback)) {
    out['playbackMode'] = playback;
  } else if (!playback) {
    const skip = sBool(tr, 'skipPlayback');
    const keep = sBool(tr, 'includePlaybackDigest');
    if (skip !== undefined || keep !== undefined) {
      out['playbackMode'] = keep ? 'Digest' : skip === false ? 'Transcribe' : 'Skip';
    }
  }
  const src: string = sStr(tr, 'source', '');
  if (src.toLowerCase() === 'local') out['asrSource'] = 'local';
  const lang = sStr(tr, 'localLanguage', '');
  if (['auto', 'zh', 'yue', 'en', 'ja', 'ko'].includes(lang)) out['localLang'] = lang;
  const tint: number | undefined = sNum(tr, 'interval');
  if (tint !== undefined && tint >= 5 && tint <= 240) {
    out['asrIntervalMin'] = Math.floor(tint);
  }
  const trt: boolean | undefined = sBool(tr, 'realtime');
  if (trt !== undefined) {
    out['asrRealtime'] = trt;
  }
  const useCustom = sBool(tr, 'useLocal.Custom');
  if (useCustom !== undefined) out['customUseLocal'] = useCustom;
  const useDoubao = sBool(tr, 'useLocal.Doubao');
  if (useDoubao !== undefined) out['doubaoUseLocal'] = useDoubao;
  const twifi: boolean | undefined = sBool(tr, 'wifi');
  if (twifi !== undefined) {
    out['asrWifiOnly'] = twifi;
  }
  const night: Record<string, Object> = group(settings, 'night');
  let ns: Record<string, Object> | undefined = parseObj(sv(night, 'settings'));
  if (ns === undefined) {
    ns = night;
  }
  const nEnabled: boolean | undefined = sBool(ns, 'enabled');
  if (nEnabled !== undefined) {
    // 原版 night.enabled 是「夜间记录」总开关；鸿蒙对应 autoSleep（nightAuto 是「按时段自动 / 自己设」）。
    out['autoSleep'] = nEnabled;
  }
  const nFull: boolean | undefined = sBool(ns, 'fullNight');
  if (nFull !== undefined) {
    out['nightFullNight'] = nFull;
  }
  const nStart: number | undefined = sNum(ns, 'windowStartMinute');
  if (nStart !== undefined && nStart >= 0 && nStart <= 1439) {
    out['nightStartMin'] = Math.floor(nStart);
  }
  const nEnd: number | undefined = sNum(ns, 'windowEndMinute');
  if (nEnd !== undefined && nEnd >= 0 && nEnd <= 1439) {
    out['nightEndMin'] = Math.floor(nEnd);
  }
  // 原版 windows[] 是权威值：night 窗口带 auto/起止，nap 窗口带 enabled/起止，其余归自定义补觉段。
  const winsRaw: Object | undefined = sv(ns, 'windows');
  if (winsRaw !== undefined && winsRaw !== null && Array.isArray(winsRaw)) {
    const wins: Record<string, Object>[] = winsRaw as Record<string, Object>[];
    const extra: Record<string, Object>[] = [];
    for (let i = 0; i < wins.length; i++) {
      const w: Record<string, Object> = wins[i];
      if (w === undefined || w === null) {
        continue;
      }
      const kind: string = sStr(w, 'kind', '');
      const wid: string = sStr(w, 'id', '');
      const wEnabled: boolean | undefined = sBool(w, 'enabled');
      const wAuto: boolean | undefined = sBool(w, 'auto');
      const wStart: number | undefined = sNum(w, 'startMinute');
      const wEnd: number | undefined = sNum(w, 'endMinute');
      if (kind === 'Night' || wid === 'night') {
        out['nightAuto'] = wAuto !== undefined ? wAuto : false;
        if (wStart !== undefined && wStart >= 0 && wStart <= 1439) {
          out['nightStartMin'] = Math.floor(wStart);
        }
        if (wEnd !== undefined && wEnd >= 0 && wEnd <= 1439) {
          out['nightEndMin'] = Math.floor(wEnd);
        }
      } else if (kind === 'Nap' || wid === 'nap') {
        if (wEnabled !== undefined) {
          out['nightNap'] = wEnabled;
        }
        if (wStart !== undefined && wStart >= 0 && wStart <= 1439) {
          out['nightNapStartMin'] = Math.floor(wStart);
        }
        if (wEnd !== undefined && wEnd >= 0 && wEnd <= 1439) {
          out['nightNapEndMin'] = Math.floor(wEnd);
        }
      } else if (extra.length < 3) {
        const ex: Record<string, Object> = {};
        const wName: string = sStr(w, 'name', '').trim();
        ex['id'] = wid !== '' ? wid : `custom-${extra.length + 1}`;
        ex['name'] = wName !== '' ? wName : `补觉 ${extra.length + 1}`;
        ex['enabled'] = wEnabled !== undefined ? wEnabled : true;
        ex['startMinute'] = wStart !== undefined && wStart >= 0 && wStart <= 1439 ? Math.floor(wStart) : 8 * 60;
        ex['endMinute'] = wEnd !== undefined && wEnd >= 0 && wEnd <= 1439 ? Math.floor(wEnd) : 16 * 60;
        extra.push(ex);
      }
    }
    if (extra.length > 0) {
      out['nightCustomWindows'] = JSON.stringify(extra);
    }
  }
  const nRoom: boolean | undefined = sBool(ns, 'sharedRoom');
  if (nRoom !== undefined) {
    out['nightSharedRoom'] = nRoom;
  }
  const nInPush: boolean | undefined = sBool(ns, 'includeInPush');
  if (nInPush !== undefined) {
    out['nightIncludeInPush'] = nInPush;
  }
  const nLow: boolean | undefined = sBool(ns, 'lowBatteryReminder');
  if (nLow !== undefined) {
    out['nightLowBatteryReminder'] = nLow;
  }
  const nWeekly: boolean | undefined = sBool(ns, 'weeklyReport');
  if (nWeekly !== undefined) {
    out['nightWeeklyReport'] = nWeekly;
  }
  const nDream: boolean | undefined = sBool(ns, 'dreamPrompt');
  if (nDream !== undefined) {
    out['nightDreamPrompt'] = nDream;
  }
  const nModel: boolean | undefined = sBool(ns, 'personalModel');
  if (nModel !== undefined) {
    out['nightPersonalModel'] = nModel;
  }
  const nBreak: boolean | undefined = sBool(ns, 'breakReminder');
  if (nBreak !== undefined) {
    out['breakReminder'] = nBreak;
  }

  const review: Record<string, Object> = group(settings, 'review');
  const revAt = sNum(review, 'dailyAtMinutes');
  if (revAt !== undefined && revAt >= 0 && revAt <= 1439) out['autoDiaryAt'] = clockOf(revAt);
  const notify = sBool(review, 'pushEnabled');
  if (notify !== undefined) out['reviewNotify'] = notify;
  return out;
}

/** 原版整理指令 digest.userRules → 鸿蒙 files/digest_rules.txt 文本（无规则返回空串）。 */
export function mapDigestRules(settings: Record<string, Object>): string {
  const digest: Record<string, Object> = group(settings, 'digest');
  return sStr(digest, 'userRules', '').trim().substring(0, 500);
}

/** 原版 transcribe.originalRetentionDays → 鸿蒙 files/retention.json（字段缺失返回空串）。 */
export function mapRetention(settings: Record<string, Object>): string {
  const tr: Record<string, Object> = group(settings, 'transcribe');
  const daysNum: number | undefined = sNum(tr, 'originalRetentionDays');
  if (daysNum === undefined) {
    return '';
  }
  let days: number = Math.floor(daysNum);
  if (days < 0) {
    days = 0;
  }
  if (days > 365) {
    days = 365;
  }
  let keep: boolean | undefined = sBool(tr, 'originalKeepStarred');
  if (keep === undefined) {
    keep = sBool(tr, 'keepStarred');
  }
  const p: Record<string, Object> = {};
  p['days'] = days;
  p['lastMs'] = 0;
  p['keepStarred'] = keep !== undefined ? keep : true;
  p['lastNote'] = '';
  p['lastText'] = '';
  p['lastAt'] = 0;
  return JSON.stringify(p);
}

/**
 * 原版 env-sound 偏好 → 鸿蒙 files/env-sound.json（组缺失返回空串）。
 * 旧版 MarkMedia 在原版迁移口径里归为 Keep；SkipTranscribe/NoDigest 原样保留。
 */
export function mapEnvSound(settings: Record<string, Object>): string {
  const g: Record<string, Object> = group(settings, 'env-sound');
  if (Object.keys(g).length === 0) {
    return '';
  }
  const enabled: boolean = sBool(g, 'enabled') === true;
  const mediaRaw: string = sStr(g, 'media', '');
  const media: string = mediaRaw === 'SkipTranscribe' || mediaRaw === 'NoDigest' ? mediaRaw : 'Keep';
  const atNum: number | undefined = sNum(g, 'enabledAt');
  const enabledAt: number = atNum !== undefined && atNum > 0 ? Math.floor(atNum) : 0;
  const tags: boolean | undefined = sBool(g, 'tags');
  const special: boolean | undefined = sBool(g, 'specialSounds');
  const showIn: boolean | undefined = sBool(g, 'showInSummaries');
  const out: Record<string, Object> = {};
  out['enabled'] = enabled;
  out['enabledAt'] = enabledAt;
  out['media'] = media;
  out['tags'] = tags !== undefined ? tags : true;
  out['specialSounds'] = special !== undefined ? special : true;
  out['showInSummaries'] = showIn !== undefined ? showIn : true;
  return JSON.stringify(out);
}
export function mapMarks(settings: Values): string {
  const marks = group(settings, 'marks');
  const before = sNum(marks, 'beforeMillis');
  const after = sNum(marks, 'afterMillis');
  if (before === undefined && after === undefined) return '';
  const prefs: Record<string, Object> = {
    'beforeMs': before && before >= 30000 && before <= 600000 ? Math.floor(before) : 120000,
    'afterMs': after && after >= 30000 && after <= 600000 ? Math.floor(after) : 60000
  };
  return JSON.stringify(prefs);
}

export interface ConvertedSecrets {
  providersJson: string;
  hotwordsJson: string;
  secretCount: number;
}

export function buildSecrets(settings: Values, secrets: Values): ConvertedSecrets {
  const tr = group(settings, 'transcribe');
  const provider = group(settings, 'llm-providers');
  const items = restoreProviders(sStr(provider, 'saved'), sStr(provider, 'activeId'), rec(secrets['digest-secrets']));
  let providersJson = '';
  if (items.length > 0) {
    const doc: Record<string, Object> = { 'primary': items[0].id, 'items': items };
    providersJson = JSON.stringify(doc);
  }
  const hotRaw: Object | undefined = sv(tr, 'hotwords');
  let hotJson: string = '';
  if (hotRaw !== undefined && hotRaw !== null) {
    try {
      if (typeof hotRaw === 'string') {
        const a: Object[] = JSON.parse(hotRaw) as Object[];
        if (Array.isArray(a) && a.length > 0) {
          const words: string[] = [];
          for (let i = 0; i < a.length; i++) {
            const w: string = text(a[i]).trim();
            if (w !== '' && words.indexOf(w) < 0) {
              words.push(w);
            }
          }
          if (words.length > 0) {
            const hf: Record<string, Object> = {};
            hf['words'] = words;
            hotJson = JSON.stringify(hf);
          }
        }
      }
    } catch (e) {
      // 热词格式异常忽略
    }
  }
  return {
    providersJson: providersJson,
    hotwordsJson: hotJson,
    secretCount: items.length,
  };
}
