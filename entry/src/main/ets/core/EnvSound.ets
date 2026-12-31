import { EnvPages } from './EnvPages';
import { DecodedClip } from './WavWindow';
import { AtomicFile } from './AtomicFile';
import { Access, Feature } from './access/Access';
/**
 * 环境声音：设置持久化、转写前分析、标记段找回/纠错、事件/节奏/卡片展示聚合。
 * 对齐原版 v0.8.12 app.resound.envsound（EnvSoundRules / EnvSoundAnalysis / LocalEnvSoundRepository /
 * EnvSoundStoreRepository / EnvSoundQueryRules / EnvSoundPresentation）。
 *
 * 边界：
 * - 只在手机本地跑；Tiny 直接读取包内资源，旧模型在需要时写入沙箱；
 * - 只在转写前对已录下的人声段判断一次，不改变录音/VAD 逻辑；
 * - 跳过 / 暂不整理只作用于环境音判断，不改写转写正文、不把标签写进整理提示词；
 * - 手机外放为主的片段归「外放声音」管，这里只标不拦。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util, worker } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { MessageEvents, ErrorEvent } from '@kit.ArkTS';
import {
  ENV_MEDIA_KEEP, ENV_MEDIA_NODIGEST, ENV_MEDIA_SKIP, ENV_RATE, ENV_VERDICT_KEEP, ENV_VERDICT_MEDIA,
  ENV_VERDICT_SKIPPABLE, ENV_BACKGROUND, TinyScene, EnvWindow, EnvDecision, EnvSoundRules, EnvSoundSettings,
} from './EnvSoundRules';
import { PendingJob, SegmentStore, TranscriptRow } from './SegmentStore';
import { PlaybackStore } from './PlaybackStore';
import { clipPolicy } from './playback/ClipPolicy';

const TAG: string = 'TAOSHENG';
const DOMAIN: number = 0x0001;

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export function envDayOf(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function dayBounds(day: string): number[] {
  const y: number = parseInt(day.substring(0, 4), 10);
  const m: number = parseInt(day.substring(5, 7), 10);
  const d: number = parseInt(day.substring(8, 10), 10);
  const from: number = new Date(y, m - 1, d, 0, 0, 0, 0).getTime();
  const to: number = new Date(y, m - 1, d + 1, 0, 0, 0, 0).getTime();
  return [from, to];
}

export const ENV_MODEL_FILE: string = 'model.int8.onnx';
export const ENV_LABELS_FILE: string = 'class_labels_indices.csv';
export const ENV_SESSION_FILE: string = 'session.conf';
export const ENV_MODEL_SIZE: number = 27038066;
export const ENV_LABELS_SIZE: number = 14675;
export const ENV_MODEL_SHA256: string = '69304b8a1b96bbe6b7d16c24079f0732c65faf3568a14cb82a8238c709afe76c';
export const ENV_LABELS_SHA256: string = 'cdd1049833c4b86127c2773ac0d14a2754b6a6d0d1798002ed5c66e699708429';
export const ENV_MODEL_DIR_NAME: string = 'zipformer-small-2024-04-15';

export const ENV_MODEL_NOT_DOWNLOADED: string = 'NotDownloaded';
export const ENV_MODEL_DOWNLOADING: string = 'Downloading';
export const ENV_MODEL_READY: string = 'Ready';
export const ENV_MODEL_FAILED: string = 'Failed';

export interface EnvEvidence {
  tiny?: TinyScene;
  /** Tiny 只包含实际计算过的类别，旧模型沿用完整分数。 */
  whole: Record<string, number>;
  /** 间隙分数；gapFailed 或样本不足时为空对象。 */
  gaps: Record<string, number>;
  availableGapSamples: number;
  usedGapSamples: number;
  gapFailed: boolean;
}

interface EventBounds {
  start: number;
  end: number;
  labelEnd: number;
}

export interface EnvRow {
  tiny?: TinyScene;
  segmentId: string;
  day: string;
  startAt: number;
  endAt: number;
  path: string;
  verdict: string;
  reason: string;
  tags: string[];
  sounds: string[];
  /** 全量紧凑分数（0.001..1，三位小数）；不写入摘要/提示词。 */
  whole: Record<string, number>;
  gaps: Record<string, number>;
  availableGapSamples: number;
  usedGapSamples: number;
  gapFailed: boolean;
  skipped: boolean;
  hold: boolean;
  markMedia: boolean;
  restored: boolean;
  reportedWrong: boolean;
  elapsedMs: number;
}

export interface EnvPreResult {
  clip?: DecodedClip;
  skip: boolean;
  hold: boolean;
  verdict: string;
  reason: string;
  tags: string[];
  sounds: string[];
}

export interface EnvFlagged {
  row: EnvRow;
  audioAvailable: boolean;
  untranscribed: boolean;
}

export interface EnvStats {
  days: number;
  marked: number;
  restored: number;
  reportedWrong: number;
  savedMinutes: number;
}

export interface EnvHourSound {
  hour: number;
  tag: string;
  sounds: string[];
  speechMinutes: number;
  tagMs: Record<string, number>;
}

export interface EnvSpan {
  tag: string;
  from: number;
  to: number;
  ms: number;
}

export interface EventSounds {
  eventId: string;
  tags: string[];
  sounds: string[];
  media: boolean;
}

export interface EventLike {
  from: number;
  to: number;
}

export interface WorkerAnalyzeResult {
  clip?: DecodedClip;
  durationMs?: number;
  ok: boolean;
  err: string;
  evidence: EnvEvidence;
  me: boolean;
  ms: number;
  decodeMs: number;
  wholeMs: number;
  meMs: number;
  gapMs: number;
  gapInferMs: number;
}

interface WorkerReply {
  tinyReady?: boolean;
  msgType: string;
  ok?: boolean;
  progress?: number;
  err?: string;
  id?: string;
  result?: WorkerAnalyzeResult;
}

export class EnvSound {
  private static ctx: common.Context | undefined = undefined;
  private static inited: boolean = false;
  private static settings: EnvSoundSettings = EnvSoundRules.defaultSettings();
  private static rows: EnvRow[] = [];
  private static rowsLoaded: boolean = false;
  private static pages?: EnvPages;
  /** rows 的 endAt 前缀最大值：按 startAt 升序后二分定位第一个可能与区间相交的行，避免每件事扫全量 3 万+ 行。 */
  private static rowMaxEnd: number[] = [];
  private static bySegment: Map<string, EnvRow> = new Map<string, EnvRow>();
  private static duplicates: Map<string, EnvRow[]> = new Map<string, EnvRow[]>();
  private static modelState: string = ENV_MODEL_NOT_DOWNLOADED;
  private static modelProgress: number = 0;
  private static modelMsg: string = '';
  private static prepareWait: ((ok: boolean) => void) | undefined = undefined;
  private static prepareBusy: boolean = false;
  private static tinyReady: boolean = false;
  private static w: worker.ThreadWorker | undefined = undefined;
  private static analyzeSeq: number = 0;
  private static analyzeWait: Map<string, (r: WorkerAnalyzeResult) => void> =
    new Map<string, (r: WorkerAnalyzeResult) => void>();

  static settingsPath(ctx: common.Context): string {
    return `${ctx.filesDir}/env-sound.json`;
  }

