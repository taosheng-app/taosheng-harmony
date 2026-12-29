/**
 * Android 备份导入转换器。兼容 DayVolumes 格式 37 和早期整库备份。
 *
 * 支持两种原版包：
 *  1. DayVolumes 按天分卷 bundle：resound-state.zip(.enc) + days/resound-day-YYYY-MM-DD.zip(.enc)
 *     + features/resound-features-*.zip(.enc)。state 内有 manifest.json(37)、rows.jsonl、settings.json、
 *     secrets.json、files/skills、files/prompts；day 内有 rows.jsonl。
 *  2. 旧版单一 SQLite 全量包：manifest.json(format 1) + databases/capture.db + settings/secrets + files。
 *     capture.db 通过系统 relationalStore 只读打开（复制到本应用 databases 临时库，读完删除）。
 *
 * 转换产物直接写成鸿蒙涛声的原生文件树（transcripts/digest/things/topics/marks/diary/ask/env_sounds/
 * location/sleep/voiceprint/skills/prompts/settings/local_secrets/providers/hotwords + manifest.json），
 * 再交给 RestorePending.stage() 走既有的「重启后启动早期原子替换」链路。
 *
 * 私有密钥只来自用户显式选择的原版备份，按既有合并策略写入本机；鸿蒙自己导出备份永不携带它们。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { readZip } from 'libtaobackup.so';
import { MAX_UNPACKED, fileHash, writeVolumeText } from './backup/VolumeFiles';
import { restoreSleepHistory, sleepKind } from './backup/SleepRows';
import { restoreEnvironment, restoredSegmentIds, restorePlayback } from './backup/ContextRows';
import { restoreAssets } from './backup/SkillAssets';
import { restoreSections, restoreCard } from './backup/SkillRows';
import { restoreCitations } from './backup/ConversationRows';
import { restoreMemories, RestoredCounts } from './backup/RestoreMemories';
import { pad2, dayKey, epochDayToDay, normalDay, rec, txt, boolOf, intOf, strArr, writeNative } from './backup/RestoreValues';
import { RowStore } from './backup/VolumeRows';
import { readState, readVolumes } from './backup/VolumeReader';
import { relationalStore } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { http } from '@kit.NetworkKit';
import { BackupCrypto } from './BackupCrypto';
import { AppFlags } from './Settings';
import { util } from '@kit.ArkTS';
import { restoreQuietSegments } from './backup/RecordingHistory';
import { RecordStream } from './backup/RecordStream';
import { restoreScreenHistory } from './backup/ScreenHistory';
import { restoreSpeakers } from './backup/VoiceprintRows';
import { mapSettings, mapMarks, mapDigestRules, mapRetention, mapEnvSound, buildSecrets, parseObj, ConvertedSecrets } from './OrigSettings';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] orig_%{public}s=%{public}s', k, `${v}`);
}

function readText(path: string): string {
  return fileIo.statSync(path).size ? fileIo.readTextSync(path) : '';
}

function ensureDir(dir: string): void {
  if (fileIo.accessSync(dir)) {
    return;
  }
  fileIo.mkdirSync(dir, true);
}

function rmDir(dir: string): void {
  try {
    if (fileIo.accessSync(dir)) {
      fileIo.rmdirSync(dir);
    }
  } catch (e) {
    // 清不掉临时目录不影响主流程
  }
}

export interface OrigProbe {
  original: boolean;
  kind: string; // 'bundle' | 'full' | ''
  encrypted: boolean;
  createdAt: number;
  bytes: number;
  files: number;
  lines: string[];
  err: string;
}

export interface ConvertResult extends RestoredCounts {
  createdAt?: number;
  ok: boolean;
  err: string;
  kind: string;
  nativeDir: string;
  files: number;
  summary: string;
  stats: Record<string, number>;
  things: number;
  thingRecords: number;
  topics: number;
  marks: number;
  asks: number;
  env: number;
  locations: number;
  nights: number;
  voiceprints: number;
  skillCards: number;
  skillRuns: number;
  settings: number;
  secrets: number;
  unmapped: string;
}

interface FileManifestEntry {
  path: string;
  size: number;
  sha256: string;
}

export class OrigRestore {
  /** 检查已由 BackupHistory.inspect 解压到外层的目录是不是原版包。 */
  static probeOuter(outerDir: string): OrigProbe {
    const out: OrigProbe = {
      original: false, kind: '', encrypted: false, createdAt: 0, bytes: 0, files: 0, lines: [], err: '',
    };
    try {
      const names: string[] = fileIo.listFileSync(outerDir);
      let hasStatePlain: boolean = false;
      let hasStateEnc: boolean = false;
      let hasDays: boolean = false;
      let stateFiles: number = 0;
      let totalBytes: number = 0;
      for (let i = 0; i < names.length; i++) {
        const name: string = names[i];
        if (name === 'resound-state.zip') {
          hasStatePlain = true;
        } else if (name === 'resound-state.zip.enc') {
          hasStateEnc = true;
        } else if (name === 'days') {
          hasDays = true;
        }
      }
      if (hasStatePlain || hasStateEnc || hasDays) {
        out.original = true;
        out.kind = 'bundle';
        out.encrypted = hasStateEnc;
        let createdAt: number = 0;
        let days: number = 0;
        let features: number = 0;
        let statBytes: number = 0;
        if (hasDays) {
          try {
            const ds: string[] = fileIo.listFileSync(`${outerDir}/days`);
            for (let i = 0; i < ds.length; i++) {
              if (ds[i].indexOf('resound-day-') === 0 && (ds[i].endsWith('.zip') || ds[i].endsWith('.zip.enc'))) {
                days++;
                totalBytes += fileIo.statSync(`${outerDir}/days/${ds[i]}`).size;
              }
            }
          } catch (e) {
            // ignore
          }
        }
        try {
          const fs: string[] = fileIo.listFileSync(`${outerDir}/features`);
          for (let i = 0; i < fs.length; i++) {
            if (fs[i].indexOf('resound-features-') === 0) {
              features++;
              totalBytes += fileIo.statSync(`${outerDir}/features/${fs[i]}`).size;
            }
          }
        } catch (e) {
          // ignore
        }
        if (hasStatePlain) {
          try {
            const sPath: string = `${outerDir}/resound-state.zip`;
            const sStat: fileIo.Stat = fileIo.statSync(sPath);
            totalBytes += sStat.size;
            const sMf: string = `${outerDir}/__orig_state_manifest_peek.json`;
            // 明文 state：直接尝试读 manifest 信息（不在这里解压，restore 时统一做）
            if (sStat.size > 0 && sStat.size < 80 * 1024 * 1024) {
              // 留空：不重复解压，仅用文件名生成基础行
            }
          } catch (e) {
            // ignore
          }
        }
        const m: RegExpMatchArray | null = outerDir.match(/tmp-inspect/);
        if (m !== null) {
          createdAt = 0;
        }
        out.createdAt = createdAt;
        out.files = 1 + days + features;
        out.bytes = totalBytes;
        out.lines.push(out.encrypted ? '原版涛声备份 · 按天分卷（加密）' : '原版涛声备份 · 按天分卷');
        out.lines.push(`1 份状态库 + ${days} 天录音数据${features > 0 ? ` + ${features} 份声纹特征` : ''}`);
        if (out.encrypted) {
          out.lines.push('恢复时需输入原版涛声的备份口令');
        } else {
          out.lines.push('明文包，可直接导入；将转换为鸿蒙版数据格式');
        }
        return out;
      }

      // 旧版 full zip：根 manifest.json + databases/capture.db
      const mfPath: string = `${outerDir}/manifest.json`;
      const dbPath: string = `${outerDir}/databases/capture.db`;
      if (fileIo.accessSync(mfPath) && fileIo.accessSync(dbPath)) {
        const mf: Record<string, Object> = JSON.parse(readText(mfPath)) as Record<string, Object>;
        if (mf['format'] === undefined || intOf(mf['format'], 1) === 1) {
          out.original = true;
          out.kind = 'full';
          out.encrypted = false;
          out.createdAt = intOf(mf['createdAt']);
          const filesArr: Object[] = mf['files'] !== undefined && Array.isArray(mf['files']) ? mf['files'] as Object[] : [];
          out.files = filesArr.length;
          out.bytes = fileIo.statSync(dbPath).size;
          out.lines.push('原版涛声备份 · 旧版单一 full zip（SQLite）');
          out.lines.push(`数据库 ${Math.max(1, Math.round(out.bytes / 1024))} KB · 将转换为鸿蒙版数据格式`);
          return out;
        }
      }
      return out;
    } catch (e) {
      out.err = `${e}`;
      return out;
    }
  }

  static async convert(ctx: common.Context, outerDir: string, supplied: string,
    workRoot: string, outDir: string, includeSecrets: boolean = false): Promise<ConvertResult> {
    const out: ConvertResult = {
      ok: false, err: '', kind: '', nativeDir: outDir, files: 0, summary: '', stats: {},
      days: 0, transcripts: 0, events: 0, items: 0, todoState: false,
      things: 0, thingRecords: 0, topics: 0, marks: 0, diary: 0, asks: 0, env: 0,
      locations: 0, nights: 0, voiceprints: 0, skillCards: 0, skillRuns: 0,
      settings: 0, secrets: 0, unmapped: '',
    };
    rmDir(workRoot);
    rmDir(outDir);
    ensureDir(workRoot);
    ensureDir(outDir);
    try {
      const statePlain: string = `${outerDir}/resound-state.zip`;
      const stateEnc: string = `${outerDir}/resound-state.zip.enc`;
      if (fileIo.accessSync(statePlain) || fileIo.accessSync(stateEnc)) {
        await OrigRestore.convertBundle(ctx, outerDir, supplied, workRoot, outDir, out, includeSecrets);
      } else if (fileIo.accessSync(`${outerDir}/databases/capture.db`)) {
        await OrigRestore.convertFull(ctx, outerDir, workRoot, outDir, out, includeSecrets);
      } else {
        out.err = '不是可识别的原版涛声备份';
        return out;
      }
      if (!out.ok) {
        return out;
      }
      // 生成原生 manifest.json，供 RestorePending.applyAtStartup 镜像删除与复制
      const entries: FileManifestEntry[] = [];
      OrigRestore.scanFiles(outDir, '', entries);
      const mf: Record<string, Object> = {};
      mf['createdAt'] = out.createdAt || Date.now();
      mf['format'] = 1;
      mf['scope'] = 'all-files-v2';
      mf['encrypted'] = out.secrets > 0;
      mf['hasSecrets'] = out.secrets > 0;
      mf['files'] = entries;
      writeVolumeText(`${outDir}/manifest.json`, JSON.stringify(mf));
      out.files = entries.length;
      out.summary = OrigRestore.summaryLine(out);
      log('convert_ok', `${out.kind}:${out.files}:${out.transcripts}:${out.events}:${out.items}`);
      return out;
    } catch (e) {
      const msg: string = `${e}`;
      if (msg.indexOf('口令不对') >= 0) {
        out.err = '原版备份口令不对';
      } else if (msg.indexOf('口令为空') >= 0 || msg.indexOf('需要口令') >= 0) {
        out.err = '这份原版备份已加密，请输入原版备份口令';
      } else {
        out.err = '备份内容不完整，或当前版本暂不支持该格式';
      }
      log('convert_error', out.kind);
      return out;
    }
  }

  /**
   * 非破坏性真机自检：把指定的原版备份 zip 解包→转换→校验产物，并写一份 JSON 报告。
   * 只写 files/export/origtest 目录，绝不调用 RestorePending.stage，也不碰现网业务数据。
   */
  static async testConvert(ctx: common.Context, zipPath: string, supplied: string, reportPath: string): Promise<void> {
    const rep: Record<string, Object> = {};
    const base: string = `${ctx.filesDir}/export/origtest`;
    try {
      rmDir(base);
      ensureDir(base);
      const outerDir: string = `${base}/outer`;
      ensureDir(outerDir);
      let outerZip: string = zipPath;
      if (zipPath.startsWith('http://') || zipPath.startsWith('https://')) {
        // 自测用：真机沙箱不能由 hdc 直接写入，经本机 HTTP 服务下载测试样本到应用沙箱。
        outerZip = `${base}/input.zip`;
        const req = http.createHttp();
        try {
          const resp: http.HttpResponse = await req.request(zipPath, {
            method: http.RequestMethod.GET,
            expectDataType: http.HttpDataType.ARRAY_BUFFER,
            connectTimeout: 5000,
            readTimeout: 60000,
          });
          if (resp.responseCode !== 200) {
            throw new Error(`download http ${resp.responseCode}`);
          }
          const f: fileIo.File = fileIo.openSync(outerZip,
            fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
          try {
            fileIo.writeSync(f.fd, resp.result as ArrayBuffer);
          } finally {
            fileIo.closeSync(f);
          }
        } finally {
          req.destroy();
        }
        zipPath = outerZip;
      }
      if (BackupCrypto.isEncrypted(zipPath)) {
        outerZip = `${base}/outer-plain.zip`;
        BackupCrypto.decryptAny(zipPath, outerZip, AppFlags.backupPassphrase, supplied);
      }
      await readZip(outerZip, outerDir, MAX_UNPACKED);
      const probe: OrigProbe = OrigRestore.probeOuter(outerDir);
      rep['probeOk'] = probe.original;
      rep['probeKind'] = probe.kind;
      rep['probeEncrypted'] = probe.encrypted;
      rep['probeLines'] = probe.lines;
      const res: ConvertResult = await OrigRestore.convert(ctx, outerDir, supplied, `${base}/work`, `${base}/native`);
      rep['ok'] = res.ok;
      rep['err'] = res.err;
      rep['kind'] = res.kind;
      rep['files'] = res.files;
      rep['summary'] = res.summary;
      rep['days'] = res.days;
      rep['transcripts'] = res.transcripts;
      rep['events'] = res.events;
      rep['items'] = res.items;
      rep['things'] = res.things;
      rep['thingRecords'] = res.thingRecords;
      rep['topics'] = res.topics;
      rep['marks'] = res.marks;
      rep['diary'] = res.diary;
      rep['asks'] = res.asks;
      rep['env'] = res.env;
      rep['locations'] = res.locations;
      rep['nights'] = res.nights;
      rep['voiceprints'] = res.voiceprints;
      rep['skillCards'] = res.skillCards;
      rep['skillRuns'] = res.skillRuns;
      rep['settings'] = res.settings;
      rep['secrets'] = res.secrets;
      rep['unmapped'] = res.unmapped;
      rep['nativeDir'] = res.nativeDir;
      const checks: Record<string, Object> = {};
      if (res.ok && fileIo.accessSync(`${res.nativeDir}/manifest.json`)) {
        const mf: Record<string, Object> = JSON.parse(readText(`${res.nativeDir}/manifest.json`)) as Record<string, Object>;
        const arr: Object[] = mf['files'] as Object[];
        checks['manifestFiles'] = arr.length;
        checks['manifestMatches'] = arr.length === res.files;
        // 抽查关键产物可被 JSON 解析
        const keys: string[] = ['settings.json', 'todos_state.json', 'things.json', 'topics.json', 'marks.json', 'stars.json', 'ask.json', 'items.json'];
        const parsed: string[] = [];
        for (let i = 0; i < keys.length; i++) {
          const p: string = `${res.nativeDir}/${keys[i]}`;
          if (fileIo.accessSync(p) && keys[i] !== 'settings.json') {
            try {
              JSON.parse(readText(p));
              parsed.push(keys[i]);
            } catch (e) {
              checks['badJson'] = keys[i];
            }
          }
        }
        checks['parsed'] = parsed;
      }
      rep['checks'] = checks;
      writeVolumeText(reportPath, JSON.stringify(rep));
      log('origtest_done', `${res.ok}:${res.files}:${res.transcripts}:${res.events}:${res.items}`);
    } catch (e) {
      rep['ok'] = false;
      rep['err'] = `${e}`;
      try {
        const idx: number = reportPath.lastIndexOf('/');
        ensureDir(reportPath.substring(0, idx));
        writeVolumeText(reportPath, JSON.stringify(rep));
      } catch (e2) {
        // ignore
      }
      log('origtest_exception', `${e}`);
    }
  }

  private static scanFiles(dir: string, prefix: string, out: FileManifestEntry[]): void {
    const names: string[] = fileIo.listFileSync(dir);
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (prefix === '' && name === 'manifest.json') {
        continue;
      }
      const rel: string = prefix === '' ? name : `${prefix}/${name}`;
      const full: string = `${dir}/${name}`;
      if (fileIo.statSync(full).isDirectory()) {
        OrigRestore.scanFiles(full, rel, out);
      } else {
        const e: FileManifestEntry = { path: rel, size: fileIo.statSync(full).size, sha256: fileHash(full) };
        out.push(e);
      }
    }
  }

  private static summaryLine(o: ConvertResult): string {
    const parts: string[] = [];
    if (o.transcripts > 0) {
      parts.push(`原话 ${o.transcripts} 句（${o.days} 天）`);
    }
    if (o.events > 0) {
      parts.push(`事件 ${o.events} 件`);
    }
    if (o.items > 0) {
      parts.push(`待办/条目 ${o.items} 条`);
    }
    if (o.things > 0 || o.thingRecords > 0) {
      parts.push(`寻物 ${o.things} 样/${o.thingRecords} 条记录`);
    }
    if (o.topics > 0) {
      parts.push(`专题 ${o.topics} 场`);
    }
    if (o.marks > 0) {
      parts.push(`打点 ${o.marks} 个`);
    }
    if (o.diary > 0) {
      parts.push(`日记 ${o.diary} 篇`);
    }
    if (o.asks > 0) {
      parts.push(`问问会话 ${o.asks} 个`);
    }
    if (o.env > 0) {
      parts.push(`环境音 ${o.env} 条`);
    }
    if (o.locations > 0) {
      parts.push(`位置点 ${o.locations} 个`);
    }
    if (o.nights > 0) {
      parts.push(`睡眠 ${o.nights} 晚`);
    }
    if (o.voiceprints > 0) {
      parts.push(`声纹样本 ${o.voiceprints} 条`);
    }
    if (o.skillCards > 0 || o.skillRuns > 0) {
      parts.push(`技能卡 ${o.skillCards} 张/运行 ${o.skillRuns} 次`);
    }
    if (o.settings > 0) {
      parts.push(`设置 ${o.settings} 项`);
    }
    if (o.secrets > 0) {
      parts.push(`凭据 ${o.secrets} 个`);
    }
    return parts.length === 0 ? '未发现可导入的数据' : parts.join(' · ');
  }

  private static async convertBundle(ctx: common.Context, outerDir: string, supplied: string,
    workRoot: string, outDir: string, out: ConvertResult, includeSecrets: boolean): Promise<void> {
    out.kind = 'bundle';
    const stored = supplied.trim() ? '' : AppFlags.backupPassphrase;
    const state = await readState(outerDir, workRoot, stored, supplied);
    out.createdAt = state.manifest.at;
    const store = await readVolumes(outerDir, workRoot, state, stored, supplied);
    await OrigRestore.convertRows(ctx, store, outDir, out, state.files, state.settings, state.secrets, includeSecrets);
    out.ok = true;
  }

  private static async convertFull(ctx: common.Context, outerDir: string, workRoot: string,
    outDir: string, out: ConvertResult, includeSecrets: boolean): Promise<void> {
    out.kind = 'full';
    const dbSrc: string = `${outerDir}/databases/capture.db`;
    const tmpName: string = `orig_import_${Date.now()}.db`;
    // relationalStore.customDir 必须是相对 databaseDir 的目录名；实际库文件落在 databaseDir/rdb/<customDir>/<name>。
    const relDir: string = 'orig_import_tmp';
    const dbDir: string = `${ctx.databaseDir}/rdb/${relDir}`;
    const dbDst: string = `${dbDir}/${tmpName}`;
    ensureDir(dbDir);
    try {
      fileIo.copyFileSync(dbSrc, dbDst);
    } catch (e) {
      out.err = `无法复制原版数据库：${e}`;
      return;
    }
    const cfg: relationalStore.StoreConfig = {
      name: tmpName,
      securityLevel: relationalStore.SecurityLevel.S1,
      customDir: relDir,
    };
    let rdb: relationalStore.RdbStore | undefined = undefined;
    try {
      rdb = await relationalStore.getRdbStore(ctx, cfg);
      const tables: string[] = [
        'segments', 'import_records', 'import_fingerprints', 'transcript_lines', 'memory_events', 'memory_items', 'things', 'thing_records', 'thing_watch_state',
        'topics', 'topic_spans', 'topic_marks', 'marks', 'env_sounds', 'playback_rows', 'location_points', 'location_places',
        'nights', 'night_events', 'night_dreams', 'night_feedback', 'voiceprint_people', 'voiceprint_samples',
        'night_tags', 'night_tag_links', 'night_weeks', 'screen_app_names', 'screen_events', 'screen_coverage_gaps',
        'folder_recordings',
        'skill_cards', 'skill_runs', 'reviews', 'ask_conversations', 'ask_messages',
      ];
      const store: RowStore = new RowStore(workRoot);
      for (let t = 0; t < tables.length; t++) {
        const table: string = tables[t];
        try {
          const rs: relationalStore.ResultSet = await rdb.querySql(`SELECT * FROM ${table}`);
          while (rs.goToNextRow()) {
            const v: Record<string, Object> = {};
            const cols: number = rs.columnNames.length;
            for (let c = 0; c < cols; c++) {
              const col: string = rs.columnNames[c];
              const typ: relationalStore.ColumnType = rs.getColumnTypeSync(c);
              if (typ === relationalStore.ColumnType.BLOB) {
                const blob: Uint8Array = rs.getBlob(c);
                const b64: string = new util.Base64Helper().encodeToStringSync(blob);
                const wrap: Record<string, Object> = {};
                wrap['blob'] = b64;
                v[col] = wrap;
              } else if (typ === relationalStore.ColumnType.NULL) {
                v[col] = '';
              } else if (typ === relationalStore.ColumnType.INTEGER) {
                v[col] = rs.getLong(c);
              } else if (typ === relationalStore.ColumnType.REAL) {
                v[col] = rs.getDouble(c);
              } else {
                v[col] = rs.getString(c);
              }
            }
            store.add(table, v);
          }
          rs.close();
        } catch (e) {
          log('full_table_skip', `${table}:${e}`);
        }
      }
      let settings: Record<string, Object> = {};
      if (fileIo.accessSync(`${outerDir}/settings.json`)) {
        try {
          settings = JSON.parse(readText(`${outerDir}/settings.json`)) as Record<string, Object>;
        } catch (e) {
          // ignore
        }
      }
      let secrets: Record<string, Object> = {};
      if (fileIo.accessSync(`${outerDir}/secrets.json`)) {
        try {
          secrets = JSON.parse(readText(`${outerDir}/secrets.json`)) as Record<string, Object>;
        } catch (e) {
          // ignore
        }
      }
      const filesRoot: string = fileIo.accessSync(`${outerDir}/files`) ? `${outerDir}/files` : '';
      await OrigRestore.convertRows(ctx, store, outDir, out, filesRoot, settings, secrets, includeSecrets);
      out.ok = true;
    } catch (e) {
      out.err = `读取原版数据库失败：${e}`;
    } finally {
      try {
        if (rdb !== undefined) {
          await rdb.close();
        }
      } catch (e) {
        // ignore
      }
      try {
        for (let i = 0; i < 3; i++) {
          const suffix: string = i === 0 ? '' : (i === 1 ? '-wal' : '-shm');
          try {
            if (fileIo.accessSync(dbDst + suffix)) {
              fileIo.unlinkSync(dbDst + suffix);
            }
          } catch (e) {
            // ignore
          }
        }
      } catch (e) {
        // ignore
      }
    }
  }

  private static async convertRows(ctx: common.Context, store: RowStore, outDir: string, out: ConvertResult,
    filesRoot: string, settings: Record<string, Object>, secrets: Record<string, Object>, includeSecrets: boolean): Promise<void> {
    // 先准备好人物名映射、原话行映射
    const peopleName: Map<string, string> = new Map<string, string>();
    peopleName.set('0', '我');
    const people: Record<string, Object>[] = store.list('voiceprint_people');
    for (let i = 0; i < people.length; i++) {
      peopleName.set(txt(people[i]['id']), txt(people[i]['name']));
    }

    const links = await restoreMemories(outDir, out, store, peopleName);
    const evById = links.events;
    const lineRefById = links.lines;

    // ── 3. 寻物 things / thing_records ────────────────────────────────
    const thingRows: Record<string, Object>[] = store.list('things');
    const thingRecRows: Record<string, Object>[] = store.list('thing_records');
    const thingMap: Map<string, Record<string, Object>> = new Map<string, Record<string, Object>>();
    let maxThingSeq: number = 0;
    for (let i = 0; i < thingRows.length; i++) {
      const r: Record<string, Object> = thingRows[i];
      const id: string = txt(r['id']);
      const aliases: string[] = strArr(r['aliasesJson']);
      const row: Record<string, Object> = {};
      row['id'] = id;
      row['name'] = txt(r['name']);
      row['aliases'] = aliases;
      row['owner'] = txt(r['owner']);
      row['createdAt'] = intOf(r['createdAt']);
      row['updatedAt'] = intOf(r['updatedAt']);
      row['deleted'] = boolOf(r['deleted']);
      thingMap.set(id, row);
      maxThingSeq = Math.max(maxThingSeq, intOf(r['id']));
    }
    const thingRecOut: Record<string, Object>[] = [];
    for (let i = 0; i < thingRecRows.length; i++) {
      const r: Record<string, Object> = thingRecRows[i];
      const row: Record<string, Object> = {};
      const srcLine: number = intOf(r['sourceLineId']);
      row['id'] = txt(r['id']);
      row['thingId'] = intOf(r['thingId']) > 0 ? txt(r['thingId']) : '';
      row['name'] = txt(r['name']);
      row['action'] = txt(r['action']);
      row['place'] = txt(r['place']);
      row['who'] = txt(r['who']);
      row['owner'] = txt(r['owner']);
      row['at'] = intOf(r['at']);
      row['sourceLineId'] = txt(lineRefById.get(txt(srcLine))?.['id']);
      row['sourceText'] = txt(r['sourceText']);
      row['status'] = txt(r['status'], 'Pending');
      row['origin'] = txt(r['origin'], 'Live');
      row['explicit'] = boolOf(r['explicit']);
      row['sameAsId'] = intOf(r['sameAsId']) > 0 ? txt(r['sameAsId']) : '';
      row['createdAt'] = intOf(r['createdAt']);
      row['acceptedAt'] = intOf(r['acceptedAt']);
      row['aliases'] = strArr(r['aliasesJson']);
      thingRecOut.push(row);
      maxThingSeq = Math.max(maxThingSeq, intOf(r['id']));
    }
    const thingsFile: Record<string, Object> = {};
    thingsFile['seq'] = maxThingSeq;
    const thingsArr: Record<string, Object>[] = [];
    thingMap.forEach((v: Record<string, Object>) => {
      thingsArr.push(v);
    });
    thingsFile['things'] = thingsArr;
    thingsFile['records'] = thingRecOut;
    writeNative(outDir, 'things.json', JSON.stringify(thingsFile));
    const thingsState: Record<string, Object> = {};
    thingsState['watermark'] = 0;
    thingsState['enabled'] = true;
    thingsState['revision'] = 0;
    thingsState['failures'] = 0;
    thingsState['failedEnd'] = 0;
    writeNative(outDir, 'things_state.json', JSON.stringify(thingsState));
    out.things = thingsArr.length;
    out.thingRecords = thingRecOut.length;

    // ── 4. 专题 topics + spans + marks ───────────────────────────────
    const markRows: Record<string, Object>[] = store.list('marks');
    const topicLinks = new Map<string, Record<string, Object>>();
    const embedded = new Set<number>();
    for (const mark of markRows) {
      if (mark['topicMarkId'] && mark['source'] === 'Topic') topicLinks.set(txt(mark['topicMarkId']), mark);
    }
    const topicRows: Record<string, Object>[] = store.list('topics');
    const spanRows: Record<string, Object>[] = store.list('topic_spans');
    const topicMarkRows: Record<string, Object>[] = store.list('topic_marks');
    const spansByTopic: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
    for (let i = 0; i < spanRows.length; i++) {
      const tid: string = txt(spanRows[i]['topicId']);
      let arr: Record<string, Object>[] | undefined = spansByTopic.get(tid);
      if (arr === undefined) {
        arr = [];
        spansByTopic.set(tid, arr);
      }
      arr.push(spanRows[i]);
    }
    const tmarksByTopic: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
    for (let i = 0; i < topicMarkRows.length; i++) {
      const tid: string = txt(topicMarkRows[i]['topicId']);
      let arr: Record<string, Object>[] | undefined = tmarksByTopic.get(tid);
      if (arr === undefined) {
        arr = [];
        tmarksByTopic.set(tid, arr);
      }
      arr.push(topicMarkRows[i]);
    }
    const topicsOut: Record<string, Object>[] = [];
    let maxTopicId: number = 0;
    for (let i = 0; i < topicRows.length; i++) {
      const r: Record<string, Object> = topicRows[i];
      const idNum: number = intOf(r['id']);
      maxTopicId = Math.max(maxTopicId, idNum);
      const tid: string = txt(r['id']);
      const spansOut: Record<string, Object>[] = [];
      const sArr: Record<string, Object>[] | undefined = spansByTopic.get(tid);
      if (sArr !== undefined) {
        sArr.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['startAt']) - intOf(b['startAt']));
        for (let k = 0; k < sArr.length; k++) {
          const sp: Record<string, Object> = {};
          sp['startAt'] = intOf(sArr[k]['startAt']);
          sp['endAt'] = intOf(sArr[k]['endAt']);
          spansOut.push(sp);
        }
      }
      const marksOut: Record<string, Object>[] = [];
      const mArr: Record<string, Object>[] | undefined = tmarksByTopic.get(tid);
      if (mArr !== undefined) {
        mArr.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['at']) - intOf(b['at']));
        for (let k = 0; k < mArr.length; k++) {
          const tm: Record<string, Object> = {};
          tm['at'] = intOf(mArr[k]['at']);
          const linked = topicLinks.get(txt(mArr[k]['id']));
          if (linked && intOf(linked['at']) === tm['at']) {
            tm['id'] = intOf(linked['id']);
            tm['label'] = txt(linked['label']);
            tm['beforeMs'] = intOf(linked['beforeMillis'], 120000);
            tm['afterMs'] = intOf(linked['afterMillis'], 60000);
            embedded.add(intOf(linked['id']));
          }
          marksOut.push(tm);
        }
      }
      const evId: string = txt(r['eventId']);
      const ev: Record<string, Object> | undefined = evById.get(evId);
      const evDay: string = ev !== undefined ? dayKey(intOf(ev['startAt'])) : '';
      let summary: string = '';
      if (ev !== undefined) {
        summary = txt(ev['summary']);
        if (summary === '') {
          summary = txt(ev['title']);
        }
      }
      const topicCard = store.get('skill_cards', intOf(r['cardId']));
      if (!summary && topicCard && !topicCard['deletedAt']) summary = txt(topicCard['summary']);
      const plannedStart: number = intOf(r['plannedStartAt']);
      const plannedEnd: number = intOf(r['plannedEndAt']);
      const plannedMinutes: number = plannedEnd > plannedStart && plannedStart > 0 ?
        Math.ceil((plannedEnd - plannedStart) / 60000) : 0;
      const t: Record<string, Object> = {};
      t['id'] = idNum;
      t['kind'] = txt(r['kind'], 'Normal');
      t['name'] = txt(r['name']);
      const savedStatus = txt(r['status'], 'Ended');
      t['status'] = ['Running', 'Paused', 'Summarizing'].includes(savedStatus) ? 'Ended' : savedStatus;
      t['createdAt'] = intOf(r['createdAt']);
      t['plannedMinutes'] = plannedMinutes;
      t['plannedStartAt'] = plannedStart;
      t['plannedEndAt'] = plannedEnd;
      t['repeatMask'] = intOf(r['repeatRule']);
      t['endingNotifiedAt'] = intOf(r['endingNotifiedAt']);
      t['quietNotifiedAfter'] = intOf(r['quietNotifiedAfter']);
      t['spans'] = spansOut;
      t['marks'] = marksOut;
      t['summary'] = summary;
      t['sections'] = restoreSections(topicCard);
      if (topicCard) {
        t['sourceCard'] = restoreCard(topicCard, links.lines);
        t['sourceSummary'] = summary;
      }
      t['points'] = ev ? strArr(ev['pointsJson']) : [];
      t['organized'] = '';
      t['verbatim'] = '';
      t['eventDay'] = evDay;
      t['eventId'] = ev ? 'topic#' + idNum : '';
      t['provider'] = ev ? txt(ev['model']) : '';
      t['error'] = txt(r['error']);
      t['revision'] = intOf(r['revision']);
      t['starred'] = boolOf(r['starred']);
      t['digestCount'] = 0;
      t['lateTryAt'] = 0;
      topicsOut.push(t);
    }
    const topicsFile: Record<string, Object> = {};
    topicsFile['seq'] = maxTopicId;
    topicsFile['list'] = topicsOut;
    writeNative(outDir, 'topics.json', JSON.stringify(topicsFile));
    out.topics = topicsOut.length;

    // ── 5. 手动打点 marks ─────────────────────────────────────────────
    const marksOut: Record<string, Object>[] = [];
    let maxMarkId: number = 0;
    for (let i = 0; i < markRows.length; i++) {
      const r: Record<string, Object> = markRows[i];
      maxMarkId = Math.max(maxMarkId, intOf(r['id']));
      if (embedded.has(intOf(r['id']))) continue;
      const m: Record<string, Object> = {};
      m['id'] = intOf(r['id']);
      m['at'] = intOf(r['at']);
      m['beforeMs'] = intOf(r['beforeMillis'], 60000);
      m['afterMs'] = intOf(r['afterMillis'], 60000);
      m['label'] = txt(r['label']);
      m['source'] = txt(r['source'], 'Manual');
      m['createdAt'] = intOf(r['createdAt']);
      marksOut.push(m);
    }
    const marksFile: Record<string, Object> = {};
    marksFile['seq'] = maxMarkId;
    marksFile['list'] = marksOut;
    writeNative(outDir, 'marks.json', JSON.stringify(marksFile));
    out.marks = marksOut.length + embedded.size;

    // ── 7. 问问 ask_conversations / ask_messages → ask.json ───────────
    const convRows: Record<string, Object>[] = store.list('ask_conversations');
    const msgRows: Record<string, Object>[] = store.list('ask_messages');
    if (convRows.length > 0) {
      const msgsByConv: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
      for (let i = 0; i < msgRows.length; i++) {
        const cid: string = txt(msgRows[i]['conversationId']);
        let arr: Record<string, Object>[] | undefined = msgsByConv.get(cid);
        if (arr === undefined) {
          arr = [];
          msgsByConv.set(cid, arr);
        }
        arr.push(msgRows[i]);
      }
      const convsOut: Record<string, Object>[] = [];
      let maxConvId: number = 0;
      let lastConvId: number = 0;
      let lastConvAt: number = 0;
      for (let i = 0; i < convRows.length; i++) {
        const c: Record<string, Object> = convRows[i];
        const cid: string = txt(c['id']);
        maxConvId = Math.max(maxConvId, intOf(c['id']));
        const mArr: Record<string, Object>[] | undefined = msgsByConv.get(cid);
        const outMsgs: Record<string, Object>[] = [];
        let preview: string = '';
        let lastAt: number = intOf(c['createdAt']);
        if (mArr !== undefined) {
          mArr.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['at']) - intOf(b['at']));
          for (let k = 0; k < mArr.length; k++) {
            const mr: Record<string, Object> = mArr[k];
            const m: Record<string, Object> = {};
            m['id'] = intOf(mr['id']);
            // 原版 Room 里 AskRole 枚举落盘为 "User"/"Assistant"（首字母大写）；老测试里也有小写，
            // 统一按小写判定，否则原版备份导入后所有回答都会被当成用户气泡（#278 用户实测）。
            const roleRaw: string = txt(mr['role']).toLowerCase();
            m['role'] = (roleRaw === 'assistant' || roleRaw === 'ai') ? 'ai' : 'user';
            m['text'] = txt(mr['text']);
            restoreCitations(m, mr, links);
            m['at'] = intOf(mr['at']);
            m['streaming'] = false;
            m['progress'] = '';
            m['error'] = txt(mr['error']);
            outMsgs.push(m);
            if (m['role'] === 'user' && preview === '') {
              preview = txt(mr['text']);
            }
            lastAt = Math.max(lastAt, intOf(mr['at']));
          }
        }
        const co: Record<string, Object> = {};
        co['id'] = intOf(c['id']);
        co['title'] = txt(c['title']);
        co['createdAt'] = intOf(c['createdAt']);
        co['updatedAt'] = lastAt;
        co['preview'] = preview;
        co['msgs'] = outMsgs;
        convsOut.push(co);
        if (lastAt >= lastConvAt) {
          lastConvAt = lastAt;
          lastConvId = intOf(c['id']);
        }
      }
      const askFile: Record<string, Object> = {};
      askFile['seq'] = maxConvId + 1;
      askFile['currentId'] = lastConvId;
      askFile['convs'] = convsOut;
      writeNative(outDir, 'ask.json', JSON.stringify(askFile));
      out.asks = convsOut.length;
    }

    // ── 8. 环境声音 env_sounds → env_sounds.jsonl ─────────────────────
    restorePlayback(store, outDir);
    const segmentIds = restoredSegmentIds(store, links);
    const attached = new Set<number>(Array.from(segmentIds.keys()));
    const envLines = new RecordStream(outDir + '/env_sounds.jsonl');
    await store.visit('env_sounds', (r: Record<string, Object>) => {
      const day: string = dayKey(intOf(r['startAt']));
      const row: Record<string, Object> = {};
      restoreEnvironment(row, r, segmentIds);
      const key = intOf(r['segmentId']);
      attached.add(key);
      const segment = store.get('segments', key);
      if (segment) row['sourceStatus'] = txt(segment['status']);
      row['day'] = day;
      row['startAt'] = intOf(r['startAt']);
      row['endAt'] = intOf(r['endAt']);
      row['verdict'] = txt(r['verdict']);
      row['reason'] = txt(r['reason']);
      row['skipped'] = boolOf(r['skipped']);
      row['hold'] = false;
      row['markMedia'] = boolOf(r['markMedia']);
      row['restored'] = boolOf(r['restored']);
      row['reportedWrong'] = boolOf(r['reportedWrong']);
      row['elapsedMs'] = intOf(r['elapsedMs']);
      envLines.add(row);
      out.env++;
    });
    envLines.flush();
    await restoreScreenHistory(store, outDir);
    await restoreQuietSegments(outDir, store, attached);

    // ── 9. 位置 location_points / location_places ─────────────────────
    const lpRows: Record<string, Object>[] = store.list('location_points');
    const ptsByDay: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
    for (let i = 0; i < lpRows.length; i++) {
      const r: Record<string, Object> = lpRows[i];
      const day: string = dayKey(intOf(r['at']));
      let arr: Record<string, Object>[] | undefined = ptsByDay.get(day);
      if (arr === undefined) {
        arr = [];
        ptsByDay.set(day, arr);
      }
      const p: Record<string, Object> = {};
      p['t'] = intOf(r['at']);
      p['lat'] = intOf(r['lat']);
      p['lng'] = intOf(r['lng']);
      p['acc'] = intOf(r['accuracy'], 999);
      arr.push(p);
      out.locations++;
    }
    ptsByDay.forEach((arr: Record<string, Object>[], day: string) => {
      arr.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['t']) - intOf(b['t']));
      writeNative(outDir, `location/points-${day}.json`, JSON.stringify(arr));
    });
    const placeRows: Record<string, Object>[] = store.list('location_places');
    if (placeRows.length > 0) {
      const cache: Record<string, Object>[] = [];
      const manual: Record<string, Object>[] = [];
      for (let i = 0; i < placeRows.length; i++) {
        const r: Record<string, Object> = placeRows[i];
        const parts = txt(r['cell']).replace(/^m:/, '').split(',');
        const lat = intOf(r['lat'], Number(parts[0]));
        const lng = intOf(r['lng'], Number(parts[1]));
        if (!Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180) continue;
        const key = lat.toFixed(3) + ',' + lng.toFixed(3);
        const pc: Record<string, Object> = {};
        pc['key'] = key;
        pc['lat'] = lat;
        pc['lng'] = lng;
        pc['name'] = txt(r['name']);
        pc['address'] = txt(r['address']);
        pc['source'] = txt(r['source']);
        pc['at'] = intOf(r['at']);
        if (boolOf(r['home']) || ['手动', 'Manual'].includes(txt(r['source']))) {
          const mp: Record<string, Object> = {};
          mp['lat'] = lat;
          mp['lng'] = lng;
          mp['name'] = txt(r['name']);
          mp['home'] = boolOf(r['home']);
          mp['at'] = intOf(r['at']);
          manual.push(mp);
        } else {
          cache.push(pc);
        }
      }
      writeNative(outDir, 'location/place_cache.json', JSON.stringify(cache));
      if (manual.length > 0) {
        writeNative(outDir, 'location/manual_places.json', JSON.stringify(manual));
      }
    }

    // ── 10. 夜间睡眠 nights / night_events / night_dreams ─────────────
    restoreSleepHistory(outDir, store);
    const nightRows: Record<string, Object>[] = store.list('nights');
    const neRows: Record<string, Object>[] = store.list('night_events');
    const ndRows: Record<string, Object>[] = store.list('night_dreams');
    const neByNight: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
    for (let i = 0; i < neRows.length; i++) {
      const nid: string = txt(neRows[i]['nightId']);
      if (boolOf(neRows[i]['vetoed'])) {
        continue;
      }
      let arr: Record<string, Object>[] | undefined = neByNight.get(nid);
      if (arr === undefined) {
        arr = [];
        neByNight.set(nid, arr);
      }
      arr.push(neRows[i]);
    }
    const ndByNight: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
    for (let i = 0; i < ndRows.length; i++) {
      const nid: string = txt(ndRows[i]['nightId']);
      let arr: Record<string, Object>[] | undefined = ndByNight.get(nid);
      if (arr === undefined) {
        arr = [];
        ndByNight.set(nid, arr);
      }
      arr.push(ndRows[i]);
    }
    for (let i = 0; i < nightRows.length; i++) {
      const r: Record<string, Object> = nightRows[i];
      const nid: string = txt(r['id']);
      const startMs: number = intOf(r['start']);
      const endMs: number = intOf(r['end']);
      const stateRaw: string = txt(r['state']);
      let state: string = 'done';
      if (['Interrupted', 'interrupted', 'Active', 'Provisional'].includes(stateRaw)) {
        state = 'interrupted';
      } else if (stateRaw === 'Recording' || stateRaw === 'recording') {
        state = 'interrupted';
      } else if (stateRaw === 'Ending' || stateRaw === 'ending') {
        state = 'done';
      }
      let payload: Record<string, Object> | undefined = undefined;
      try {
        payload = parseObj(r['payload']);
      } catch (e) {
        payload = undefined;
      }
      const eventsOut: Record<string, Object>[] = [];
      let snoreMs: number = 0;
      let coughCount: number = 0;
      let talkCount: number = 0;
      let loudCount: number = 0;
      const evArr: Record<string, Object>[] | undefined = neByNight.get(nid);
      if (evArr !== undefined) {
        evArr.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['start']) - intOf(b['start']));
        for (let k = 0; k < evArr.length; k++) {
          const er: Record<string, Object> = evArr[k];
          const kindRaw: string = txt(er['kind']);
          const kind = sleepKind(kindRaw);
          if (!kind) continue;
          let ep: Record<string, Object> | undefined = undefined;
          try {
            ep = parseObj(er['payload']);
          } catch (e) {
            ep = undefined;
          }
          const eStart: number = intOf(er['start']);
          const eEnd: number = intOf(er['end']);
          const ev: Record<string, Object> = {};
          ev['kind'] = kind;
          ev['startMs'] = eStart;
          ev['endMs'] = eEnd;
          ev['score'] = intOf(er['certainty']);
          ev['aboveDb'] = 0;
          ev['clip'] = '';
          ev['bytes'] = 0;
          ev['text'] = '';
          ev['mine'] = false;
          if (kindRaw === 'Playback') ev['label'] = 'media';
          if (ep !== undefined) {
            ev['aboveDb'] = intOf(ep['aboveBackgroundDb'], 0);
            if (txt(ep['text']) !== '') {
              ev['text'] = txt(ep['text']);
            }
            if (boolOf(ep['mine'])) {
              ev['mine'] = true;
            }
            if (txt(ep['feedback']) !== '' && txt(ep['feedback']) !== 'None') {
              ev['feedback'] = txt(ep['feedback']).toLowerCase();
            }
          }
          if (ev['feedback'] === 'no') ev['label'] = 'ignored';
          else if (kind === 'talk' && boolOf(ev['mine'])) ev['label'] = 'talk';
          eventsOut.push(ev);
          if (ev['label'] === 'ignored') continue;
          const dur: number = Math.max(0, eEnd - eStart);
          if (kind === 'snore') {
            snoreMs += dur;
          } else if (kind === 'cough') {
            coughCount++;
          } else if (kind === 'talk' && ev['label'] === 'talk') {
            talkCount++;
          } else if (kind === 'loud') {
            loudCount++;
          }
        }
      }
      const dreamsOut: Record<string, Object>[] = [];
      const dArr: Record<string, Object>[] | undefined = ndByNight.get(nid);
      if (dArr !== undefined) {
        dArr.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['at']) - intOf(b['at']));
        for (let k = 0; k < dArr.length; k++) {
          const dr: Record<string, Object> = dArr[k];
          let dp: Record<string, Object> | undefined = undefined;
          try {
            dp = parseObj(dr['payload']);
          } catch (e) {
            dp = undefined;
          }
          const text: string = dp !== undefined ? txt(dp['text']) : '';
          if (text.trim() === '') {
            continue;
          }
          const dm: Record<string, Object> = {};
          dm['id'] = txt(dr['id']);
          dm['at'] = intOf(dr['at']);
          dm['text'] = text;
          dreamsOut.push(dm);
        }
      }
      const meta: Record<string, Object> = {};
      meta['sourceNight'] = intOf(r['id']);
      meta['sourceKind'] = txt(r['kind'], 'night');
      meta['sourceWindow'] = txt(r['windowId'], 'night');
      if (/^\d{4}-\d\d-\d\d$/.test(txt(r['date']))) meta['sourceDate'] = r['date'];
      if (payload) meta['sourceSummary'] = payload;
      meta['startMs'] = startMs;
      meta['endMs'] = endMs;
      meta['chunks'] = [];
      meta['bytes'] = 0;
      meta['state'] = state;
      meta['events'] = eventsOut;
      const summary: Record<string, Object> = {};
      summary['snoreMs'] = intOf(payload?.['snoreMillis'], snoreMs);
      summary['coughCount'] = intOf(payload?.['coughCount'], coughCount);
      summary['talkCount'] = intOf(payload?.['talkCount'], talkCount);
      summary['snoreBreaks'] = intOf(payload?.['snoreBreaks']);
      summary['awakeCount'] = intOf(payload?.['awakeCount']);
      summary['awakeMillis'] = intOf(payload?.['awakeMillis']);
      summary['loudCount'] = loudCount;
      summary['windows'] = 1;
      if (dreamsOut.length > 0) {
        meta['dreams'] = dreamsOut;
      }
      meta['summary'] = summary;
      meta['source'] = 'pcm-events';
      meta['confirmed'] = true;
      // 用 startMs 生成符合 SleepStore.list 目录名规则 yyyyMMdd-HHmmss 的 id
      const sd: Date = new Date(startMs);
      const sid: string = `${sd.getFullYear()}${pad2(sd.getMonth() + 1)}${pad2(sd.getDate())}-` +
        `${pad2(sd.getHours())}${pad2(sd.getMinutes())}${pad2(sd.getSeconds())}`;
      meta['id'] = sid;
      writeNative(outDir, `sleep/${sid}/meta.json`, JSON.stringify(meta));
      out.nights++;
    }

    // ── 11. 声纹 voiceprint_people / voiceprint_samples ────────────────
    out.voiceprints = restoreSpeakers(outDir, store, peopleName);

    // ── 12. 技能卡 / 运行记录 ──────────────────────────────────────────
    const scRows: Record<string, Object>[] = store.list('skill_cards');
    const bound = new Set<number>();
    for (const session of topicRows.concat(store.list('import_records'))) {
      if (session['cardId']) bound.add(intOf(session['cardId']));
    }
    const cardsOut: Record<string, Object>[] = [];
    for (let i = 0; i < scRows.length; i++) {
      const r: Record<string, Object> = scRows[i];
      if (bound.has(intOf(r['id']))) continue;
      cardsOut.push(restoreCard(r, links.lines) as Object as Record<string, Object>);
      out.skillCards++;
    }
    if (cardsOut.length > 0) {
      const cf: Record<string, Object> = {};
      cf['cards'] = cardsOut;
      writeNative(outDir, 'skills/cards.json', JSON.stringify(cf));
    }
    const srRows: Record<string, Object>[] = store.list('skill_runs');
    const runsOut: Record<string, Object>[] = [];
    for (let i = 0; i < srRows.length; i++) {
      const r: Record<string, Object> = srRows[i];
      const run: Record<string, Object> = {};
      run['id'] = txt(r['id']);
      run['skillId'] = txt(r['skillId']);
      run['date'] = normalDay(r['date']);
      run['at'] = intOf(r['at']);
      run['trigger'] = txt(r['kind'], 'auto');
      run['result'] = boolOf(r['ok']) ? (txt(r['result']) === 'nothing' ? 'nothing' : 'cards') : 'failed';
      run['detail'] = txt(r['result']);
      run['cardCount'] = 0;
      run['discarded'] = 0;
      run['tokens'] = intOf(r['tokens']);
      runsOut.push(run);
      out.skillRuns++;
    }
    if (runsOut.length > 0) {
      const rf: Record<string, Object> = {};
      rf['runs'] = runsOut;
      writeNative(outDir, 'skills/runs.json', JSON.stringify(rf));
    }
    restoreAssets(filesRoot, outDir);

    // ── 13. 设置 / 凭据 ───────────────────────────────────────────────
    const prefs: Record<string, Object> = mapSettings(settings);
    // 即便旧包不含偏好也需要重置整理水位，避免把新导入的记录当作已处理。
    const sf: Record<string, Object> = { 'prefs': prefs };
    writeNative(outDir, 'settings.json', JSON.stringify(sf));
    out.settings = Object.keys(prefs).length;
    const marksJson = mapMarks(settings);
    if (marksJson) writeNative(outDir, 'mark_settings.json', marksJson);
    const built: ConvertedSecrets = buildSecrets(settings, includeSecrets ? secrets : {});
    if (includeSecrets && built.providersJson !== '') {
      writeNative(outDir, 'providers.json', built.providersJson);
      out.secrets = built.secretCount;
    }
    if (built.hotwordsJson !== '') {
      writeNative(outDir, 'hotwords.json', built.hotwordsJson);
    }
    // 原版整理指令、原声保留策略、环境声音偏好：鸿蒙分文件存，不在 prefs 里。
    const rulesText: string = mapDigestRules(settings);
    if (rulesText !== '') {
      writeNative(outDir, 'digest_rules.txt', rulesText);
    }
    const retentionJson: string = mapRetention(settings);
    if (retentionJson !== '') {
      writeNative(outDir, 'retention.json', retentionJson);
    }
    const envSoundJson: string = mapEnvSound(settings);
    if (envSoundJson !== '') {
      writeNative(outDir, 'env-sound.json', envSoundJson);
    }

    // 未映射表提示（便于排查，不阻断）
    const unmapped: string[] = [];
    store.tables.forEach((_v: Map<string, Record<string, Object>>, table: string) => {
      const known: string[] = [
        'segments', 'import_records', 'import_fingerprints', 'transcript_lines', 'memory_events', 'memory_items', 'things', 'thing_records', 'thing_watch_state',
        'topics', 'topic_spans', 'topic_marks', 'marks', 'env_sounds', 'playback_rows', 'location_points', 'location_places',
        'nights', 'night_events', 'night_dreams', 'night_feedback', 'voiceprint_people', 'voiceprint_samples',
        'night_tags', 'night_tag_links', 'night_weeks', 'screen_app_names', 'screen_events', 'screen_coverage_gaps',
        'folder_recordings',
        'skill_cards', 'skill_runs', 'reviews', 'ask_conversations', 'ask_messages',
      ];
      if (known.indexOf(table) < 0) {
        unmapped.push(table);
      }
    });
    unmapped.sort();
    out.unmapped = unmapped.join(',');
  }
}
