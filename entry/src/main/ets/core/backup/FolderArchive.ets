import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { PushFolder } from '../../platform/PushFolder';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { ArchiveLedger } from './ArchiveLedger';
import { backupName, nameStamp } from './BackupCatalog';
import { BackupLocation } from './BackupLocation';
import { PortableBackup } from './PortableBackup';
import { fileHash, MAX_UNPACKED } from './VolumeFiles';

export interface FolderVersion {
  name: string;
  at: number;
  bytes: number;
}

function portableTime(name: string): number {
  if (!/^resound-transfer-\d{4}-\d\d-\d\d-\d{4}-\d{5}-[0-9a-f]{8}\.zip$/.test(name)) return 0;
  return nameStamp(name.replace('resound-transfer-', 'resound-full-'));
}

async function regular(path: string): Promise<number> {
  const file = await fileIo.lstat(path);
  return file.isFile() && !file.isSymbolicLink() && file.size > 0 && file.size <= MAX_UNPACKED ? file.size : 0;
}

/** The selected folder gets a self-contained portable volume, never an incremental ZIP on its own. */
export class FolderArchive {
  private readonly uri: string;
  private readonly ctx: common.Context;
  private readonly ledger: ArchiveLedger;

  constructor(ctx: common.Context, uri: string) {
    this.ctx = ctx;
    this.uri = uri;
    this.ledger = new ArchiveLedger(ctx.filesDir + '/backups/folder-' + hexDigest(utf8(uri)) + '.json');
  }

  static async list(ctx: common.Context): Promise<FolderVersion[]> {
    const uri = BackupLocation.current(ctx);
    if (!uri) return [];
    const root = await PushFolder.activate(uri);
    try {
      const names = (await fileIo.listFile(root)).filter((name: string): boolean => portableTime(name) > 0).sort().reverse();
      const versions: FolderVersion[] = [];
      for (const name of names.slice(0, 100)) {
        const size = await regular(root + '/' + name);
        if (size) versions.push({ name: name, at: portableTime(name), bytes: size });
      }
      return versions;
    } finally {
      await PushFolder.deactivate(uri);
    }
  }

  static async copy(ctx: common.Context, name: string, target: string): Promise<void> {
    const uri = BackupLocation.current(ctx);
    if (!uri || !portableTime(name)) throw new Error('folder');
    const root = await PushFolder.activate(uri);
    try {
      const path = root + '/' + name;
      const size = await regular(path);
      if (!size) throw new Error('folder');
      const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
      try {
        if (fileIo.statSync(file.fd).size !== size) throw new Error('folder');
        await fileIo.copyFile(file.fd, target);
        if (fileIo.statSync(target).size !== size) throw new Error('folder');
      } finally {
        await fileIo.close(file);
      }
    } finally {
      await PushFolder.deactivate(uri);
    }
  }

  private async trim(root: string, keep: number): Promise<void> {
    const retired: string[] = [];
    for (const row of this.ledger.expired(keep)) {
      if (!portableTime(row.name)) continue;
      const path = root + '/' + row.name;
      try {
        if (await fileIo.access(path) && await regular(path) && fileHash(path) === row.hash) await fileIo.unlink(path);
        retired.push(row.name);
      } catch (_) {}
    }
    this.ledger.forget(retired);
  }

  async write(staging: string, source: string, pass: string, keep: number): Promise<boolean> {
    if (!backupName(source) || !nameStamp(source)) throw new Error('folder');
    const root = await PushFolder.activate(this.uri);
    const id = util.generateRandomUUID(false).replace(/-/g, '').toLowerCase();
    const work = this.ctx.cacheDir + '/folder-volume-' + id;
    const zip = work + '.zip';
    const pending = root + '/.taosheng-' + id + '.part';
    let opened = false;
    try {
      const latest = this.ledger.latest();
      if (latest && latest.version === source && portableTime(latest.name)) {
        const path = root + '/' + latest.name;
        if (await fileIo.access(path) && await regular(path) && fileHash(path) === latest.hash) return false;
      }
      const name = source.replace(/^resound-(?:full|inc)-/, 'resound-transfer-')
        .replace(/-[0-9a-fA-F]{8}\.zip(?:\.enc)?$/, '-' + id.substring(0, 8) + '.zip');
      if (!portableTime(name)) throw new Error('folder');
      const finalPath = root + '/' + name;
      const bytes = await PortableBackup.write(staging, work, zip, pass);
      const digest = fileHash(zip);
      if (await fileIo.access(pending) || await fileIo.access(finalPath)) throw new Error('conflict');
      const out = await fileIo.open(pending, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
      opened = true;
      try {
        await fileIo.copyFile(zip, out.fd);
        await fileIo.fsync(out.fd);
      } finally {
        await fileIo.close(out);
      }
      if (await regular(pending) !== bytes || fileHash(pending) !== digest || await fileIo.access(finalPath) ||
        BackupLocation.current(this.ctx) !== this.uri) throw new Error('folder');
      await fileIo.rename(pending, finalPath);
      opened = false;
      this.ledger.add(name, digest, source);
      try { await this.trim(root, keep); } catch (_) {}
      return true;
    } finally {
      if (opened) {
        try { await fileIo.unlink(pending); } catch (_) {}
      }
      try { if (fileIo.accessSync(zip)) fileIo.unlinkSync(zip); } catch (_) {}
      try { if (fileIo.accessSync(work)) fileIo.rmdirSync(work); } catch (_) {}
      await PushFolder.deactivate(this.uri);
    }
  }
}
