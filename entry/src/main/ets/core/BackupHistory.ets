// WebDAV clients list history via a small shared index. Only validated file names
// can be fetched. Restoration always goes through a private preview and snapshot.
import { fileIo } from '@kit.CoreFileKit';
import { fileHash, MAX_UNPACKED } from './backup/VolumeFiles';
import { backupName, nameStamp } from './backup/BackupCatalog';
import { previewRestore, removeSession, RestorePreview, restoreTemp } from './backup/RestorePreview';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Nutstore } from './Nutstore';
import { Backup } from './Backup';
import { AppFlags } from './Settings';
import { RestorePending } from './RestorePending';
import { Slicer } from './Coop';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';
function hlog(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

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

interface IndexLine {
  name: string;
  bytes: number;
  at: number;
  remote: boolean;
}

export class BackupHistory {
  private static indexPath(ctx: common.Context): string {
    return `${ctx.filesDir}/backups/index.jsonl`;
  }

  private static readText(path: string): string {
    if (!fileIo.accessSync(path)) {
      return '';
    }
    // 索引里会带备份条目名/备注，必须 UTF-8 解码，否则中文双重编码
    return fileIo.readTextSync(path);
  }

  private static writeText(path: string, text: string): void {
    const f: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(f.fd, text);
    fileIo.closeSync(f);
  }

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
    const text: string = BackupHistory.readText(BackupHistory.indexPath(ctx));
    const out: BackupEntry[] = [];
    const lines: string[] = text.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const s: string = lines[i].trim();
      if (s === '') {
        continue;
      }
      try {
        const rec: IndexLine = JSON.parse(s) as IndexLine;
        if (backupName(rec.name) && Number.isSafeInteger(rec.bytes) && rec.bytes > 0 && Number.isFinite(rec.at)) {
          out.push({ name: rec.name, bytes: rec.bytes, at: rec.at, local: false });
        }
      } catch (e) {
      }
    }
    out.sort((a: BackupEntry, b: BackupEntry) => b.at - a.at);
    return out;
  }

  /** 上传成功后登记一条，并把索引推到远端。 */
  static async record(ctx: common.Context, name: string, bytes: number): Promise<void> {
    const rec: IndexLine = { name: name, bytes: bytes, at: nameStamp(name), remote: true };
    let body: string = '';
    const old: string = BackupHistory.readText(BackupHistory.indexPath(ctx));
    body = old;
    if (body !== '' && !body.endsWith('\n')) {
      body += '\n';
    }
    body += `${JSON.stringify(rec)}\n`;
    BackupHistory.writeText(BackupHistory.indexPath(ctx), body);
    const r = await Nutstore.putBackup('history/index.jsonl', body);
    hlog('backup_index_put', `${r.code}`);
  }

  /** 远端索引拉回来覆盖本地索引（远端更新时以远端为准）。 */
  static async pullIndex(ctx: common.Context): Promise<number> {
    const text: string = await Nutstore.getBackupText('history/index.jsonl');
    if (text === null || text === '') {
      return -1;
    }
    let n: number = 0;
    const lines: string[] = text.split('\n');
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].trim() !== '') {
        n++;
      }
    }
    if (n > 0) {
      BackupHistory.writeText(BackupHistory.indexPath(ctx), text);
    }
    hlog('backup_index_pull', n);
    return n;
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

  static async fetch(ctx: common.Context, name: string, allowCloud: boolean = true): Promise<string> {
    if (!backupName(name)) return '';
    const dir = ctx.filesDir + '/backups';
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    const path = dir + '/' + name;
    if (fileIo.accessSync(path)) return path;
    if (!allowCloud || !Nutstore.load(ctx)) return '';
    const temp = restoreTemp(ctx);
    try {
      const dst = temp + '/download';
      const r = await Nutstore.getBackupFile('history/' + name, dst);
      if (!r.ok || fileIo.statSync(dst).size <= 0 || fileIo.statSync(dst).size > MAX_UNPACKED) return '';
      if (!fileIo.accessSync(path)) fileIo.renameSync(dst, path);
      return path;
    } finally {
      removeSession(ctx, temp);
    }
  }

  static async inspect(ctx: common.Context, path: string, supplied: string = '', allowCloud: boolean = true): Promise<RestorePreview> {
    const pass = supplied.trim() || AppFlags.backupPassphrase;
    return previewRestore(ctx, path, pass, (name: string): Promise<string> => BackupHistory.fetch(ctx, name, allowCloud));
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
