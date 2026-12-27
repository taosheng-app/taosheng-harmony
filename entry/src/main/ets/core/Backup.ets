/**
 * P0 备份：整包 zip（manifest.json + transcripts + digest + segments 索引 + 脱敏 secrets）。
 * 命名与目录对齐原版：resound-full-<yyyy-MM-dd-HHmm-ssSSS>-<uuid8>.zip
 * 远程：WebDAV PUT 到 backupRoot/history/；正式切换后 backupRoot 为
 * /dav/Resound-Backup/（与涛声原版一致），测试包才用 /dav/Resound-Test-Backup/。
 * 音频段不进备份（与原版一致）。
 */
import { ImportArchive, IMPORT_INDEX } from './imports/ImportArchive';
import { FileUse } from './FileUse';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { writeZip } from 'libtaobackup.so';
import { fileHash, MAX_UNPACKED, unpackVolume, volumeFiles, writeVolumeText } from './backup/VolumeFiles';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Nutstore, PutResult } from './Nutstore';
import { BackupDelta, BaseRecord, DeltaFile, DeltaPlan } from './BackupDelta';
import { Settings, AppFlags } from './Settings';
import { BackupCatalog } from './backup/BackupCatalog';
import { cryptVolume } from './backup/VolumeCipher';
import { PortableBackup } from './backup/PortableBackup';
import { BackupScope, BACKUP_SCOPE_VERSION, SETTINGS_EXPORT_NAME } from './BackupScope';
import { BackupStage, StagePoolResult, StagedEntry } from './BackupStage';
import { Slicer } from './Coop';
import { ProviderStorage } from './ProviderStorage';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

/** 分块哈希的块大小（1MB）：主线程每次只占这么多堆，不随文件大小增长。 */
const HASH_CHUNK_BYTES: number = 1024 * 1024;

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function pad3(n: number): string {
  return n < 10 ? `00${n}` : (n < 100 ? `0${n}` : `${n}`);
}

