import { fileIo, fileShare } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { RecordingFolders } from './RecordingFolders';
import { safeFolder } from '../core/push/ChannelRules';
import { DocumentJournal } from '../core/push/DocumentJournal';
import { hexDigest } from '../core/official/OfficialCrypto';

function policy(uri: string): fileShare.PolicyInfo[] {
  if (!uri.startsWith('file://') || /[\x00-\x1f]/.test(uri)) throw new Error('authority');
  return [{ uri: uri, operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE }];
}

async function currentHash(path: string): Promise<string> {
  if (!await fileIo.access(path)) return '';
  const entry = await fileIo.lstat(path);
  if (entry.isSymbolicLink() || !entry.isFile() || entry.size > 32 * 1024 * 1024) throw new Error('conflict');
  const handle = await fileIo.open(path, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
  try {
    const bytes = new ArrayBuffer(entry.size);
    if (entry.size && (await fileIo.read(handle.fd, bytes)) !== entry.size) throw new Error('conflict');
    return hexDigest(new Uint8Array(bytes));
  } finally {
    await fileIo.close(handle);
  }
}

export class PushFolder {
  private root: string = '';
  private readonly uri: string;
  private readonly folder: string;
  private readonly journal: DocumentJournal;

  constructor(values: Record<string, string>, journal: DocumentJournal) {
    this.uri = values['treeUri'];
    this.folder = values['folder'];
    this.journal = journal;
  }

  static supported(): boolean {
    return RecordingFolders.supported();
  }

  static async persist(uri: string): Promise<void> {
    const access = policy(uri);
    await fileShare.persistPermission(access);
    if (!(await fileShare.checkPersistentPermission(access))[0]) throw new Error('authority');
  }

  static async revoke(uri: string): Promise<void> {
    const access = policy(uri);
    if ((await fileShare.checkPersistentPermission(access))[0]) await fileShare.revokePermission(access);
  }

  static async activate(uri: string): Promise<string> {
    const access = policy(uri);
    if (!(await fileShare.checkPersistentPermission(access))[0]) throw new Error('authority');
    await fileShare.activatePermission(access);
    try {
      const root = await RecordingFolders.path(uri);
      if (!root) throw new Error('authority');
      return root;
    } catch (_) {
      await PushFolder.deactivate(uri);
      throw new Error('authority');
    }
  }

  static async deactivate(uri: string): Promise<void> {
    try {
      await fileShare.deactivatePermission(policy(uri));
    } catch (_) {}
  }

  private async open(): Promise<void> {
    if (!this.root) {
      try { this.root = await PushFolder.activate(this.uri); }
      catch (_) { throw new Error('authority'); }
    }
  }

  async close(): Promise<void> {
    if (this.root) await PushFolder.deactivate(this.uri);
    this.root = '';
  }

  async write(path: string, bytes: Uint8Array, verify: boolean = false): Promise<void> {
    const row = this.journal.find(path);
    const hash = hexDigest(bytes);
    if (row.hash === hash && !verify) return;
    if (!safeFolder(this.folder) || !safeFolder(path)) throw new Error('path');
    await this.open();
    const names = (this.folder + '/' + path).split('/');
    const file = names.pop() ?? '';
    let parent = this.root;
    for (const component of names) {
      parent += '/' + component;
      if (!await fileIo.access(parent)) await fileIo.mkdir(parent);
      const dir = await fileIo.lstat(parent);
      if (dir.isSymbolicLink() || !dir.isDirectory()) throw new Error('path');
    }
    const target = parent + '/' + file;
    const before = await currentHash(target);
    if (before === hash) {
      if (row.hash !== hash) this.journal.finish(row, hash);
      return;
    }
    if (before && before !== row.hash) throw new Error('conflict');
    const tmp = parent + '/.ts-' + util.generateRandomUUID() + '.tmp';
    const fd = await fileIo.open(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
    try {
      try {
        const raw = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
        if (await fileIo.write(fd.fd, raw) !== bytes.length) throw new Error('disk');
        await fileIo.fsync(fd.fd);
      } finally {
        await fileIo.close(fd);
      }
      if (before !== await currentHash(target)) throw new Error('conflict');
      await fileIo.rename(tmp, target);
    } catch (e) {
      try { await fileIo.unlink(tmp); } catch (_) {}
      throw new Error((e as Error).message);
    }
    this.journal.finish(row, hash);
  }
}
