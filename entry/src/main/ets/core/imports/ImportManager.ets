import { audioFingerprint } from './AudioFingerprint';
import { common } from '@kit.AbilityKit';
import { fileIo, hash, statfs } from '@kit.CoreFileKit';
import { readRecording, RecordingInfo } from 'libtaoaac.so';
import { AsrRouter } from '../AsrRouter';
import { AtomicFile } from '../AtomicFile';
import { FileUse } from '../FileUse';
import { Runtime } from '../Runtime';
import { ImportLibrary, inbox } from './ImportLibrary';
import { displayName, importTime, ImportEntry, IMPORT_KINDS, nearbyGroups, StartChoice, suggestKind } from './ImportRules';

export interface ImportChoice {
  kind: string;
  source: string;
  organize: boolean;
}

export interface ReceivedRecording {
  duplicate: boolean;
  entry: ImportEntry;
}

export interface FolderSource {
  allowed: () => boolean;
  id: string;
  choice: ImportChoice;
  name: string;
  size: number;
  modified: number;
}

export function failureCode(error: Error): string {
  const known: string[] = ['import_storage', 'import_queue', 'import_changed', 'import_no_audio',
    'import_unsupported', 'import_failed', 'import_unreadable', 'import_interrupted', 'import_invalid_choice',
    'import_missing', 'import_cancelled', 'import_no_access', 'import_no_service', 'import_same_folder', 'import_no_text',
    'import_no_model', 'import_notes', 'import_in_use'];
  return known.includes(error.message) ? error.message : 'import_failed';
}

function validate(choice: ImportChoice): void {
  if (!IMPORT_KINDS.includes(choice.kind) || !choice.source || !AsrRouter.resolve(choice.source)) {
    throw new Error('import_invalid_choice');
  }
}

async function checkSpace(ctx: common.Context, bytes: number): Promise<void> {
  const free = await statfs.getFreeSize(ctx.filesDir);
  // 另给录音器和队列留一小段写入空间。
  if (free < bytes + 16 * 1024 * 1024) {
    throw new Error('import_storage');
  }
}

export async function audioInfo(path: string, dir: string = ''): Promise<RecordingInfo> {
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const result = await readRecording(file.fd, dir);
    if (result.code !== 0) {
      if (result.code === 6) {
        throw new Error('import_cancelled');
      }
      if (result.code === 5) {
        throw new Error('import_storage');
      }
      throw new Error(result.code === 2 ? 'import_no_audio' : 'import_unsupported');
    }
    return result;
  } finally {
    fileIo.closeSync(file);
  }
}

async function copySource(ctx: common.Context, uri: string, dest: string, folder?: FolderSource): Promise<number> {
  const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const before = fileIo.statSync(file.fd);
    const modified = Math.round(before.mtime * 1000);
    if (!before.isFile() || before.size <= 0) {
      throw new Error('import_no_audio');
    }
    if (folder && (before.size !== folder.size || modified !== folder.modified)) {
      throw new Error('import_changed');
    }
    await checkSpace(ctx, before.size);
    await fileIo.copyFile(file.fd, dest);
    const after = fileIo.statSync(file.fd);
    if (after.size !== before.size || after.mtime !== before.mtime || fileIo.statSync(dest).size !== before.size) {
      throw new Error('import_changed');
    }
    return modified;
  } finally {
    fileIo.closeSync(file);
  }
}

/** 读取外部 URI 的唯一职责是落一份私有副本。之后的重试、切段、删除都只操作沙箱。 */
export class ImportManager {
  private static serial: number = 0;
  private static running: boolean = false;
  private static active: string = '';
  private static stopId: string = '';
  private static paused: boolean = false;
  private static receiving: number = 0;

  static current(): string {
    return ImportManager.active;
  }

  static busy(): boolean {
    return ImportManager.running || ImportManager.receiving > 0;
  }

  static isPaused(): boolean {
    return ImportManager.paused;
  }

  static pause(ctx: common.Context, pause: boolean): void {
    ImportManager.paused = pause;
    if (!pause) {
      ImportManager.pump(ctx);
    }
    ImportManager.touch();
  }