  static rowsPath(ctx: common.Context): string {
    return `${ctx.filesDir}/env_sounds.jsonl`;
  }

  static modelDir(ctx: common.Context): string {
    return `${ctx.filesDir}/env-sound/${ENV_MODEL_DIR_NAME}`;
  }

  private static readText(path: string): string {
    try {
      if (!fileIo.accessSync(path)) {
        return '';
      }
      const st = fileIo.statSync(path);
      if (st.size <= 0) {
        return '';
      }
      const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      fileIo.readSync(f.fd, buf);
      fileIo.closeSync(f);
      return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
    } catch (e) {
      log('env_read_error', `${e}`);
      return '';
    }
  }

  private static writeText(path: string, text: string): boolean {
    let f: fileIo.File | undefined = undefined;
    try {
      f = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(f.fd, text);
      fileIo.fsyncSync(f.fd);
      fileIo.closeSync(f);
      return true;
    } catch (e) {
      log('env_write_error', `${path}:${e}`);
      try {
        if (f !== undefined) {
          fileIo.closeSync(f);
        }
      } catch (e2) {
      }
      return false;
    }
  }

  private static normalizeSettings(s: EnvSoundSettings | undefined): EnvSoundSettings {
    const d: EnvSoundSettings = EnvSoundRules.defaultSettings();
    if (s === undefined || s === null) {
      return d;
    }
    d.enabled = s.enabled === true;
    d.enabledAt = typeof s.enabledAt === 'number' && isFinite(s.enabledAt) && s.enabledAt > 0 ? s.enabledAt : 0;
    d.media = s.media === ENV_MEDIA_SKIP || s.media === ENV_MEDIA_NODIGEST || s.media === ENV_MEDIA_KEEP
      ? s.media : ENV_MEDIA_KEEP;
    d.tags = s.tags !== false;
    d.specialSounds = s.specialSounds !== false;
    d.showInSummaries = s.showInSummaries !== false;
    if (d.enabled && d.enabledAt <= 0) {
      d.enabledAt = Date.now();
    }
    return d;
  }

  private static loadSettingsDisk(ctx: common.Context): void {
    const raw: string = EnvSound.readText(EnvSound.settingsPath(ctx));
    if (raw === '') {
      EnvSound.settings = EnvSoundRules.defaultSettings();
      return;
    }
    try {
      const s: EnvSoundSettings = JSON.parse(raw) as EnvSoundSettings;
      EnvSound.settings = EnvSound.normalizeSettings(s);
    } catch (e) {
      log('env_settings_parse_error', `${e}`);
      EnvSound.settings = EnvSoundRules.defaultSettings();
    }
  }

  private static saveSettingsDisk(ctx: common.Context): boolean {
    return EnvSound.writeText(EnvSound.settingsPath(ctx), JSON.stringify(EnvSound.settings));
  }

  private static normalizeRow(r: EnvRow): EnvRow {
    const out: EnvRow = r;
    if (out.day === undefined || out.day === '') {
      out.day = envDayOf(out.startAt);
    }
    if (out.tags === undefined) {
      out.tags = [];
    }
    if (out.sounds === undefined) {
      out.sounds = [];
    }
    if (out.whole === undefined) {
      out.whole = {};
    }
    if (out.gaps === undefined) {
      out.gaps = {};
    }
    if (typeof out.availableGapSamples !== 'number') {
      out.availableGapSamples = 0;
    }
    if (typeof out.usedGapSamples !== 'number') {
      out.usedGapSamples = 0;
    }
    if (typeof out.gapFailed !== 'boolean') {
      out.gapFailed = false;
    }
    if (typeof out.elapsedMs !== 'number') {
      out.elapsedMs = 0;
    }
    return out;
  }

  private static clearRows(): void {
    EnvSound.rows = [];
    EnvSound.rebuildRowIndex();
    EnvSound.pages = undefined;
    EnvSound.rowsLoaded = false;
  }

  /** 设置和模型预热不读历史。大文件只在查询时取相交的页，旧格式或缓存异常时沿用完整读取。 */
  private static selectRows(ctx: common.Context, from: number, to: number, ids?: string[]): void {
    try {
      if (!EnvSound.rowsLoaded) {
        EnvSound.clearRows();
        const path = EnvSound.rowsPath(ctx);
        if (!ctx.cacheDir || fileIo.accessSync(path + '.bak') || !fileIo.accessSync(path) ||
          fileIo.statSync(path).size < 512 * 1024) {
          EnvSound.loadRows(ctx);
          return;
        }
        EnvSound.pages = new EnvPages(path, ctx.cacheDir);
        EnvSound.rowsLoaded = true;
      }
      const pages = EnvSound.pages;
      if (!pages) return;
      let missing = pages.missing(from, to, ids);
      if (!missing.length) return;
      // 不让连续浏览旧日期逐渐变成全量常驻；一个查询需要的跨天页一起保留。
      if (EnvSound.rows.length >= 4096) {
        EnvSound.rows = [];
        pages.reset();
        missing = pages.missing(from, to, ids);
      }
      const rows = pages.load(missing);
      for (const row of rows) EnvSound.rows.push(EnvSound.normalizeRow(row));
      EnvSound.rows.sort((a: EnvRow, b: EnvRow) => a.startAt - b.startAt);
      EnvSound.rebuildRowIndex();
    } catch (_) {
      EnvSound.clearRows();
      EnvSound.loadRows(ctx);
    }
  }

  /** 显式读取完整历史，仅供诊断、纠错和小文件使用。 */
  static loadRows(ctx: common.Context): EnvRow[] {
    if (EnvSound.rowsLoaded && !EnvSound.pages && EnvSound.ctx === ctx) {
      return EnvSound.rows;
    }
    EnvSound.clearRows();
    const path = EnvSound.rowsPath(ctx);
    let raw = '';
    try {
      raw = AtomicFile.readText(path);
      if (fileIo.accessSync(path + '.bak') || (!raw && fileIo.accessSync(path) && fileIo.statSync(path).size > 0)) {
        throw new Error('env_rows_unreadable');
      }
    } catch (_) {
      EnvSound.rowsLoaded = false;
      log('env_rows_unreadable', 1);
      return [];
    }
    EnvSound.rows = [];
    if (raw !== '') {
      const lines: string[] = raw.split('\n');
      for (let i = 0; i < lines.length; i++) {
        const ln: string = lines[i].trim();
        if (ln === '') {
          continue;
        }
        try {
          const r: EnvRow = EnvSound.normalizeRow(JSON.parse(ln) as EnvRow);
          if (r.segmentId !== undefined && r.segmentId !== '' && typeof r.startAt === 'number') {
            EnvSound.rows.push(r);
          }
        } catch (e) {
          log('env_row_parse_error', `${i}:${e}`);
        }
      }
    }
    // segmentId 不保证数值序（字符串 id），按开始时间排即可
    EnvSound.rows.sort((a: EnvRow, b: EnvRow) => a.startAt - b.startAt);
    EnvSound.rebuildRowIndex();
    EnvSound.rowsLoaded = true;
    return EnvSound.rows;
  }

