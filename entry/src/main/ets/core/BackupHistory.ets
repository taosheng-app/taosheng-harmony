// WebDAV clients list history via a small shared index. Only validated file names
// can be fetched. Restoration always goes through a private preview and snapshot.
import { fileIo } from '@kit.CoreFileKit';
import { fileHash, MAX_UNPACKED } from './backup/VolumeFiles';
import { backupName, nameStamp } from './backup/BackupCatalog';
import { previewRestore, removeSession, RestorePreview, restoreTemp } from './backup/RestorePreview';
import { common } from '@kit.AbilityKit';
import { FolderArchive } from './backup/FolderArchive';
import { RemoteArchive } from './backup/RemoteArchive';
import { Backup } from './Backup';
import { AppFlags } from './Settings';
import { RestorePending } from './RestorePending';
import { Slicer } from './Coop';

function hpad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export interface BackupEntry {
  name: string;
  bytes: number;
  at: number;
  local: boolean;
}

export interface RestoreResult {
  ok: boolean;
  restored: number;
  verified: number;
  autoBackup: string;
  err: string;
  /** 原版备份转换摘要（导入了多少原话/事件/待办等）。 */
  summary?: string;
  /** D3：已暂存并等待重启后在启动早期提交，当前未覆盖业务文件。 */
  staged?: boolean;
  needRestart?: boolean;
}

export class BackupHistory {
  static listLocal(ctx: common.Context): BackupEntry[] {
    const dir: string = `${ctx.filesDir}/backups`;
    const out: BackupEntry[] = [];
    if (!fileIo.accessSync(dir)) {
      return out;
    }
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (e) {
      return out;
    }
    for (let i = 0; i < names.length; i++) {
      const n: string = names[i];
      if (!backupName(n)) {
        continue;
      }
      let sz: number = 0;
      try {
        sz = fileIo.statSync(`${dir}/${n}`).size;
      } catch (e) {
      }
      out.push({ name: n, bytes: sz, at: nameStamp(n), local: true });
    }
    out.sort((a: BackupEntry, b: BackupEntry) => b.at - a.at);
    return out;
  }

  static readIndex(ctx: common.Context): BackupEntry[] {
    const rows = RemoteArchive.open(ctx)?.entries() ?? [];
    const out: BackupEntry[] = [];
    for (const row of rows) out.push({ name: row.name, bytes: row.bytes, at: row.at, local: false });
    return out.sort((a: BackupEntry, b: BackupEntry) => b.at - a.at);
  }

  static async pullIndex(ctx: common.Context): Promise<number> {
    const remote = RemoteArchive.open(ctx);
    return remote ? await remote.refresh() : -1;
  }

  static async copyPickedToLocal(ctx: common.Context, uri: string): Promise<string> {
    const dir = restoreTemp(ctx);
    const dst = dir + '/selected.zip';
    try {
      const src = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const size = fileIo.statSync(src.fd).size;
        if (!Number.isSafeInteger(size) || size <= 0 || size > MAX_UNPACKED) throw new Error('restore_size');
        const target = fileIo.openSync(dst, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
        try {
          const buf = new ArrayBuffer(Math.min(size, 512 * 1024));
          const slicer = new Slicer();
          let offset = 0;
          while (offset < size) {
            const n = fileIo.readSync(src.fd, buf, { offset: offset, length: Math.min(size - offset, buf.byteLength) });
            if (n <= 0 || fileIo.writeSync(target.fd, buf, { length: n }) !== n) throw new Error('restore_copy');
            offset += n;
            await slicer.step();
          }
          if (fileIo.statSync(target.fd).size !== size || fileIo.statSync(src.fd).size !== size) {
            throw new Error('restore_copy');
          }
        } finally {
          fileIo.closeSync(target);
        }
      } finally {
        fileIo.closeSync(src);
      }
      return dst;
    } catch (_) {
      removeSession(ctx, dir);
      throw new Error('restore_copy');
    }
  }

  static async folderCopy(ctx: common.Context, name: string): Promise<string> {
    const temp = restoreTemp(ctx);
    const path = temp + '/selected.zip';
    try {
      await FolderArchive.copy(ctx, name, path);
      return path;
    } catch (_) {
      removeSession(ctx, temp);
      throw new Error('folder');
    }
  }

  static async fetch(ctx: common.Context, name: string, allowCloud: boolean = true): Promise<string> {
    if (!backupName(name)) return '';
    const path = ctx.filesDir + '/backups/' + name;
    if (!allowCloud) return fileIo.accessSync(path) ? path : '';
    const remote = RemoteArchive.open(ctx);
    if (!remote) return '';
    const temp = restoreTemp(ctx);
    try {
      const dst = temp + '/' + name;
      await remote.download(name, dst);
      return dst;
    } catch (_) {
      removeSession(ctx, temp);
      return '';
    }
  }

  static async inspect(ctx: common.Context, path: string, supplied: string = '', allowCloud: boolean = false): Promise<RestorePreview> {
    const pass = supplied.trim() || AppFlags.backupPassphrase;
    let source = '';
    try {
      return await previewRestore(ctx, path, pass, async (name: string): Promise<string> => {
        source = await BackupHistory.fetch(ctx, name, allowCloud);
        return source;
      });
    } finally {
      if (allowCloud && source) removeSession(ctx, source.substring(0, source.lastIndexOf('/')));
    }
  }

  static async restore(ctx: common.Context, ready: RestorePreview, replaceSecrets: boolean = false): Promise<RestoreResult> {
    const out: RestoreResult = { ok: false, restored: 0, verified: 0, autoBackup: '', err: 'invalid' };
    try {
      if (ready.error || !ready.tree || !ready.digest || !ready.tree.startsWith(ready.root + '/') ||
        !ready.root.startsWith(ctx.cacheDir + '/restore-session-') ||
        fileHash(ready.tree + '/manifest.json') !== ready.digest) return out;
      if (AppFlags.backupLocked) {
        out.err = 'snapshot';
        return out;
      }
      const pass = AppFlags.backupPassphrase;
      out.err = 'snapshot';
      const snap = await Backup.localSnapshot(ctx, pass);
      if (!snap.ok || !snap.zipPath) return out;
      out.autoBackup = snap.zipPath;
      out.err = 'stage';
      RestorePending.stage(ctx, ready.tree, snap.zipPath, pass !== '', ready.modern,
        replaceSecrets && ready.encrypted && ready.hasSecrets, ready.files, ready.hasSettings,
        ready.converted !== undefined, ready.digest);
      out.ok = true;
      out.staged = true;
      out.needRestart = true;
      out.verified = ready.files;
      out.err = '';
      if (ready.converted) out.summary = ready.converted.summary;
      return out;
    } catch (_) {
      return out;
    } finally {
      removeSession(ctx, ready.root);
    }
  }

  static human(bytes: number): string {
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${(bytes / 1024).toFixed(1)} KB`;
    }
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }

  static stamp(ms: number): string {
    if (ms <= 0) {
      return '时间未知';
    }
    const d: Date = new Date(ms);
    return `${d.getFullYear()}-${hpad2(d.getMonth() + 1)}-${hpad2(d.getDate())} ${hpad2(d.getHours())}:${hpad2(d.getMinutes())}`;
  }
}