  static touch(): void {
    AppStorage.setOrCreate<number>('importRevision', (AppStorage.get<number>('importRevision') ?? 0) + 1);
  }

  static async receive(ctx: common.Context, uri: string, folder?: FolderSource): Promise<ReceivedRecording> {
    ImportManager.receiving++;
    try {
      return await FileUse.during<ReceivedRecording>(() => ImportManager.receiveFile(ctx, uri, folder));
    } finally {
      ImportManager.receiving--;
    }
  }

  private static async receiveFile(ctx: common.Context, uri: string, folder?: FolderSource): Promise<ReceivedRecording> {
    if (folder !== undefined) {
      validate(folder.choice);
    }
    const now = Date.now();
    const all = ImportLibrary.load(ctx);
    let id: string = '';
    do {
      ImportManager.serial = Math.max(now, ImportManager.serial + 1);
      id = `${ImportManager.serial}`;
    } while (all.some((r: ImportEntry): boolean => r.id === id) || fileIo.accessSync(inbox(ctx, id)));
    const dir = inbox(ctx, id);
    const path = dir + '/source';
    fileIo.mkdirSync(dir, true);
    let keep = false;
    try {
      const modified = await copySource(ctx, uri, path, folder);
      const key = (await hash.hash(path, 'sha256')).toLowerCase();
      const portableKey = audioFingerprint(path);
      const info = await audioInfo(path);
      const title: string = folder?.name ?? displayName(uri);
      const suggested = importTime(title, info.created, modified, info.durationMs, now);
      if (folder && !folder.allowed()) {
        throw new Error('import_cancelled');
      }
      const records = ImportLibrary.load(ctx);
      const prior = records.find((r: ImportEntry): boolean => r.fingerprint === key ||
        (r.fromAndroid === true && r.androidFingerprint === portableKey));
      if (prior) {
        return { entry: prior, duplicate: true };
      }
      const entry: ImportEntry = {
        id: id, title: title, fingerprint: key, androidFingerprint: portableKey, kind: folder?.choice.kind ?? suggestKind(title),
        source: folder?.choice.source ?? AsrRouter.current(), state: folder ? 'queued' : 'review',
        received: now, startMs: suggested.startMs, durationMs: info.durationMs, timeOrigin: suggested.origin,
        error: '', folderId: folder?.id ?? '', parts: 0, days: [], organize: folder?.choice.organize ?? false
      };
      records.push(entry);
      ImportLibrary.save(ctx, records);
      keep = true;
      ImportManager.touch();
      if (folder) {
        ImportManager.pump(ctx);
      }
      return { entry: entry, duplicate: false };
    } finally {
      if (!keep) {
        if (fileIo.accessSync(path)) {
          fileIo.unlinkSync(path);
        }
        fileIo.rmdirSync(dir);
      }
    }
  }

  static confirm(ctx: common.Context, id: string, start: number, choice: ImportChoice): void {
    ImportManager.confirmBatch(ctx, [{ id: id, startMs: start, durationMs: 0 }], choice, false);
  }

  /** 整批校验并一次落盘，避免确认到一半时某个文件已经被移除。 */
  static confirmBatch(ctx: common.Context, times: StartChoice[], choice: ImportChoice, join: boolean): void {
    validate(choice);
    if (!AsrRouter.ready(ctx, choice.source)) {
      throw new Error('import_no_service');
    }
    const all = ImportLibrary.load(ctx);
    const selected: ImportEntry[] = [];
    const ids = new Set<string>();
    for (const row of times) {
      const entry = all.find((r: ImportEntry): boolean => r.id === row.id);
      if (ids.has(row.id) || !Number.isSafeInteger(row.startMs) || row.startMs <= 0 ||
        row.startMs > Date.now() + 60000) {
        throw new Error('import_invalid_choice');
      }
      if (!entry || (entry.state !== 'review' && entry.state !== 'failed') ||
        !fileIo.accessSync(inbox(ctx, row.id) + '/source')) {
        throw new Error('import_missing');
      }
      ids.add(row.id);
      if (entry.startMs !== row.startMs) {
        entry.timeOrigin = 'manual';
      }
      entry.startMs = row.startMs;
      entry.source = choice.source;
      entry.organize = choice.organize;
      entry.kind = choice.kind;
      entry.error = '';
      entry.state = 'queued';
      selected.push(entry);
    }
    if (!selected.length) {
      throw new Error('import_missing');
    }
    for (const group of nearbyGroups(selected, join)) {
      for (const entry of selected) {
        if (group.includes(entry.id)) {
          entry.groupId = group[0];
        }
      }
    }
    ImportLibrary.save(ctx, all);
    ImportManager.touch();
    ImportManager.pump(ctx);
  }