  // 老文件可能有重复段。原话取开始最早的一行，整理时保留任一行拦截即生效的语义。
  private static indexSegment(row: EnvRow): void {
    const first = EnvSound.bySegment.get(row.segmentId);
    if (!first) {
      EnvSound.bySegment.set(row.segmentId, row);
      return;
    }
    const matches = EnvSound.duplicates.get(row.segmentId) ?? [first];
    matches.push(row);
    EnvSound.duplicates.set(row.segmentId, matches);
    if (row.startAt < first.startAt) EnvSound.bySegment.set(row.segmentId, row);
  }

  private static rebuildRowIndex(): void {
    EnvSound.bySegment.clear();
    EnvSound.duplicates.clear();
    EnvSound.rowMaxEnd = [];
    let mx: number = -1;
    for (const row of EnvSound.rows) {
      if (row.endAt > mx) mx = row.endAt;
      EnvSound.rowMaxEnd.push(mx);
      EnvSound.indexSegment(row);
    }
  }

  private static firstStartingAt(t: number, afterEqual: boolean = false): number {
    let lo = 0;
    let hi = EnvSound.rows.length;
    while (lo < hi) {
      const mid = Math.floor((lo + hi) / 2);
      const start = EnvSound.rows[mid].startAt;
      if (start < t || (afterEqual && start === t)) lo = mid + 1;
      else hi = mid;
    }
    return lo;
  }

  private static insertRow(row: EnvRow): void {
    const rows = EnvSound.rows;
    const ends = EnvSound.rowMaxEnd;
    const n = rows.length;
    EnvSound.indexSegment(row);
    if (!n || row.startAt >= rows[n - 1].startAt) {
      rows.push(row);
      ends.push(Math.max(n ? ends[n - 1] : -1, row.endAt));
      return;
    }
    // 补录按同起点的最后一行插入，后方前缀重新追平时即可停止。
    const pos = EnvSound.firstStartingAt(row.startAt, true);
    const mx = Math.max(pos ? ends[pos - 1] : -1, row.endAt);
    rows.splice(pos, 0, row);
    ends.splice(pos, 0, mx);
    for (let i = pos + 1; i < ends.length && ends[i] < mx; i++) ends[i] = mx;
  }

  /** 第一行下标 i，使 rows[i].endAt > t 可能成立（之前所有行的 endAt 都 ≤ t）。 */
  private static firstRowEndingAfter(t: number): number {
    let lo: number = 0;
    let hi: number = EnvSound.rowMaxEnd.length - 1;
    let ans: number = EnvSound.rows.length;
    while (lo <= hi) {
      const mid: number = Math.floor((lo + hi) / 2);
      if (EnvSound.rowMaxEnd[mid] > t) {
        ans = mid;
        hi = mid - 1;
      } else {
        lo = mid + 1;
      }
    }
    return ans;
  }

  private static saveRowsDisk(ctx: common.Context): boolean {
    if (!EnvSound.rowsLoaded || EnvSound.pages) return false;
    const lines: string[] = [];
    for (let i = 0; i < EnvSound.rows.length; i++) {
      lines.push(JSON.stringify(EnvSound.rows[i]));
    }
    try {
      AtomicFile.writeText(EnvSound.rowsPath(ctx), lines.length > 0 ? lines.join('\n') + '\n' : '');
      return true;
    } catch (_) {
      return false;
    }
  }

  private static appendRowDisk(ctx: common.Context, row: EnvRow): void {
    try {
      AtomicFile.appendLine(EnvSound.rowsPath(ctx), JSON.stringify(row));
    } catch (_) {
      if (EnvSound.saveRowsDisk(ctx)) return;
      EnvSound.clearRows();
      throw new Error('pending_save_failed');
    }
    try {
      EnvSound.pages?.appended(row);
    } catch (_) {
      // 原文件已经落盘。下次从它重建，不重试追加同一段。
      EnvSound.clearRows();
    }
  }

  static init(ctx: common.Context): void {
    if (EnvSound.inited && EnvSound.ctx === ctx) {
      return;
    }
    EnvSound.ctx = ctx;
    EnvSound.tinyReady = false;
    EnvSound.inited = true;
    EnvSound.loadSettingsDisk(ctx);
    EnvSound.clearRows();
    EnvSound.checkModelFiles(ctx);
    log('env_init', `enabled=${EnvSound.settings.enabled ? 1 : 0},media=${EnvSound.settings.media},` +
      `model=${EnvSound.modelState}`);
  }

  /** 启动时若已开启，后台确认模型就绪（不阻塞 UI）。 */
  static warmup(ctx: common.Context): void {
    if (!Access.canUse(Feature.Environment)) return;
    EnvSound.init(ctx);
    if (EnvSound.settings.enabled) {
      EnvSound.ensureModel(ctx).catch((e: Error) => {
        log('env_warmup_error', e.message);
      });
    }
  }

  private static notify(rowsChanged: boolean): void {
    try {
      const seq: number = Number(AppStorage.get<number>('envSoundSeq') ?? 0) + 1;
      AppStorage.setOrCreate('envSoundSeq', seq);
      if (rowsChanged) {
        const dseq: number = Number(AppStorage.get<number>('envDataSeq') ?? 0) + 1;
        AppStorage.setOrCreate('envDataSeq', dseq);
      }
    } catch (e) {
    }
  }

  private static checkModelFiles(ctx: common.Context): boolean {
    if (EnvSound.tinyReady && EnvSound.w !== undefined) return true;
    const dir: string = EnvSound.modelDir(ctx);
    try {
      const mp: string = `${dir}/${ENV_MODEL_FILE}`;
      const lp: string = `${dir}/${ENV_LABELS_FILE}`;
      const cp: string = `${dir}/${ENV_SESSION_FILE}`;
      if (fileIo.accessSync(mp) && fileIo.accessSync(lp) && fileIo.accessSync(cp) &&
        fileIo.statSync(mp).size === ENV_MODEL_SIZE && fileIo.statSync(lp).size === ENV_LABELS_SIZE) {
        EnvSound.modelState = ENV_MODEL_READY;
        EnvSound.modelProgress = 1;
        return true;
      }
    } catch (e) {
      log('env_model_stat_error', `${e}`);
    }
    if (EnvSound.modelState === ENV_MODEL_READY) {
      EnvSound.modelState = ENV_MODEL_NOT_DOWNLOADED;
    }
    return false;
  }

  static getSettings(ctx?: common.Context): EnvSoundSettings {
    if (ctx !== undefined) {
      EnvSound.init(ctx);
    }
    return EnvSound.settings;
  }

  static model(): string {
    return EnvSound.modelState;
  }

  static modelPercent(): number {
    return EnvSound.modelProgress;
  }

  static modelMessage(): string {
    return EnvSound.modelMsg;
  }

  /** 首页/设置摘要，对齐原版 envSoundSummary()。 */
  static summary(ctx?: common.Context): string {
    if (ctx !== undefined) {
      EnvSound.init(ctx);
    }
    if (!EnvSound.settings.enabled) {
      return '未开启';
    }
    if (EnvSound.modelState === ENV_MODEL_READY) {
      return '已开启';
    }
    if (EnvSound.modelState === ENV_MODEL_FAILED) {
      return '模型准备失败';
    }
    if (EnvSound.modelState === ENV_MODEL_DOWNLOADING) {
      return '准备模型中';
    }
    return '已开启';
  }