function stamp(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}-` +
    `${pad2(d.getHours())}${pad2(d.getMinutes())}-${pad2(d.getSeconds())}${pad3(d.getMilliseconds())}`;
}

interface ManifestFile {
  path: string;
  size: number;
  sha256: string;
}

interface Manifest {
  format: number;
  createdAt: number;
  appVersion: string;
  databaseVersion: number;
  files: ManifestFile[];
  /** format 2（增量）才有：基准包名 */
  baseName?: string;
  /** format 2：这次进包（变了）的文件相对路径 */
  changed?: string[];
  /** format 2：基准里有、现在没了，恢复时要删的文件 */
  deleted?: string[];
  /** D1 范围版本；旧包无此字段按 legacy 三目录解析 */
  scope?: string;
  /** 本包是否口令加密（不含口令本身） */
  encrypted?: boolean;
  /** 包内是否含凭据类文件（push_email/providers） */
  hasSecrets?: boolean;
}

export interface BackupResult {
  ok: boolean;
  localPath: string;
  remotePath: string;
  bytes: number;
  files: number;
  err: string;
  code: number;
  /** 这次是增量包还是全量包 */
  incremental: boolean;
  /** 增量省下的字节（全量原始字节 - 增量包字节），全量时为 0 */
  saved: number;
  /** 数据和上次全量一模一样，什么都没做（不打包、不上传） */
  unchanged: boolean;
}

interface StageData {
  files: ManifestFile[];
  hasSecrets: boolean;
}

export interface SnapshotResult {
  ok: boolean;
  zipPath: string;
  files: number;
  manifestSha: string;
  err: string;
}

/** #263 “导出一份”的结果：对齐原版导出（系统保存位置 + 完整包，有口令则加密）。 */
export interface ExportOutcome {
  ok: boolean;
  err: string;
  bytes: number;
  encrypted: boolean;
}

export class Backup {
  /** 单次收集（拷贝到 staging）的体积上限；超出即中止本次备份，保护主线程。 */
  private static readonly STAGE_MAX_BYTES: number = 256 * 1024 * 1024;
  /** 本会话内已确认存在的 history/ 目录（按 base|账号|backupRoot 记账，换配置会重做 MKCOL）。 */
  private static historyDirKey: string = '';

  private static active: boolean = false;

  static busy(): boolean {
    return Backup.active;
  }

  static async run(ctx: common.Context, cloud: boolean = AppFlags.cloudBackup === true): Promise<BackupResult> {
    if (Backup.active || AppFlags.backupLocked || (cloud && !Nutstore.load(ctx))) {
      return {
        ok: false, localPath: '', remotePath: '', bytes: 0, files: 0, code: 0, err: 'backup_unavailable',
        incremental: false, saved: 0, unchanged: false
      };
    }
    Backup.active = true;
    try {
      return await FileUse.during<BackupResult>(() => Backup.runWithFiles(ctx, cloud));
    } finally {
      Backup.active = false;
    }
  }

  private static async runWithFiles(ctx: common.Context, cloud: boolean): Promise<BackupResult> {
    const out: BackupResult = {
      ok: false, localPath: '', remotePath: '', bytes: 0, files: 0, err: '', code: 0,
      incremental: false, saved: 0, unchanged: false,
    };
    const staging = ctx.filesDir + '/backup-staging';
    const dStaging = ctx.filesDir + '/backup-delta-staging';
    const temp = ctx.cacheDir + '/daily-working.zip';
    const backups: string = `${ctx.filesDir}/backups`;
    // 加密域必须在收集前确定：凭据文件只在加密包内收集；加密域变化时也不能复用旧增量基准。
    const pass: string = AppFlags.backupPassphrase;
    const encrypted: boolean = pass !== '';
    try {
      if (!fileIo.accessSync(backups)) {
        fileIo.mkdirSync(backups, true);
      }
      Backup.reset(staging);
      // #263：收集改为时间片协作（内部 await 让出 UI 线程），结果与同步写法完全一致
      const staged: StageData = await Backup.stageUserData(ctx, staging, encrypted);
      const files: ManifestFile[] = staged.files;
      const hasSecrets: boolean = staged.hasSecrets;

      const manifest: Manifest = {
        format: 1,
        createdAt: Date.now(),
        appVersion: '0.1.0-mvp',
        databaseVersion: 0,
        files: files,
        scope: BACKUP_SCOPE_VERSION,
        encrypted: encrypted,
        hasSecrets: hasSecrets,
      };
      Backup.writeText(`${staging}/manifest.json`, JSON.stringify(manifest));
      out.files = files.length;

      // ---- P2：先看能不能走增量（基准 = 最近一次全量包，7 天内） ----
      const now: number = Date.now();
      const base: BaseRecord | undefined = BackupDelta.loadBase(ctx);
      let rawBytes: number = 0;
      for (let i = 0; i < files.length; i++) {
        rawBytes += files[i].size;
      }
      let plan: DeltaPlan | undefined = undefined;
      // 「要不要再备一次」跟上次成功备份比，不跟基准包比：
      // 基准包是几天前的全量，只要数据相对它变过就永远不等于它，
      // 于是每点一次备份都会重复打出一个内容完全相同的包（真机上连点两次就复现了）。
      if (base && (!cloud || (base.remote && base.lastRemote)) && (base.encrypted === true) === encrypted && fileIo.accessSync(backups + '/' + base.name) &&
        fileIo.accessSync(backups + '/' + (base.lastName || base.name)) && BackupDelta.sameAsSnap(files, base.lastSnap)) {
        Backup.reset(staging);
        out.ok = true;
        out.unchanged = true;
        out.files = files.length;
        out.bytes = 0;
        // 数据与上次成功备份完全一致 = 当前状态已有成功备份兜底。
        // #264：手动「立即备份」走此分支时也必须推进 lastBackupAt，否则设置体检永远报“备份没成功”。
        Settings.saveLastBackupAt(ctx, now);
        if (cloud) Settings.saveLastCloudBackupAt(ctx, now);
        log('backup_unchanged', `${files.length}`);
        return out;
      }
      // 加密域不同（明文↔设口令）时清单的敏感文件集合会整体变化，走增量会把密钥误判为删除，
      // 因此这一次强制全量并重建基准。旧基准无 encrypted 字段时按明文域归一。
      const baseEncrypted: boolean = base !== undefined && base.encrypted === true;
      if (base && (!cloud || base.remote) && fileIo.accessSync(backups + '/' + base.name) && BackupDelta.baseUsable(base, now) && baseEncrypted === encrypted) {
        plan = BackupDelta.plan(files, base as BaseRecord, rawBytes);
        log('backup_delta_plan', `${plan.usable}:${plan.reason}`);
      } else if (BackupDelta.baseUsable(base, now)) {
        log('backup_delta_base', 'encryption-domain-changed-full');
      } else {
        log('backup_delta_base', 'none-or-expired');
      }

      const uuid: string = util.generateRandomUUID(false).replace(/-/g, '').substring(0, 8);
      let name: string = `resound-full-${stamp(now)}-${uuid}`;
      let uploadPath: string = staging;
      if (plan !== undefined && plan.usable) {
        // 增量包：只放变了的文件，manifest 带全量清单 + changed + deleted
        Backup.reset(dStaging);
        const copied: number = BackupDelta.stageChanged(staging, dStaging, plan.changed);
        const dManifest: Manifest = {
          format: 2,
          createdAt: now,
          appVersion: '0.1.0-mvp',
          databaseVersion: 0,
          files: files,
          baseName: plan.baseName,
          changed: plan.changed,
          deleted: plan.deleted,
          scope: BACKUP_SCOPE_VERSION,
          encrypted: encrypted,
          hasSecrets: hasSecrets,
        };
        BackupDelta.writeText(`${dStaging}/manifest.json`, JSON.stringify(dManifest));
        BackupDelta.writeText(`${dStaging}/README.md`,
          `# 涛声鸿蒙增量备份\n\n本包相对 ${plan.baseName} 只含 ${copied} 个变化的文件。恢复时必须先有基准包。\n`);
        name = `resound-inc-${stamp(now)}-${uuid}`;
        uploadPath = dStaging;
        out.incremental = true;
        log('backup_delta_staged', `${copied}/${plan.changed.length}`);
      }

      const packagedName = name + (encrypted ? '.zip.enc' : '.zip');
      const localPath = backups + '/' + packagedName;
      Backup.unlinkQuiet(temp);
      await writeZip(uploadPath, volumeFiles(uploadPath), temp);
      if (encrypted) await cryptVolume(true, temp, localPath, '', pass);
      else fileIo.renameSync(temp, localPath);
      if (out.incremental && plan) BackupCatalog.remember(backups, packagedName, plan.baseName);
      out.localPath = localPath;
      out.bytes = fileIo.statSync(localPath).size;
      log('backup_zip', `${packagedName}:${out.bytes}`);
      if (out.incremental) {
        out.saved = Math.max(0, rawBytes - out.bytes);
      }

      if (cloud) {
        // 目录不存在时 PUT 必然 409，先确保 history/ 在；同一账号+目录本会话确认过一次就不再 MKCOL
        // （每次备份都 MKCOL 两轮要 ~0.7s，坚果云对重复 MKCOL 的响应很慢）。
        const dirKey: string = `${Nutstore.base}|${Nutstore.account}|${Nutstore.backupRoot}`;
        if (Backup.historyDirKey !== dirKey) {
          const dirOk: boolean = await Nutstore.ensureDir('history/');
          if (dirOk) {
            Backup.historyDirKey = dirKey;
          }
        }
        const rel: string = `history/${packagedName}`;
        const r: PutResult = await Nutstore.putBackupFile(rel, localPath);
        out.code = r.code;
        out.ok = r.ok;
        out.remotePath = rel;
        if (!r.ok) {
          out.err = r.err;
        }
        log('backup_upload', `${rel}:${r.code}`);
        if (r.ok && !await Backup.recordIndex(ctx, packagedName, out.bytes)) {
          out.ok = false;
          out.err = 'index_upload';
        }
      } else {
        out.ok = true;
      }
      if (out.ok && !AppFlags.backupLocked && pass === AppFlags.backupPassphrase) {
        if (out.incremental) {
          BackupDelta.touchLast(ctx, packagedName, files, cloud);
        } else {
          const rec: BaseRecord = {
            name: packagedName, bytes: out.bytes, createdAt: now, files: files,
            lastSnap: files, lastName: packagedName, encrypted: encrypted, remote: cloud, lastRemote: cloud
          };
          BackupDelta.saveBase(ctx, rec);
        }
        Settings.saveLastBackupAt(ctx, Date.now());
        if (cloud) Settings.saveLastCloudBackupAt(ctx, Date.now());
        Backup.prune(ctx, backups);
      }
      return out;
    } catch (e) {
      const err = e as BusinessError;
      out.err = `${err.code}:${err.message}`;
      log('backup_error', 1);
      return out;
    } finally {
      Backup.cleanDir(staging);
      Backup.cleanDir(dStaging);
      Backup.unlinkQuiet(temp);
    }
  }

  /**
   * 对齐原版“导出一份”：把当前数据打一份**完整**包（与备份同口径：同一白名单、同一 manifest、
   * 有口令就加密），写进系统保存选择器挑中的 URI（原版 CreateDocument("application/zip")，
   * 默认文件名 resound-YYYY-MM-DD.zip）。不写备份历史/索引、不动增量基准、不上传。
   * 临时文件放 cacheDir（不属于 filesDir 的“存储占用”口径，不污染统计）。
   */
  static async exportPackage(ctx: common.Context, uri: string, portable: boolean = true): Promise<ExportOutcome> {
    return FileUse.during<ExportOutcome>(() => Backup.exportPackageWithFiles(ctx, uri, portable));
  }

  private static async exportPackageWithFiles(ctx: common.Context, uri: string, portable: boolean): Promise<ExportOutcome> {
    const out: ExportOutcome = { ok: false, err: '', bytes: 0, encrypted: false };
    const work: string = `${ctx.cacheDir}/export-work`;
    const volumes = `${ctx.cacheDir}/export-volumes`;
    const plainZip: string = `${ctx.cacheDir}/export-plain.zip`;
    const encZip: string = `${ctx.cacheDir}/export-plain.zip.enc`;
    const slicer: Slicer = new Slicer();
    try {
      if (AppFlags.backupLocked) throw new Error('backup_locked');
      Backup.cleanDir(work);
      fileIo.mkdirSync(work, true);
      const pass: string = AppFlags.backupPassphrase;
      const encrypted: boolean = pass !== '';
      out.encrypted = encrypted;
      const staged: StageData = await Backup.stageUserData(ctx, work, encrypted);
      await slicer.yieldNow();
      if (portable) {
        Backup.cleanDir(volumes);
        Backup.unlinkQuiet(plainZip);
        out.bytes = await PortableBackup.write(work, volumes, plainZip, pass);
        await Backup.copyToUri(plainZip, uri);
        out.ok = true;
        return out;
      }
      const manifest: Manifest = {
        format: 1,
        createdAt: Date.now(),
        appVersion: '0.1.0-mvp',
        databaseVersion: 0,
        files: staged.files,
        scope: BACKUP_SCOPE_VERSION,
        encrypted: encrypted,
        hasSecrets: staged.hasSecrets,
      };
      Backup.writeText(`${work}/manifest.json`, JSON.stringify(manifest));
      Backup.unlinkQuiet(plainZip);
      await writeZip(work, volumeFiles(work), plainZip);
      let src: string = plainZip;
      if (encrypted) {
        Backup.unlinkQuiet(encZip);
        await cryptVolume(true, plainZip, encZip, '', pass);
        src = encZip;
      }
      out.bytes = fileIo.statSync(src).size;
      await Backup.copyToUri(src, uri);
      out.ok = true;
      log('backup_export', `${out.bytes}:${encrypted ? 1 : 0}`);
      return out;
    } catch (e) {
      const err = e as BusinessError;
      out.err = err !== undefined && err.message !== undefined && `${err.message}` !== '' ? `${err.message}` : `${e}`;
      log('backup_export_error', 1);
      return out;
    } finally {
      Backup.cleanDir(work);
      Backup.cleanDir(volumes);
      Backup.unlinkQuiet(plainZip);
      Backup.unlinkQuiet(encZip);
    }
  }

  private static unlinkQuiet(p: string): void {
    try {
      if (fileIo.accessSync(p)) {
        fileIo.unlinkSync(p);
      }
    } catch (e) {
      // 临时文件删不掉不影响主流程
    }
  }

  /** 把文件写进 picker 返回的 URI。优先按 fd 异步拷（copyFile 接受 fd）；失败再用 1MB 分块读写兜底。 */
  private static async copyToUri(src: string, uri: string): Promise<void> {
    let f: fileIo.File | null = null;
    try {
      f = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      await fileIo.copyFile(src, f.fd);
      if (fileIo.statSync(f.fd).size !== fileIo.statSync(src).size) throw new Error('Short backup write');
      return;
    } catch (e) {
      log('backup_export_copy_fd_warn', 1);
    } finally {
      if (f !== null) {
        try {
          fileIo.closeSync(f);
        } catch (e) {
          // 关闭失败不影响已写入的数据
        }
      }
    }
    // 兜底也分块（1MB）拷：不再整文件入堆，几十 MB 的导出包也不会顶高内存。
    const st: fileIo.Stat = fileIo.statSync(src);
    const chunk: ArrayBuffer = new ArrayBuffer(HASH_CHUNK_BYTES);
    const rf: fileIo.File = fileIo.openSync(src, fileIo.OpenMode.READ_ONLY);
    try {
      const wf = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        let done = 0;
        while (done < st.size) {
          const want = Math.min(HASH_CHUNK_BYTES, st.size - done);
          const got = fileIo.readSync(rf.fd, chunk, { offset: done, length: want });
          if (got <= 0) throw new Error('Short backup read');
          if (fileIo.writeSync(wf.fd, chunk, { offset: done, length: got }) !== got) {
            throw new Error('Short backup write');
          }
          done += got;
        }
        fileIo.fsyncSync(wf.fd);
        if (fileIo.statSync(wf.fd).size !== st.size) throw new Error('Short backup write');
      } finally {
        fileIo.closeSync(wf);
      }
    } finally {
      fileIo.closeSync(rf);
    }
  }

  private static readTextRaw(path: string): string {
    if (!fileIo.accessSync(path)) {
      return '';
    }
    // 必须 UTF-8 解码：写入端是 writeSync(string)=UTF-8，逐字节 Latin-1 会让中文名双重编码
    return fileIo.readTextSync(path);
  }

  /** 历史索引：一行一个包（name/bytes/at），本地留一份 + 推一份到远端。 */
  private static async recordIndex(ctx: common.Context, name: string, bytes: number): Promise<boolean> {
    try {
      const p: string = `${ctx.filesDir}/backups/index.jsonl`;
      let body: string = Backup.readTextRaw(p);
      if (body !== '' && !body.endsWith('\n')) {
        body += '\n';
      }
      const rec: string = JSON.stringify({ name: name, bytes: bytes, at: Date.now(), remote: true });
      body += `${rec}\n`;
      const r: PutResult = await Nutstore.putBackup('history/index.jsonl', body);
      if (r.ok) Backup.writeText(p, body);
      log('backup_index_put', `${r.code}`);
      return r.ok;
    } catch (e) {
      log('backup_index_error', 1);
      return false;
    }
  }

  private static reset(dir: string): void {
    try {
      if (fileIo.accessSync(dir)) {
        fileIo.rmdirSync(dir);
      }
    } catch (e) {
      log('backup_reset_warn', `${e}`);
    }
    fileIo.mkdirSync(dir, true);
  }

  /**
   * 把当前用户数据收集到已 reset 的 staging：递归文件 + 合成段索引 + 非密设置 + README。
   * 常规备份（run）与恢复前强制快照（localSnapshot）共用同一收集口径，避免两份白名单漂移。
   * #263：拷贝+哈希+段索引整段进 TaskPool（BackupStage）；主线程只做列目录（~131ms）+ settings/README。
   * TaskPool 不可用时退回下面的主线程路径（口径完全一致，备份功能不会因此失效）。
   */
  static async stageUserData(ctx: common.Context, staging: string, encrypted: boolean,
    rollbackOnly: boolean = false): Promise<StageData> {
    BackupDelta.ensureDir(`${staging}/segments`);
    const files: ManifestFile[] = [];
    let hasSecrets: boolean = false;
    const rels: string[] = BackupScope.listRelFiles(ctx.filesDir, encrypted);
    for (let i = 0; i < rels.length; i++) {
      if (BackupScope.isSensitive(rels[i])) {
        hasSecrets = true;
      }
    }

    // 在任务池开始前做一致快照，防止清单复制后、取密钥前恰好有人修改了服务商。
    // 回滚快照要精确还原本机待确认记录。日常备份只收已完成的历史，绝不跨设备恢复上传意图。
    const importIndex = rels.indexOf(IMPORT_INDEX);
    if (importIndex >= 0 && !rollbackOnly) {
      rels.splice(importIndex, 1);
      const staged = `${staging}/${IMPORT_INDEX}`;
      Backup.writeText(staged, ImportArchive.exportHistory(ctx));
      files.push(Backup.manifestOf(staged, IMPORT_INDEX));
    }
    const providerIndex: number = rels.indexOf('providers.json');
    if (encrypted && providerIndex >= 0) {
      const rel: string = rels[providerIndex];
      rels.splice(providerIndex, 1);
      const dst: string = `${staging}/${rel}`;
      ProviderStorage.stageEncryptedBackup(`${ctx.filesDir}/${rel}`, dst, encrypted);
      files.push(Backup.manifestOf(dst, rel));
    }

    let pooled: StagePoolResult | null = null;
    let poolErr: string = '';
    try {
      const res: StagePoolResult = await BackupStage.stage(ctx.filesDir, staging, rels);
      if (res.ok) {
        pooled = res;
      } else {
        poolErr = res.err;
      }
    } catch (e) {
      poolErr = `pool:${e}`;
    }
    if (pooled !== null) {
      for (let i = 0; i < pooled.files.length; i++) {
        const f: StagedEntry = pooled.files[i];
        files.push({ path: f.path, size: f.size, sha256: f.sha256 });
      }
      log('backup_stage_pool', `${pooled.files.length}:${pooled.total}:${pooled.ms}ms`);
    } else if (poolErr.indexOf('pool:') !== 0) {
      // 业务失败（如超过 256MB 封顶）：直接报错，不退回主线程重跑
      log('backup_scope_too_large', poolErr);
      throw new Error(poolErr);
    } else {
      log('backup_stage_pool_fallback', poolErr);
      // —— 主线程兜底路径（仅 TaskPool 不可用时）：范围仍按 256MB 封顶，超限在拷贝前中止 ——
      let total: number = 0;
      for (let i = 0; i < rels.length; i++) {
        const rel: string = rels[i];
        const srcPath: string = `${ctx.filesDir}/${rel}`;
        const size: number = fileIo.statSync(srcPath).size;
        if (total + size > Backup.STAGE_MAX_BYTES) {
          log('backup_scope_too_large', `${rels.length}f:${total + size}b:${rel}`);
          throw new Error(`backup scope too large: ${rel}`);
        }
        total += size;
        const dst: string = `${staging}/${rel}`;
        const slash: number = dst.lastIndexOf('/');
        if (slash > 0) {
          BackupDelta.ensureDir(dst.substring(0, slash));
        }
        fileIo.copyFileSync(srcPath, dst);
        files.push(Backup.manifestOf(dst, rel));
      }
      // 音频原件不进包（segments/ 在排除目录中），这里每次扫描后显式合成段索引。
      await Backup.writeIndex(ctx, `${staging}/segments/index.jsonl`);
      files.push(Backup.manifestOf(`${staging}/segments/index.jsonl`, 'segments/index.jsonl'));
    }

    const settingsPath: string = `${staging}/${SETTINGS_EXPORT_NAME}`;
    Backup.writeText(settingsPath, BackupScope.exportSettingsJson(ctx));
    files.push(Backup.manifestOf(settingsPath, SETTINGS_EXPORT_NAME));

    const readmePath: string = `${staging}/README.md`;
    Backup.writeText(readmePath, BackupScope.readmeText(encrypted, hasSecrets, false));
    files.push(Backup.manifestOf(readmePath, 'README.md'));

    return { files: files, hasSecrets: hasSecrets };
  }

  private static cleanDir(dir: string): void {
    try {
      if (fileIo.accessSync(dir)) {
        fileIo.rmdirSync(dir);
      }
    } catch (e) {
      // 临时目录清不掉不影响主流程
    }
  }

  /**
   * D2 恢复前强制本地快照：只在 before-restore/ 出一份全量包（不上传、不走增量/索引/云端滚动），
   * 解压并逐文件校验 sha，任一不符即 ok=false，调用方必须中止恢复、不得覆盖本机。
   * 快照口令用本机当前备份口令（仅本机回滚用途）；当前无口令则明文落在应用私有目录。
   */
  static async localSnapshot(ctx: common.Context, pass: string): Promise<SnapshotResult> {
    return FileUse.during<SnapshotResult>(() => Backup.localSnapshotWithFiles(ctx, pass));
  }

  private static async localSnapshotWithFiles(ctx: common.Context, pass: string): Promise<SnapshotResult> {
    const out: SnapshotResult = { ok: false, zipPath: '', files: 0, manifestSha: '', err: '' };
    const root: string = `${ctx.filesDir}/before-restore`;
    const stage: string = `${ctx.filesDir}/tmp-snapshot-stage`;
    const uuid: string = util.generateRandomUUID(false).replace(/-/g, '').substring(0, 8);
    let verifyDir: string = '';
    try {
      BackupDelta.ensureDir(root);
      const encrypted: boolean = pass !== '';
      Backup.reset(stage);
      const staged: StageData = await Backup.stageUserData(ctx, stage, encrypted, true);
      const now: number = Date.now();
      const manifest: Manifest = {
        format: 1,
        createdAt: now,
        appVersion: '0.1.0-mvp',
        databaseVersion: 0,
        files: staged.files,
        scope: BACKUP_SCOPE_VERSION,
        encrypted: encrypted,
        hasSecrets: staged.hasSecrets,
      };
      Backup.writeText(`${stage}/manifest.json`, JSON.stringify(manifest));

      const finalZip = `${root}/snapshot-${stamp(now)}-${uuid}.zip` + (encrypted ? '.enc' : '');
      const plainZip = finalZip + '.tmp';
      try {
        await writeZip(stage, volumeFiles(stage), plainZip);
        if (encrypted) await cryptVolume(true, plainZip, finalZip, '', pass);
        else fileIo.renameSync(plainZip, finalZip);
      } finally {
        Backup.unlinkQuiet(plainZip);
      }

      verifyDir = await Backup.extractSnapshot(ctx, finalZip, pass);
      const mfPath: string = `${verifyDir}/manifest.json`;
      if (!fileIo.accessSync(mfPath)) {
        throw new Error('快照缺少 manifest.json');
      }
      const mf: Manifest = JSON.parse(Backup.readTextRaw(mfPath)) as Manifest;
      const slicer: Slicer = new Slicer();
      for (let i = 0; i < mf.files.length; i++) {
        const f: ManifestFile = mf.files[i];
        const p: string = `${verifyDir}/${f.path}`;
        if (!fileIo.accessSync(p)) {
          throw new Error(`快照缺文件：${f.path}`);
        }
        const got: string = Backup.manifestOf(p, f.path).sha256;
        if (got !== f.sha256) {
          throw new Error(`快照校验失败：${f.path}`);
        }
        await slicer.step();
      }

      out.ok = true;
      out.zipPath = finalZip;
      out.files = mf.files.length;
      out.manifestSha = Backup.manifestOf(mfPath, 'manifest.json').sha256;
      Backup.pruneSnapshots(root);
      log('restore_snapshot_ok', `${out.files}:${finalZip}`);
      return out;
    } catch (e) {
      const err = e as Error;
      out.err = err !== undefined && err.message ? err.message : `${e}`;
      log('restore_snapshot_fail', out.err);
      return out;
    } finally {
      Backup.cleanDir(stage);
      if (verifyDir !== '') {
        Backup.cleanDir(verifyDir);
      }
    }
  }

  /**
   * 把快照/备份 zip 解压到独立临时目录；加密包先用 pass 解密。
   * 调用方负责清理返回目录。回滚与恢复校验共用，避免解压口径分叉。
   */
  static async extractSnapshot(ctx: common.Context, zipPath: string, pass: string): Promise<string> {
    const id: string = util.generateRandomUUID(false).replace(/-/g, '').substring(0, 8);
    const dir: string = `${ctx.filesDir}/tmp-extract-${id}`;
    try {
      await unpackVolume(zipPath, dir, MAX_UNPACKED, '', pass);
      return dir;
    } catch (_) {
      Backup.cleanDir(dir);
      throw new Error('restore_snapshot_invalid');
    }
  }

  /** before-restore/ 下 snapshot-* 只保留最近 3 份（tx-* 事务目录由 RestoreJournal 清理）。 */
  private static pruneSnapshots(root: string): void {
    try {
      const names: string[] = fileIo.listFileSync(root)
        .filter((n: string) => n.startsWith('snapshot-'))
        .sort()
        .reverse();
      for (let i = 3; i < names.length; i++) {
        try {
          fileIo.unlinkSync(`${root}/${names[i]}`);
        } catch (e) {
          // 旧快照删不掉不影响新快照
        }
      }
    } catch (e) {
      // 目录读取失败不影响快照成功返回
    }
  }

  /** 段索引：segments/<day>/ 下每个 wav 一条（path + size）。#263：async + 时间片；非目录条目跳过（以前对 index.jsonl 调 listFileSync 会刷 errno 20）。 */
  private static async writeIndex(ctx: common.Context, dst: string): Promise<void> {
    const root: string = `${ctx.filesDir}/segments`;
    let body: string = '';
    const slicer: Slicer = new Slicer();
    if (fileIo.accessSync(root)) {
      const days: string[] = fileIo.listFileSync(root);
      for (let i = 0; i < days.length; i++) {
        const dayDir: string = `${root}/${days[i]}`;
        try {
          if (!fileIo.statSync(dayDir).isDirectory()) {
            continue;
          }
          const segs: string[] = fileIo.listFileSync(dayDir);
          for (let j = 0; j < segs.length; j++) {
            const p: string = `${dayDir}/${segs[j]}`;
            const st = fileIo.statSync(p);
            body += `${JSON.stringify({ path: `segments/${days[i]}/${segs[j]}`, size: st.size })}\n`;
            await slicer.step();
          }
        } catch (e) {
          // 跳过不可读目录
        }
      }
    }
    Backup.writeText(dst, body);
  }

  private static writeText(path: string, text: string): void {
    writeVolumeText(path, text);
  }

  private static manifestOf(path: string, rel: string): ManifestFile {
    return { path: rel, size: fileIo.statSync(path).size, sha256: fileHash(path) };
  }

  private static prune(ctx: common.Context, dir: string): void {
    try {
      const base = BackupDelta.loadBase(ctx);
      const keep = AppFlags.backupKeep > 0 ? AppFlags.backupKeep : 7;
      log('backup_pruned', BackupCatalog.prune(dir, keep, base ? base.name : ''));
    } catch (_) {
      log('backup_prune_warn', 1);
    }
  }
}