  static discard(ctx: common.Context, id: string): void {
    if (id === ImportManager.active) {
      ImportManager.stopId = id;
      AtomicFile.writeText(inbox(ctx, id) + '/cancel', '1');
      return;
    }
    ImportLibrary.discard(ctx, id);
    ImportManager.touch();
  }

  static pump(ctx: common.Context): void {
    if (ImportManager.running || ImportManager.paused) {
      return;
    }
    ImportManager.running = true;
    FileUse.during<void>(() => ImportManager.drain(ctx)).catch(() => {
      // 元数据不可读时保留待办，用户可在导入页检查，不能覆盖为空队列。
    }).finally(() => {
      ImportManager.running = false;
      ImportManager.active = '';
      ImportManager.touch();
    });
  }

  private static async drain(ctx: common.Context): Promise<void> {
    while (!ImportManager.paused) {
      const entry = ImportLibrary.load(ctx).find((r: ImportEntry): boolean => r.state === 'queued');
      if (!entry) {
        return;
      }
      ImportManager.active = entry.id;
      ImportManager.touch();
      try {
        await ImportManager.decode(ctx, entry);
      } catch (e) {
        const code = failureCode(e as Error);
        if (fileIo.accessSync(`${ctx.filesDir}/import-pending/plan.json`)) {
          throw new Error('import_interrupted');
        }
        if (ImportManager.stopId === entry.id || code === 'import_cancelled') {
          ImportLibrary.discard(ctx, entry.id);
        } else {
          ImportLibrary.resetWork(ctx, entry.id);
          ImportLibrary.update(ctx, entry.id, (r: ImportEntry): void => {
            r.state = 'failed';
            r.error = code;
          });
        }
      } finally {
        ImportManager.stopId = '';
        ImportManager.active = '';
        ImportManager.touch();
      }
    }
  }

  private static async decode(ctx: common.Context, entry: ImportEntry): Promise<void> {
    const dir = inbox(ctx, entry.id);
    const input = dir + '/source';
    if (!fileIo.accessSync(input)) {
      throw new Error('import_missing');
    }
    validate({ kind: entry.kind, source: entry.source, organize: entry.organize });
    if (!AsrRouter.ready(ctx, entry.source)) {
      throw new Error('import_no_service');
    }
    ImportLibrary.resetWork(ctx, entry.id);
    await checkSpace(ctx, Math.ceil(entry.durationMs * 32));
    if (ImportManager.stopId === entry.id) {
      throw new Error('import_cancelled');
    }
    const decoded = await audioInfo(input, dir);
    if (!decoded.count || decoded.durationMs <= 0) {
      throw new Error('import_no_audio');
    }
    const sizes: number[] = [];
    for (let i = 0; i < decoded.count; i++) {
      sizes.push((await fileIo.stat(`${dir}/${i}.wav`)).size);
    }
    if (ImportManager.stopId === entry.id) {
      throw new Error('import_cancelled');
    }
    ImportLibrary.publish(ctx, entry.id, sizes);
    // 复制完成到重载队列之间不能 await。转写驱动不存在时，冷启动从磁盘接着转。
    try {
      Runtime.asrHook?.('import');
    } catch (_) {
      // 已入队，无须再复制一份。
    }
  }
}