  static update(ctx: common.Context, next: EnvSoundSettings): boolean {
    EnvSound.init(ctx);
    const wasOn: boolean = EnvSound.settings.enabled;
    const s: EnvSoundSettings = EnvSound.normalizeSettings(next);
    if (s.enabled && !wasOn) {
      s.enabledAt = Date.now();
    } else if (!s.enabled) {
      s.enabledAt = EnvSound.settings.enabledAt;
    } else {
      s.enabledAt = EnvSound.settings.enabledAt;
    }
    EnvSound.settings = s;
    const ok: boolean = EnvSound.saveSettingsDisk(ctx);
    log('env_settings_save', `enabled=${s.enabled ? 1 : 0},media=${s.media},tags=${s.tags ? 1 : 0},` +
      `sounds=${s.specialSounds ? 1 : 0},show=${s.showInSummaries ? 1 : 0},ok=${ok ? 1 : 0}`);
    EnvSound.notify(false);
    if (s.enabled) {
      EnvSound.ensureModel(ctx).catch((e: Error) => {
        log('env_prepare_error', e.message);
      });
    }
    return ok;
  }

  private static ensureWorker(): worker.ThreadWorker | undefined {
    if (EnvSound.w !== undefined) {
      return EnvSound.w;
    }
    try {
      const w: worker.ThreadWorker = new worker.ThreadWorker('entry/ets/workers/EnvSoundWorker.ets', {
        name: 'taosheng-envsound',
      });
      w.onmessage = (e: MessageEvents) => {
        EnvSound.onWorkerMessage(e.data as WorkerReply);
      };
      w.onerror = (err: ErrorEvent) => {
        const msg: string = err.message !== undefined ? err.message : 'worker 异常';
        log('env_worker_error', msg);
        EnvSound.finishPrepare(false, msg);
        const failRes: WorkerAnalyzeResult = {
          ok: false, err: msg,
          evidence: { whole: {}, gaps: {}, availableGapSamples: 0, usedGapSamples: 0, gapFailed: true },
          me: false, ms: 0, decodeMs: 0, wholeMs: 0, meMs: 0, gapMs: 0, gapInferMs: 0,
        };
        EnvSound.analyzeWait.forEach((resolve: (r: WorkerAnalyzeResult) => void) => resolve(failRes));
        EnvSound.analyzeWait.clear();
      };
      EnvSound.w = w;
      return w;
    } catch (e) {
      log('env_worker_create_error', `${e}`);
      return undefined;
    }
  }

  private static finishPrepare(ok: boolean, err: string): void {
    EnvSound.prepareBusy = false;
    if (ok) {
      EnvSound.modelState = ENV_MODEL_READY;
      EnvSound.modelProgress = 1;
      EnvSound.modelMsg = '';
    } else {
      EnvSound.modelState = ENV_MODEL_FAILED;
      EnvSound.modelMsg = err !== '' ? err : '模型准备失败';
    }
    const wait: ((ok: boolean) => void) | undefined = EnvSound.prepareWait;
    EnvSound.prepareWait = undefined;
    EnvSound.notify(false);
    if (wait !== undefined) {
      wait(ok);
    }
  }

  private static onWorkerMessage(msg: WorkerReply): void {
    if (msg === undefined || msg === null) {
      return;
    }
    if (msg.msgType === 'prepare-progress') {
      if (!EnvSound.prepareBusy) return;
      const p: number = typeof msg.progress === 'number' ? msg.progress : 0;
      EnvSound.modelProgress = Math.max(0, Math.min(1, p));
      EnvSound.notify(false);
    } else if (msg.msgType === 'prepare-done') {
      EnvSound.tinyReady = msg.tinyReady === true;
      EnvSound.finishPrepare(msg.ok === true, msg.err !== undefined ? msg.err : '');
    } else if (msg.msgType === 'analyze-done') {
      if (!msg.id) return;
      const resolve = EnvSound.analyzeWait.get(msg.id);
      if (!resolve) return;
      EnvSound.analyzeWait.delete(msg.id);
      if (msg.result !== undefined) {
        resolve(msg.result);
      } else {
        resolve({
          ok: false, err: 'bad_worker_reply',
          evidence: { whole: {}, gaps: {}, availableGapSamples: 0, usedGapSamples: 0, gapFailed: true },
          me: false, ms: 0, decodeMs: 0, wholeMs: 0, meMs: 0, gapMs: 0, gapInferMs: 0,
        });
      }
    }
  }

  /** 优先在工作线程打开 Tiny。旧模型按需写入沙箱。 */
  static ensureModel(ctx: common.Context): Promise<boolean> {
    if (!Access.canUse(Feature.Environment)) return Promise.resolve(false);
    EnvSound.init(ctx);
    if (EnvSound.modelState === ENV_MODEL_READY && EnvSound.checkModelFiles(ctx)) {
      return Promise.resolve(true);
    }
    if (EnvSound.prepareBusy) {
      return new Promise<boolean>((resolve: (ok: boolean) => void) => {
        const old: ((ok: boolean) => void) | undefined = EnvSound.prepareWait;
        EnvSound.prepareWait = (ok: boolean) => {
          if (old !== undefined) {
            old(ok);
          }
          resolve(ok);
        };
      });
    }
    const w: worker.ThreadWorker | undefined = EnvSound.ensureWorker();
    if (w === undefined) {
      EnvSound.modelState = ENV_MODEL_FAILED;
      EnvSound.modelMsg = '无法启动环境音识别';
      EnvSound.notify(false);
      return Promise.resolve(false);
    }
    EnvSound.prepareBusy = true;
    EnvSound.modelState = ENV_MODEL_DOWNLOADING;
    EnvSound.modelProgress = 0;
    EnvSound.modelMsg = '';
    EnvSound.notify(false);
    return new Promise<boolean>((resolve: (ok: boolean) => void) => {
      EnvSound.prepareWait = resolve;
      try {
        w.postMessage({
          msgType: 'prepare',
          context: ctx,
          modelDir: EnvSound.modelDir(ctx),
        });
      } catch (e) {
        EnvSound.finishPrepare(false, `${e}`);
      }
    });
  }

  static findRow(ctx: common.Context, segmentId: string): EnvRow | undefined {
    EnvSound.init(ctx);
    EnvSound.selectRows(ctx, 0, 0, [segmentId]);
    return EnvSound.rowsLoaded ? EnvSound.bySegment.get(segmentId) : undefined;
  }

