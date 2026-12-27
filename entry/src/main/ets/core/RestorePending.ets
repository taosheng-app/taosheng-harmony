/** 运行时只暂存。冷启动先完成上次的回滚，再在业务模块初始化前应用已校验的文件。 */
import { FileUse } from './FileUse';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Backup } from './Backup';
import { IMPORT_INDEX } from './imports/ImportArchive';
import { AtomicFile } from './AtomicFile';
import { Slicer } from './Coop';
import { fileHash } from './backup/VolumeFiles';
import { planRestore, PendingDescriptor, RestorePlan } from './backup/RestorePlan';
import { BackupPassword } from './backup/BackupPassword';
import { RestoreSettings } from './backup/RestoreSettings';
import { BackupScope, BACKUP_SCOPE_VERSION, SETTINGS_EXPORT_NAME } from './BackupScope';
import { RestoreJournal, JournalData } from './RestoreJournal';
import { LocationStore } from './LocationStore';
import { Origin } from './Origin';
import { STORE_NAME } from './Settings';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function plog(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

const PENDING_DIR: string = 'pending-tree';
const PENDING_JSON: string = 'pending.json';
const DONE_JSON: string = 'restore-done.json';
const FAILED_PREFIX: string = 'failed-';

/** 恢复后必须删除的可再生运行态（旧进度/探针/预算可能引用恢复前的 id 与队列）。 */
const RUNTIME_RESET_FILES: string[] = [
  'redo_snapshot.json',
  'rejudge_progress.json',
  'probe.json',
  'llm_budget.json',
];

/** 提交成功后落盘的 restore-done.json 标记。 */
interface DoneMarker {
  at: number;
  id: string;
  applied: number;
  removed: number;
  settings: boolean;
}

/** 页面展示用的上次恢复结果（只读，不用于回滚判定）。 */
export interface RestoreStatus {
  kind: 'none' | 'done' | 'failed';
  at: number;
  applied: number;
  removed: number;
  settings: boolean;
  err: string;
  snapshotZip: string;
}

/** 失败（含已回滚）后落盘的 failed-<id>.json 标记。 */
interface FailedMarker {
  at: number;
  id: string;
  snapshotZip: string;
  err: string;
}

interface StageFile {
  path: string;
  sha256: string;
}

interface StageManifest {
  files: StageFile[];
}

export class RestorePending {
  private static root(ctx: common.Context): string {
    return `${ctx.filesDir}/before-restore`;
  }

  private static pendingTree(ctx: common.Context): string {
    return `${RestorePending.root(ctx)}/${PENDING_DIR}`;
  }

  private static pendingJson(ctx: common.Context): string {
    return `${RestorePending.root(ctx)}/${PENDING_JSON}`;
  }

  static hasPending(ctx: common.Context): boolean {
    return fileIo.accessSync(RestorePending.pendingJson(ctx));
  }

  private static doneJson(ctx: common.Context): string {
    return `${RestorePending.root(ctx)}/${DONE_JSON}`;
  }

  private static ensureDir(dir: string): void {
    if (fileIo.accessSync(dir)) {
      return;
    }
    const parts: string[] = dir.split('/');
    let cur: string = '';
    for (let i = 0; i < parts.length; i++) {
      if (parts[i] === '') {
        continue;
      }
      cur += `/${parts[i]}`;
      if (!fileIo.accessSync(cur)) {
        fileIo.mkdirSync(cur, true);
      }
    }
  }

  private static readJson(path: string): string {
    return fileIo.readTextSync(path);
  }

  private static writeJson(path: string, obj: Object): void {
    AtomicFile.writeText(path, JSON.stringify(obj));
  }

  private static rmTree(dir: string): void {
    if (!fileIo.accessSync(dir)) {
      return;
    }
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (e) {
      return;
    }
    for (let i = 0; i < names.length; i++) {
      const p: string = `${dir}/${names[i]}`;
      let isDir: boolean = false;
      try {
        isDir = fileIo.statSync(p).isDirectory();
      } catch (e) {
        continue;
      }
      if (isDir) {
        RestorePending.rmTree(p);
      } else {
        try {
          fileIo.unlinkSync(p);
        } catch (e) {
          // 单个文件删不掉继续清其余
        }
      }
    }
    try {
      fileIo.rmdirSync(dir);
    } catch (e) {
      // 非空残留不阻断
    }
  }

  // Copy only files covered by the displayed manifest. Unselected credentials
  // never enter the durable pending tree.
  private static copySelection(src: string, dst: string, desc: PendingDescriptor): void {
    RestorePending.ensureDir(dst);
    const path = dst + '/manifest.json';
    fileIo.copyFileSync(src + '/manifest.json', path);
    if (fileHash(path) !== desc.manifestHash) throw new Error('restore_manifest_changed');
    const files = (JSON.parse(fileIo.readTextSync(path)) as StageManifest).files;
    const seen = new Set<string>();
    for (const item of files) {
      const rel = item.path;
      if (!BackupScope.isSafeRelPath(rel) || seen.has(rel)) throw new Error('restore_invalid_path');
      seen.add(rel);
      if (rel === 'manifest.json' || rel === 'README.md' || !BackupScope.shouldCollect(rel, desc.replaceSecrets)) continue;
      if (desc.scope !== BACKUP_SCOPE_VERSION && !/^(transcripts|digest|location)\//.test(rel)) continue;
      const next = dst + '/' + rel;
      RestorePending.ensureDir(next.substring(0, next.lastIndexOf('/')));
      fileIo.copyFileSync(src + '/' + rel, next);
      if (fileHash(next) !== item.sha256) throw new Error('restore_pending_changed');
    }
  }

  /** 从 preferences 直接读当前备份口令（启动早期 AppFlags 尚未 load，不能依赖内存态）。 */
  private static currentPassphrase(ctx: common.Context): string {
    try {
      const prefs: preferences.Preferences =
        preferences.getPreferencesSync(ctx, { name: STORE_NAME });
      return BackupPassword.read(prefs);
    } catch (e) {
      return '';
    }
  }

  static stage(ctx: common.Context, srcRoot: string, snapZip: string, encrypted: boolean,
    isV2: boolean, replaceSecrets: boolean, verified: number, hasSettings: boolean,
    portable: boolean = false, expected: string = ''): PendingDescriptor {
    const root = RestorePending.root(ctx);
    RestorePending.ensureDir(root);
    const pending = RestorePending.pendingJson(ctx);
    if (fileIo.accessSync(pending) || RestoreJournal.loadLatestApplying(ctx)) {
      throw new Error('restore_already_pending');
    }
    const tree = RestorePending.pendingTree(ctx);
    RestorePending.rmTree(tree);
    if (fileIo.accessSync(tree)) throw new Error('restore_not_clean');
    const desc: PendingDescriptor = {
      id: `${Date.now()}-${Math.random().toString(16).substring(2, 10) || '0'}`,
      at: Date.now(), snapshotZip: snapZip, encrypted: encrypted, replaceSecrets: replaceSecrets,
      scope: isV2 ? BACKUP_SCOPE_VERSION : 'legacy-v1', hasSettings: hasSettings, verified: verified,
      portable: portable, manifestHash: expected || fileHash(srcRoot + '/manifest.json')
    };
    try {
      RestorePending.copySelection(srcRoot, tree, desc);
      RestorePending.writeJson(pending, desc);
    } catch (e) {
      RestorePending.rmTree(tree);
      throw new Error('restore_stage_failed');
    }
    return desc;
  }

  static async applyAtStartup(ctx: common.Context): Promise<string> {
    return FileUse.during<string>(() => RestorePending.applyAtStartupWithFiles(ctx));
  }

  private static async applyAtStartupWithFiles(ctx: common.Context): Promise<string> {
    const pj = RestorePending.pendingJson(ctx);
    let restored = false;
    const stuck = RestoreJournal.loadLatestApplying(ctx);
    if (stuck) {
      await RestorePending.rollback(ctx, stuck);
      RestoreJournal.reattach(ctx, stuck).markRolledBack();
      restored = true;
    }
    if (!fileIo.accessSync(pj)) {
      RestorePending.rmTree(RestorePending.pendingTree(ctx));
      return restored ? 'rolledback-stuck' : '';
    }
    const desc = JSON.parse(RestorePending.readJson(pj)) as PendingDescriptor;
    const committed = RestoreJournal.committed(ctx, desc.id);
    if (committed) return RestorePending.finish(ctx, committed);

    const tree = RestorePending.pendingTree(ctx);
    let plan: RestorePlan;
    try {
      plan = await planRestore(ctx, tree, desc);
    } catch (e) {
      RestorePending.failPending(ctx, desc, '待恢复的文件未通过校验，本机数据未更改');
      return 'failed-validation';
    }
    const jr = RestoreJournal.begin(ctx, plan.journal);
    const slice = new Slicer();
    try {
      const replaced = new Set<string>(jr.data.replaced);
      for (const rel of jr.data.replaced.concat(jr.data.created)) {
        const dst = `${ctx.filesDir}/${rel}`;
        RestorePending.ensureDir(dst.substring(0, dst.lastIndexOf('/')));
        if (replaced.has(rel)) jr.saveOriginal(ctx.filesDir, rel);
        if (rel === IMPORT_INDEX) {
          AtomicFile.writeText(dst, plan.history);
        } else {
          fileIo.copyFileSync(`${tree}/${rel}`, dst);
        }
        await slice.step();
      }
      for (const rel of jr.data.deleted) {
        jr.saveOriginal(ctx.filesDir, rel);
        await slice.step();
      }
      if (jr.data.settings) {
        await RestoreSettings.apply(ctx, tree + '/' + SETTINGS_EXPORT_NAME, plan.pkgAt, jr.dir);
      }
      jr.commit();
    } catch (e) {
      // 回滚有一步未能成功就保留 applying，阻止常规启动写入半恢复的数据。
      await RestorePending.rollback(ctx, jr.data);
      jr.markRolledBack();
      RestorePending.failPending(ctx, desc, '恢复未完成，已还原本机文件和设置');
      return 'failed-rolledback';
    }
    return RestorePending.finish(ctx, jr.data);
  }

  private static finish(ctx: common.Context, data: JournalData): string {
    const done: DoneMarker = {
      at: Date.now(), id: data.id, applied: data.created.length + data.replaced.length,
      removed: data.deleted.length, settings: data.settings === true
    };
    RestorePending.resetRuntimeFiles(ctx);
    LocationStore.invalidate();
    Origin.invalidate('');
    try {
      RestorePending.writeJson(RestorePending.doneJson(ctx), done);
      fileIo.unlinkSync(RestorePending.pendingJson(ctx));
      RestoreJournal.prune(ctx, 3);
    } catch (e) {
      // 保留已提交的日志，下次启动仅重试标记和清理。
      plog('restore_cleanup_deferred', 1);
    }
    RestorePending.rmTree(RestorePending.pendingTree(ctx));
    return 'applied';
  }

  private static failPending(ctx: common.Context, desc: PendingDescriptor, err: string): void {
    const root = RestorePending.root(ctx);
    const failed: FailedMarker = { at: Date.now(), id: desc.id, snapshotZip: desc.snapshotZip, err: err };
    // 仅保留诊断标记和恢复前快照，不保留可能含解密凭据的失败文件树。
    RestorePending.rmTree(RestorePending.pendingTree(ctx));
    try {
      RestorePending.writeJson(`${root}/${FAILED_PREFIX}${desc.id}.json`, failed);
    } finally {
      fileIo.unlinkSync(RestorePending.pendingJson(ctx));
    }
  }

  /** 上次恢复的结果：优先取时间最新的 done/failed 标记；都没有返回 none。供数据页提示。 */
  static lastRestoreStatus(ctx: common.Context): RestoreStatus {
    const none: RestoreStatus = {
      kind: 'none', at: 0, applied: 0, removed: 0, settings: false, err: '', snapshotZip: '',
    };
    const root: string = RestorePending.root(ctx);
    let best: RestoreStatus = none;
    try {
      const donePath: string = RestorePending.doneJson(ctx);
      if (fileIo.accessSync(donePath)) {
        const d: DoneMarker = JSON.parse(RestorePending.readJson(donePath)) as DoneMarker;
        best = {
          kind: 'done', at: d.at, applied: d.applied, removed: d.removed,
          settings: d.settings === true, err: '', snapshotZip: '',
        };
      }
      if (!fileIo.accessSync(root)) {
        return best;
      }
      let names: string[] = [];
      try {
        names = fileIo.listFileSync(root);
      } catch (e) {
        return best;
      }
      const suffix: string = `${FAILED_PREFIX}`;
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (!n.startsWith(suffix) || !n.endsWith('.json')) {
          continue;
        }
        try {
          const f: FailedMarker = JSON.parse(RestorePending.readJson(`${root}/${n}`)) as FailedMarker;
          const st: RestoreStatus = {
            kind: 'failed', at: f.at, applied: 0, removed: 0, settings: false,
            err: f.err, snapshotZip: f.snapshotZip,
          };
          if (st.at > best.at) {
            best = st;
          }
        } catch (e) {
          // 单个坏标记不阻断读取其余
        }
      }
    } catch (e) {
      return best;
    }
    return best;
  }

  private static async rollback(ctx: common.Context, data: JournalData): Promise<void> {
    if (data.originals) {
      const jr = RestoreJournal.reattach(ctx, data);
      jr.restoreOriginals(ctx.filesDir);
      await RestoreSettings.rollback(ctx, jr.dir);
      return;
    }
    // 升级时兼容已有的旧版事务。
    const dir = await Backup.extractSnapshot(ctx, data.snapshotZip, RestorePending.currentPassphrase(ctx));
    try {
      const restoreRels: string[] = data.replaced.concat(data.deleted);
      for (let i = 0; i < restoreRels.length; i++) {
        const rel: string = restoreRels[i];
        const src: string = `${dir}/${rel}`;
        const dst: string = `${ctx.filesDir}/${rel}`;
        if (!fileIo.accessSync(src)) {
          plog('restore_rollback_missing', rel);
          continue;
        }
        const slash: number = dst.lastIndexOf('/');
        if (slash > 0) {
          RestorePending.ensureDir(dst.substring(0, slash));
        }
        fileIo.copyFileSync(src, dst);
      }
      for (let i = 0; i < data.created.length; i++) {
        const dst: string = `${ctx.filesDir}/${data.created[i]}`;
        if (fileIo.accessSync(dst)) {
          fileIo.unlinkSync(dst);
        }
      }
      LocationStore.invalidate();
      Origin.invalidate('');
    } finally {
      RestorePending.rmTree(dir);
    }
  }

  private static resetRuntimeFiles(ctx: common.Context): void {
    for (let i = 0; i < RUNTIME_RESET_FILES.length; i++) {
      const p: string = `${ctx.filesDir}/${RUNTIME_RESET_FILES[i]}`;
      try {
        if (fileIo.accessSync(p)) {
          fileIo.unlinkSync(p);
        }
      } catch (e) {
        // 删不掉不影响提交（下次运行自行覆盖）
      }
    }
  }
}
