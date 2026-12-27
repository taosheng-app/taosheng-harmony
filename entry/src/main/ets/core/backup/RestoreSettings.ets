import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { STORE_NAME } from '../Settings';
import { AtomicFile } from '../AtomicFile';

/**
 * 恢复提交后必须归零的「整理」运行水位（键名与 Settings.ets KEY_* 对齐）：
 * 恢复换了数据，整理进度/防重签名不能沿用旧值。
 * lastBackupAt 不在这里：它是「当前数据最后一次成功备份时间」的事实，不是进度；
 * 归零会让设置体检误报“备份没成功”，也让跨天补备逻辑（要求 >0）永远不触发。
 * 该值在 importSettings 中按来源包 manifest.createdAt 回填。
 */
const WATERMARK_RESET: Record<string, string | number> = {
  'autoDigestLast': '',
  'autoDigestLastAt': 0,
  'autoDigestLastSig': '',
  'digestSched.interval.lastAttempt': 0,
  'digestSched.interval.lastSuccess': 0,
  'digestSched.interval.failure': 'none',
  'digestSched.interval.failures': 0,
  'digestSched.time.lastAttempt': 0,
  'digestSched.time.lastSuccess': 0,
  'digestSched.time.failure': 'none',
  'digestSched.time.failures': 0,
  'digestSched.timedGeneration': '',
  'digestSched.timedSince': 0,
  'digestSched.deferredIds': '[]',
};

interface SettingsImportDoc {
  app?: string;
  kind?: string;
  scope?: string;
  exportedAt?: number;
  prefs?: Record<string, Object>;
}

interface SettingsUndo {
  before: Record<string, Object>;
  absent: string[];
}

// Device consent and live schedules never follow an archive onto a different
// installation. Also honor this for old native backups with raw preferences.
const LOCAL_KEYS = new Set<string>([
  'backupPassphrase', 'backupPassRef', 'backupEnabledAt', 'lastBackupAt', 'autoBackupV2', 'cloudBackupV1', 'lastCloudBackupAt', 'cloudBackupKeep', 'autoPush', 'pushChannel',
  'autoStart', 'autoSleep', 'nightAuto', 'autoDiary', 'diaryCloudSync', 'diarySyncFrom', 'diarySyncSince', 'reviewSince', 'autoDigest', 'autoDigestTimer',
  'locationOn', 'locationLookup', 'playbackMode', 'asrSource', 'asrRealtime', 'asrSendHotwords', 'asrNextFlushAt',
  'asrApi', 'asrUrlMode', 'doubaoFallback', 'onboarded', 'onboardStep', 'startChecklistDismissed',
  'classModeUntil', 'nightPersonalReady', '__proto__', 'prototype', 'constructor'
]);

function primitive(v: Object): boolean {
  return typeof v === 'string' || typeof v === 'boolean' || (typeof v === 'number' && Number.isFinite(v));
}

function put(prefs: preferences.Preferences, values: Record<string, Object>): void {
  for (const key of Object.keys(values)) {
    const v = values[key];
    if (typeof v === 'string') prefs.putSync(key, v as string);
    else if (typeof v === 'number') prefs.putSync(key, v as number);
    else if (typeof v === 'boolean') prefs.putSync(key, v as boolean);
  }
}

export class RestoreSettings {
  static async apply(ctx: common.Context, path: string, pkgAt: number, dir: string): Promise<void> {
    const doc = JSON.parse(fileIo.readTextSync(path)) as SettingsImportDoc;
    const prefs = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    const src: Record<string, Object> = doc.prefs === undefined ? {} : doc.prefs;
    const updates: Record<string, Object> = {};
    for (const key of Object.keys(src)) {
      if (LOCAL_KEYS.has(key) || key.startsWith('digestSched.') || !primitive(src[key])) continue;
      updates[key] = src[key];
    }
    for (const key of Object.keys(WATERMARK_RESET)) updates[key] = WATERMARK_RESET[key];
    if (pkgAt > 0) updates['lastBackupAt'] = pkgAt;

    const all = prefs.getAllSync() as Record<string, Object>;
    const undo: SettingsUndo = { before: {}, absent: [] };
    for (const key of Object.keys(updates)) {
      if (!prefs.hasSync(key)) {
        undo.absent.push(key);
      } else {
        const old = all[key];
        if (!primitive(old)) throw new Error('restore_unsupported_setting');
        undo.before[key] = old;
      }
    }
    const root = dir + '/original';
    if (!fileIo.accessSync(root)) fileIo.mkdirSync(root, true);
    AtomicFile.writeText(root + '/prefs.json', JSON.stringify(undo));
    put(prefs, updates);
    await prefs.flush();
  }

  static async rollback(ctx: common.Context, dir: string): Promise<void> {
    const path = dir + '/original/prefs.json';
    if (!fileIo.accessSync(path)) return;
    const undo = JSON.parse(fileIo.readTextSync(path)) as SettingsUndo;
    const prefs = preferences.getPreferencesSync(ctx, { name: STORE_NAME });
    put(prefs, undo.before);
    for (const key of undo.absent) {
      if (prefs.hasSync(key)) prefs.deleteSync(key);
    }
    await prefs.flush();
  }
}