  static audioAvailable(path: string): boolean {
    try {
      return path !== '' && fileIo.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  private static analyzeWav(ctx: common.Context, wavPath: string, reuseAudio: boolean): Promise<WorkerAnalyzeResult> {
    const w: worker.ThreadWorker | undefined = EnvSound.ensureWorker();
    if (w === undefined) {
      const noWorker: WorkerAnalyzeResult = {
        ok: false, err: 'no_worker',
        evidence: { whole: {}, gaps: {}, availableGapSamples: 0, usedGapSamples: 0, gapFailed: true },
        me: false, ms: 0, decodeMs: 0, wholeMs: 0, meMs: 0, gapMs: 0, gapInferMs: 0,
      };
      return Promise.resolve(noWorker);
    }
    EnvSound.analyzeSeq += 1;
    const id: string = `${Date.now()}_${EnvSound.analyzeSeq}`;
    return new Promise<WorkerAnalyzeResult>((resolve: (r: WorkerAnalyzeResult) => void) => {
      // 队列在等待期间可能切换任务，只把结果交给对应的请求。
      EnvSound.analyzeWait.set(id, resolve);
      try {
        w.postMessage({
          msgType: 'analyze',
          id: id,
          context: ctx,
          path: wavPath,
          reuseAudio: reuseAudio,
          modelDir: EnvSound.modelDir(ctx),
          needGaps: EnvSound.settings.tags || EnvSound.settings.specialSounds,
        });
      } catch (e) {
        EnvSound.analyzeWait.delete(id);
        resolve({
          ok: false, err: `${e}`,
          evidence: { whole: {}, gaps: {}, availableGapSamples: 0, usedGapSamples: 0, gapFailed: true },
          me: false, ms: 0, decodeMs: 0, wholeMs: 0, meMs: 0, gapMs: 0, gapInferMs: 0,
        });
      }
    });
  }

  private static noopResult(): EnvPreResult {
    return { skip: false, hold: false, verdict: '', reason: '', tags: [], sounds: [] };
  }

  /** 仅限制标签的展示时间，播放、媒体提示和纠错仍使用整段录音。 */
  static labelInterval(row: EnvRow): EnvWindow | undefined {
    if (row.reportedWrong || row.endAt <= row.startAt || (!row.tags.length && !row.sounds.length)) return undefined;
    const tiny = row.tiny;
    if (tiny === undefined) return { start: row.startAt, end: row.endAt };
    if (!tiny || tiny.version !== 2) return undefined;
    const from = tiny.fromMs;
    const to = tiny.toMs;
    if (from === undefined || to === undefined || !Number.isInteger(from) || !Number.isInteger(to) ||
      from < 0 || to <= from || to > row.endAt - row.startAt) return undefined;
    return { start: row.startAt + from, end: row.startAt + to };
  }

  private static rowToPre(row: EnvRow): EnvPreResult {
    const visible = EnvSound.labelInterval(row) !== undefined;
    return {
      skip: row.skipped && !row.restored && !row.reportedWrong,
      hold: row.hold && !row.reportedWrong,
      verdict: row.verdict,
      reason: row.reason,
      tags: visible ? row.tags : [],
      sounds: visible ? row.sounds : [],
    };
  }

  /**
   * 转写前入口：对齐原版 LocalEnvSoundRepository.beforeTranscribe。
   * - 已有该段记录：返回是否跳过/暂不整理，不重复推理；
   * - 开关未开、段开始早于开启时刻、重试段、模型未就绪：一律照常转写；
   * - 判定后二次检查最新设置；手机外放为主只标不拦。
   */
  static async beforeTranscribe(ctx: common.Context, job: PendingJob, reuseAudio: boolean = false): Promise<EnvPreResult> {
    if (!Access.canUse(Feature.Environment)) return EnvSound.noopResult();
    EnvSound.init(ctx);
    const existing: EnvRow | undefined = EnvSound.findRow(ctx, job.id);
    if (!EnvSound.rowsLoaded) {
      if (!EnvSound.settings.enabled && !job.envRestore) return EnvSound.noopResult();
      throw new Error('env_rows_unreadable');
    }
    if (job.envRestore) {
      // 队列与环境标记属于两个文件。入队后异常退出时，先补全用户的选择再继续。
      if (!existing) return EnvSound.noopResult();
      const wrong = job.envRestore === 'wrong';
      if (!existing.restored || (wrong && !existing.reportedWrong)) {
        if (!EnvSound.saveCorrection(ctx, existing, true, wrong)) throw new Error('pending_save_failed');
        EnvSound.notify(true);
      }
    }
    if (existing !== undefined) {
      const out: EnvPreResult = EnvSound.rowToPre(existing);
      log('env_before_existing', `${job.id}:${existing.verdict}:skip=${out.skip ? 1 : 0}:hold=${out.hold ? 1 : 0}`);
      return out;
    }
    const s0: EnvSoundSettings = EnvSound.settings;
    if (!s0.enabled) {
      return EnvSound.noopResult();
    }
    if (job.startMs < s0.enabledAt) {
      log('env_before_before_enable', job.id);
      return EnvSound.noopResult();
    }
    if (job.attempts > 0) {
      log('env_before_retry', `${job.id}:${job.attempts}`);
      return EnvSound.noopResult();
    }
    if (EnvSound.modelState !== ENV_MODEL_READY || !EnvSound.audioAvailable(job.path)) {
      log('env_before_not_ready', `${job.id}:${EnvSound.modelState}`);
      return EnvSound.noopResult();
    }
    const t0: number = Date.now();
    const res: WorkerAnalyzeResult = await EnvSound.analyzeWav(ctx, job.path, reuseAudio);
    if (!res.ok) {
      log('env_analyze_fail', `${job.id}:${res.err}`);
      return EnvSound.noopResult();
    }
    // 推理期间用户可能关掉或改了设置：按最新设置再判一次。
    const s1: EnvSoundSettings = EnvSound.settings;
    if (!s1.enabled || job.startMs < s1.enabledAt) {
      log('env_before_changed', job.id);
      return EnvSound.noopResult();
    }
    const gapValid: boolean = !res.evidence.gapFailed && res.evidence.usedGapSamples >= 2 * ENV_RATE;
    const endAt = job.startMs + Math.max(0, res.durationMs ?? 0);
    const playback: boolean = clipPolicy(job.path).digest > 0 ||
      PlaybackStore.mostlyPlaybackAt(job.startMs, Math.max(1, endAt - job.startMs));
    const dec: EnvDecision = EnvSoundRules.decide(res.evidence.whole, s1, res.me,
      gapValid ? res.evidence.gaps : {} as Record<string, number>, res.evidence.tiny, !playback && !job.importId);
    const skip: boolean = dec.skip;
    const hold: boolean = dec.hold;
    const row: EnvRow = {
      segmentId: job.id,
      tiny: res.evidence.tiny,
      day: job.day,
      startAt: job.startMs,
      endAt: endAt,
      path: job.path,
      verdict: dec.verdict,
      reason: dec.reason,
      tags: dec.tags,
      sounds: dec.sounds,
      whole: EnvSoundRules.compactScores(res.evidence.whole),
      gaps: gapValid ? EnvSoundRules.compactScores(res.evidence.gaps) : {} as Record<string, number>,
      availableGapSamples: res.evidence.availableGapSamples,
      usedGapSamples: res.evidence.usedGapSamples,
      gapFailed: res.evidence.gapFailed,
      skipped: skip,
      hold: hold,
      markMedia: false,
      restored: false,
      reportedWrong: false,
      elapsedMs: Date.now() - t0,
    };
    EnvSound.insertRow(row);
    EnvSound.appendRowDisk(ctx, row);
    EnvSound.notify(true);
    log('env_decided', `${job.id}:${dec.verdict}:${dec.reason === '' ? '-' : dec.reason}:` +
      `tags=${dec.tags.join('+') || '-'}:sounds=${dec.sounds.join('+') || '-'}:me=${res.me ? 1 : 0}:` +
      `skip=${skip ? 1 : 0}:hold=${hold ? 1 : 0}:playback=${playback ? 1 : 0}:${row.elapsedMs}ms:` +
      `decode=${res.decodeMs}:whole=${res.wholeMs}:meMs=${res.meMs}:gap=${res.gapMs}:gapInfer=${res.gapInferMs}:` +
      `gapFail=${res.evidence.gapFailed ? 1 : 0}`);
    return { skip: skip, hold: hold, verdict: dec.verdict, reason: dec.reason, tags: dec.tags, sounds: dec.sounds,
      clip: !skip && reuseAudio ? res.clip : undefined };
  }

  private static isHeld(r: EnvRow): boolean {
    return !r.reportedWrong && (r.hold || (r.skipped && !r.restored));
  }

  private static segmentHeld(id: string): boolean {
    const row = EnvSound.bySegment.get(id);
    if (!row) return false;
    const duplicates = EnvSound.duplicates.get(id);
    return duplicates ? duplicates.some((r: EnvRow) => EnvSound.isHeld(r)) : EnvSound.isHeld(row);
  }

  /** 整理前过滤：Skippable / NoDigest / 已跳过 的段不进事件与回顾（判断错了的已放行）。 */
  static filterForDigest(ctx: common.Context, rows: TranscriptRow[]): TranscriptRow[] {
    EnvSound.init(ctx);
    if (!rows.length) return rows;
    const ids = rows.map((row: TranscriptRow): string => {
      if (row.importId || row.playbackDigest === 2) return '';
      const hash = row.id.indexOf('#');
      return hash >= 0 ? row.id.substring(0, hash) : row.id;
    });
    EnvSound.selectRows(ctx, 0, 0, ids);
    if (!EnvSound.rows.length) return rows;
    const out: TranscriptRow[] = [];
    for (let i = 0; i < rows.length; i++) {
      if (ids[i] && EnvSound.segmentHeld(ids[i])) {
        continue;
      }
      out.push(rows[i]);
    }
    if (out.length !== rows.length) {
      log('env_digest_filter', `${rows.length}->${out.length}`);
    }
    return out;
  }

  static flagged(ctx: common.Context, day: string): EnvFlagged[] {
    EnvSound.init(ctx);
    const b: number[] = dayBounds(day);
    EnvSound.selectRows(ctx, b[0], b[1]);
    const out: EnvFlagged[] = [];
    for (let i = EnvSound.firstStartingAt(b[0]); i < EnvSound.rows.length; i++) {
      const r: EnvRow = EnvSound.rows[i];
      if (r.startAt >= b[1]) break;
      if (r.verdict === ENV_VERDICT_KEEP) {
        continue;
      }
      out.push({
        row: r,
        audioAvailable: EnvSound.audioAvailable(r.path),
        untranscribed: r.skipped && !r.restored && !r.reportedWrong,
      });
    }
    return out;
  }

  static stats(ctx: common.Context, days: number): EnvStats {
    EnvSound.init(ctx);
    const n: number = Math.max(1, days);
    const today: string = envDayOf(Date.now());
    const y: number = parseInt(today.substring(0, 4), 10);
    const m: number = parseInt(today.substring(5, 7), 10);
    const d: number = parseInt(today.substring(8, 10), 10);
    const from: number = new Date(y, m - 1, d - (n - 1), 0, 0, 0, 0).getTime();
    let marked: number = 0;
    let restored: number = 0;
    let wrong: number = 0;
    let savedMs: number = 0;
    const now = Date.now();
    EnvSound.selectRows(ctx, from, now + 1);
    const rows: EnvRow[] = EnvSound.rows;
    for (let i = EnvSound.firstStartingAt(from); i < rows.length; i++) {
      const r: EnvRow = rows[i];
      if (r.startAt > now) break;
      if (r.verdict !== ENV_VERDICT_KEEP || r.reportedWrong) {
        marked++;
      }
      if (r.restored) {
        restored++;
      }
      if (r.reportedWrong) {
        wrong++;
      }
      if (r.skipped && !r.restored && !r.reportedWrong) {
        savedMs += Math.max(0, r.endAt - r.startAt);
      }
    }
    return { days: n, marked: marked, restored: restored, reportedWrong: wrong, savedMinutes: Math.floor(savedMs / 60000) };
  }

  /** 每小时环境（对齐 hourlySoundRows）：声音按命中时间累加，说话时长仍按录音段计算。 */
  static hourly(ctx: common.Context, day: string): EnvHourSound[] {
    EnvSound.init(ctx);
    const b: number[] = dayBounds(day);
    EnvSound.selectRows(ctx, b[0], b[1]);
    // 先按天二分定位有效行并一次性分桶到 24 小时；原实现每小时都全量扫 3.7 万行（24×R），切日会卡 100ms+。
    const byHour: EnvRow[][] = [];
    for (let h = 0; h < 24; h++) {
      byHour.push([]);
    }
    const first: number = EnvSound.firstRowEndingAfter(b[0]);
    for (let i = first; i < EnvSound.rows.length; i++) {
      const r: EnvRow = EnvSound.rows[i];
      if (r.startAt >= b[1]) {
        break;
      }
      if (r.endAt <= b[0] || r.endAt <= r.startAt) {
        continue;
      }
      let h0: number = Math.floor((r.startAt - b[0]) / 3600000);
      let h1: number = Math.floor((r.endAt - 1 - b[0]) / 3600000);
      if (h0 < 0) {
        h0 = 0;
      }
      if (h1 > 23) {
        h1 = 23;
      }
      for (let h = h0; h <= h1; h++) {
        byHour[h].push(r);
      }
    }
    const out: EnvHourSound[] = [];
    for (let h = 0; h < 24; h++) {
      const from: number = b[0] + h * 3600000;
      const to: number = from + 3600000;
      const matches: EnvRow[] = byHour[h];
      if (matches.length === 0) {
        continue;
      }
      const tagMs: Record<string, number> = {};
      let millis: number = 0;
      const sounds: string[] = [];
      for (let i = 0; i < matches.length; i++) {
        const r: EnvRow = matches[i];
        if (!r.skipped || r.restored) {
          millis += Math.min(to, r.endAt) - Math.max(from, r.startAt);
        }
        const span = EnvSound.labelInterval(r);
        if (!span) continue;
        const ov = Math.min(to, span.end) - Math.max(from, span.start);
        if (ov <= 0) continue;
        for (let k = 0; k < r.tags.length; k++) {
          const key: string = r.tags[k];
          const old: number = tagMs[key] !== undefined ? tagMs[key] : 0;
          tagMs[key] = old + ov;
        }
        for (let k = 0; k < r.sounds.length; k++) {
          if (!sounds.includes(r.sounds[k])) {
            sounds.push(r.sounds[k]);
          }
        }
      }
      let bestTag: string = '';
      let bestMs: number = -1;
      const keys: string[] = Object.keys(tagMs);
      for (let i = 0; i < keys.length; i++) {
        if (tagMs[keys[i]] > bestMs) {
          bestMs = tagMs[keys[i]];
          bestTag = keys[i];
        }
      }
      out.push({ hour: h, tag: bestTag, sounds: sounds, speechMinutes: Math.floor(millis / 60000), tagMs: tagMs });
    }
    return out;
  }

  /**
   * 节奏卡环境门槛：这小时说话 ≥5 分钟，某种环境 ≥3 分钟且占说话时间 ≥1/4；
   * 够得上返回 [tag, ms]，否则 ['', 0]。
   */
  static hourTag(speechSec: number, hour: EnvHourSound | undefined): string[] {
    if (hour === undefined || speechSec < 5 * 60) {
      return ['', ''];
    }
    let bestTag: string = '';
    let bestMs: number = 0;
    const keys: string[] = Object.keys(hour.tagMs);
    for (let i = 0; i < keys.length; i++) {
      const ms: number = hour.tagMs[keys[i]];
      if (ms >= 3 * 60000 && ms * 4 >= speechSec * 1000 && ms > bestMs) {
        bestMs = ms;
        bestTag = keys[i];
      }
    }
    if (bestTag === '') {
      return ['', ''];
    }
    return [bestTag, `${bestMs}`];
  }

  static envSpans(speechSecByHour: number[], hours: EnvHourSound[]): EnvSpan[] {
    const map: Map<number, EnvHourSound> = new Map<number, EnvHourSound>();
    for (let i = 0; i < hours.length; i++) {
      map.set(hours[i].hour, hours[i]);
    }
    const out: EnvSpan[] = [];
    for (let h = 0; h < 24; h++) {
      const sp: number = h < speechSecByHour.length ? speechSecByHour[h] : 0;
      const tagRes: string[] = EnvSound.hourTag(sp, map.get(h));
      const tag: string = tagRes[0];
      if (tag === '') {
        continue;
      }
      const ms: number = parseInt(tagRes[1], 10);
      const last: EnvSpan | undefined = out.length > 0 ? out[out.length - 1] : undefined;
      if (last !== undefined && last.tag === tag && last.to === h - 1) {
        out[out.length - 1] = { tag: tag, from: last.from, to: h, ms: last.ms + ms };
      } else {
        out.push({ tag: tag, from: h, to: h, ms: ms });
      }
    }
    return out;
  }

  private static eventBounds(ctx: common.Context, day: string, ev: EventLike,
    cached?: TranscriptRow[]): EventBounds {
    const rows: TranscriptRow[] = cached !== undefined ? cached : MemoryRows.transcripts(ctx, day);
    if (rows.length > 0 && ev.from >= 1 && ev.to >= ev.from && ev.to <= rows.length) {
      const a: TranscriptRow = rows[ev.from - 1];
      const b: TranscriptRow = rows[ev.to - 1];
      let from: number = a.startMs;
      let to: number = b.startMs + Math.max(1000, b.durMs);
      // 对齐原版事件开始/结束：优先覆盖整件事从第一句到第二句边界
      if (ev.to < rows.length) {
        const next: TranscriptRow = rows[ev.to];
        to = Math.max(to, next.startMs);
      }
      if (from > to) {
        const t: number = from;
        from = to;
        to = t;
      }
      // 句子时长可能重叠，Tiny 命中从下一事件起点起归入下一事件。
      const labelEnd = ev.to < rows.length ? rows[ev.to].startMs : to;
      return { start: from, end: to, labelEnd: labelEnd };
    }
    const b: number[] = dayBounds(day);
    return { start: b[0], end: b[1], labelEnd: b[1] };
  }

  /** 一件事期间的环境（对齐 mergeSounds 的过滤：≥10 段时标签/声音至少出现 2 段，否则至少 1 段）。 */
  static eventSounds(ctx: common.Context, day: string, ev: EventLike,
    cached?: TranscriptRow[]): EventSounds | undefined {
    EnvSound.init(ctx);
    const b: EventBounds = EnvSound.eventBounds(ctx, day, ev, cached);
    EnvSound.selectRows(ctx, b.start, b.end);
    const matches: EnvRow[] = [];
    const first: number = EnvSound.firstRowEndingAfter(b.start);
    for (let i = first; i < EnvSound.rows.length; i++) {
      const r: EnvRow = EnvSound.rows[i];
      if (r.startAt >= b.end) {
        break;
      }
      // 仍用全部相交录音计算展示门槛。
      if (r.endAt > b.start) {
        matches.push(r);
      }
    }
    if (matches.length === 0) {
      return undefined;
    }
    const minTags: number = Math.floor((matches.length - 1) / 10) + 1;
    const minSounds: number = matches.length >= 10 ? 2 : 1;
    const tagCount: Record<string, number> = {};
    const soundCount: Record<string, number> = {};
    let media: boolean = false;
    for (let i = 0; i < matches.length; i++) {
      const r: EnvRow = matches[i];
      if (r.verdict === ENV_VERDICT_MEDIA && !r.reportedWrong) media = true;
      const span = EnvSound.labelInterval(r);
      if (!span) continue;
      if (r.tiny) {
        const center = span.start + Math.floor((span.end - span.start - 1) / 2);
        if (center < b.start || center >= b.labelEnd) continue;
      }
      for (let k = 0; k < r.tags.length; k++) {
        const key: string = r.tags[k];
        tagCount[key] = (tagCount[key] !== undefined ? tagCount[key] : 0) + 1;
      }
      for (let k = 0; k < r.sounds.length; k++) {
        const key: string = r.sounds[k];
        soundCount[key] = (soundCount[key] !== undefined ? soundCount[key] : 0) + 1;
      }
    }
    const tags: string[] = [];
    const sounds: string[] = [];
    const tk: string[] = Object.keys(tagCount);
    for (let i = 0; i < tk.length; i++) {
      if (tagCount[tk[i]] >= minTags) {
        tags.push(tk[i]);
      }
    }
    const sk: string[] = Object.keys(soundCount);
    for (let i = 0; i < sk.length; i++) {
      if (soundCount[sk[i]] >= minSounds) {
        sounds.push(sk[i]);
      }
    }
    if (tags.length === 0 && sounds.length === 0 && !media) {
      return undefined;
    }
    return { eventId: `${ev.from}-${ev.to}`, tags: tags, sounds: sounds, media: media };
  }

  /** 时间线卡片环境行（原版 EventSounds.line()）：`雨、键盘声 · 有敲门`；总开关或显示开关关掉时不出。 */
  static eventLine(ctx: common.Context, day: string, ev: EventLike, cached?: TranscriptRow[]): string {
    EnvSound.init(ctx);
    if (!EnvSound.settings.enabled || !EnvSound.settings.showInSummaries) {
      return '';
    }
    const es: EventSounds | undefined = EnvSound.eventSounds(ctx, day, ev, cached);
    if (es === undefined) {
      return '';
    }
    const parts: string[] = [];
    if (es.tags.length > 0) {
      const names: string[] = [];
      for (let i = 0; i < es.tags.length; i++) {
        names.push(EnvSoundRules.tagTitle(es.tags[i]));
      }
      parts.push(names.join('、'));
    }
    for (let i = 0; i < es.sounds.length; i++) {
      parts.push(`有${EnvSoundRules.soundTitle(es.sounds[i])}`);
    }
    return parts.join(' · ');
  }

  /** 每日记录/回顾里的环境行（原版 EnvSoundPresentation.line）：`环境：雨；期间有敲门声`。 */
  static docLine(ctx: common.Context, day: string, ev: EventLike, cached?: TranscriptRow[]): string {
    EnvSound.init(ctx);
    if (!EnvSound.settings.enabled || !EnvSound.settings.showInSummaries) {
      return '';
    }
    const es: EventSounds | undefined = EnvSound.eventSounds(ctx, day, ev, cached);
    if (es === undefined) {
      return '';
    }
    const parts: string[] = [];
    if (es.tags.length > 0) {
      const names: string[] = [];
      for (let i = 0; i < es.tags.length; i++) {
        names.push(EnvSoundRules.tagTitle(es.tags[i]));
      }
      parts.push(`环境：${names.join('、')}`);
    }
    if (es.sounds.length > 0) {
      const names: string[] = [];
      for (let i = 0; i < es.sounds.length; i++) {
        names.push(es.sounds[i] === 'Knock' ? '敲门声' : EnvSoundRules.soundTitle(es.sounds[i]));
      }
      parts.push(`期间有${names.join('、')}`);
    }
    return parts.join('；');
  }

  static rowForTranscript(ctx: common.Context, rowId: string): EnvRow | undefined {
    EnvSound.init(ctx);
    const hash: number = rowId.indexOf('#');
    const base: string = hash >= 0 ? rowId.substring(0, hash) : rowId;
    if (!EnvSound.settings.enabled || !EnvSound.settings.showInSummaries) return undefined;
    const hit: EnvRow | undefined = EnvSound.findRow(ctx, base);
    if (hit === undefined || hit.reportedWrong) {
      return undefined;
    }
    return hit;
  }

  /** 原话每行旁的环境小标（对齐原版 EnvSoundViews lineBadge：环境音 / 疑似影视外放）。 */
  static transcriptBadge(ctx: common.Context, rowId: string): string {
    const r: EnvRow | undefined = EnvSound.rowForTranscript(ctx, rowId);
    if (r === undefined) {
      return '';
    }
    if (r.reason === ENV_BACKGROUND) return ENV_BACKGROUND;
    if (r.verdict === ENV_VERDICT_MEDIA) {
      return '疑似影视外放';
    }
    if (r.verdict === ENV_VERDICT_SKIPPABLE) {
      return r.reason === '音乐' ? '音乐或环境音' : '环境音';
    }
    return '';
  }

  private static saveCorrection(ctx: common.Context, target: EnvRow, restore: boolean, wrong: boolean): boolean {
    let row = target;
    if (EnvSound.pages) {
      EnvSound.loadRows(ctx);
      const full = EnvSound.bySegment.get(target.segmentId);
      if (!EnvSound.rowsLoaded || !full || full.startAt !== target.startAt) return false;
      row = full;
    }
    const restored = row.restored;
    const reported = row.reportedWrong;
    const held = row.hold;
    if (restore) row.restored = true;
    if (wrong) {
      row.reportedWrong = true;
      row.hold = false;
    }
    if (EnvSound.saveRowsDisk(ctx)) {
      // 补偿入队后中断的任务会立刻复查原来的页对象，不能再次跳过刚恢复的录音。
      target.restored = row.restored;
      target.reportedWrong = row.reportedWrong;
      target.hold = row.hold;
      return true;
    }
    row.restored = restored;
    row.reportedWrong = reported;
    row.hold = held;
    return false;
  }

  private static enqueueMissed(ctx: common.Context, row: EnvRow, wrong: boolean): boolean {
    const job: PendingJob = {
      id: row.segmentId, path: row.path, day: row.day, startMs: row.startAt,
      attempts: 0, spkName: '', spkScore: 0
    };
    try {
      job.envRestore = wrong ? 'wrong' : 'restore';
      const previous = SegmentStore.database?.find(ctx, job);
      if (!previous) return SegmentStore.appendJob(ctx, job);
      if (previous.envRestore !== 'wrong') {
        previous.envRestore = job.envRestore;
        SegmentStore.commitJob(ctx, previous, false);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /** 找回：把被跳过的一段重新入转写队列（录音过了保留期则报错）。 */
  static restore(ctx: common.Context, segmentId: string): string {
    EnvSound.init(ctx);
    const row: EnvRow | undefined = EnvSound.findRow(ctx, segmentId);
    if (row === undefined) {
      return '未找到这段录音';
    }
    if (!EnvSound.audioAvailable(row.path)) {
      return '这段录音已过保留期';
    }
    if (row.skipped && !row.restored) {
      if (!EnvSound.enqueueMissed(ctx, row, false)) return '转写队列未能保存，请稍后重试';
      if (!EnvSound.saveCorrection(ctx, row, true, false)) return '已排队，环境标记待恢复';
      EnvSound.notify(true);
      EnvSound.triggerPump();
      log('env_restore', `${segmentId}:${row.path}`);
      return '已送去转写，稍后在原话里看';
    }
    if (row.restored) {
      return '这段已在转写队列里';
    }
    return '这段已经转写过了';
  }

  /** 判断错了：对齐原版 dao.wrong+release（不改 verdict/reason，行仍留在背景声列表显示「已标记判断错了」）；跳过段重排找回。 */
  static reportWrong(ctx: common.Context, segmentId: string): string {
    EnvSound.init(ctx);
    const row: EnvRow | undefined = EnvSound.findRow(ctx, segmentId);
    if (row === undefined) {
      return '未找到这段录音';
    }
    const restore = EnvSound.audioAvailable(row.path) && row.skipped && !row.restored;
    if (restore && !EnvSound.enqueueMissed(ctx, row, true)) return '转写队列未能保存，请稍后重试';
    if (!EnvSound.saveCorrection(ctx, row, restore, true)) {
      return restore ? '已排队，环境标记待恢复' : '环境标记未能保存，请稍后重试';
    }
    if (restore) EnvSound.triggerPump();
    EnvSound.notify(true);
    log('env_report_wrong', `${segmentId}:${row.verdict}`);
    return '已记下，这段按正常对话处理';
  }

  private static triggerPump(): void {
    try {
      const seq: number = Number(AppStorage.get<number>('envRestoreSeq') ?? 0) + 1;
      AppStorage.setOrCreate('envRestoreSeq', seq);
    } catch (e) {
    }
  }

  /** 设置页用量行（对齐原版 EnvSoundPage：过去 N 天标出 X 段影视声和音乐，你纠正了 Y 段）。 */
  static usageLine(ctx: common.Context): string {
    const st: EnvStats = EnvSound.stats(ctx, 7);
    if (st.marked === 0) {
      return '';
    }
    let s: string = `过去 ${st.days} 天标出 ${st.marked} 段影视声和音乐`;
    if (st.reportedWrong > 0) {
      s += `，你纠正了 ${st.reportedWrong} 段`;
    }
    return s;
  }

  /** 设置首页「环境声音」行副标题。 */
  static homeSummary(ctx: common.Context): string {
    EnvSound.init(ctx);
    if (!EnvSound.settings.enabled) {
      return EnvSound.modelState === ENV_MODEL_READY ? '模型已就绪' : '未开启';
    }
    if (EnvSound.modelState === ENV_MODEL_READY) {
      return '已开启';
    }
    if (EnvSound.modelState === ENV_MODEL_DOWNLOADING) {
      return '准备模型中';
    }
    if (EnvSound.modelState === ENV_MODEL_FAILED) {
      return '模型准备失败';
    }
    return '准备模型中';
  }
}

/** 避免 EnvSound 与 MemoryStore 互相 import 成环：这里直接按 SegmentStore 读当天原文。 */
class MemoryRows {
  static transcripts(ctx: common.Context, day: string): TranscriptRow[] {
    return SegmentStore.loadTranscripts(ctx, day);
  }
}
