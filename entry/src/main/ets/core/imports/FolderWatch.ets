import { MediaBudget } from '../MediaBudget';
import { BackupLocation } from '../backup/BackupLocation';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { RecordingFolders } from '../../platform/RecordingFolders';
import { ChannelStore } from '../push/ChannelStore';
import { AtomicFile } from '../AtomicFile';
import { FileUse } from '../FileUse';
import { AsrRouter } from '../AsrRouter';
import { FolderSource, ImportChoice, ImportManager } from './ImportManager';
import { ImportLibrary } from './ImportLibrary';
import { FolderAudio, WatchedFolder, expandHistory, stable } from './FolderRules';
import { HISTORY_MODES, IMPORT_KINDS, ImportEntry, SCAN_INTERVAL_MS, STABLE_FOR_MS, validateId } from './ImportRules';

const FOLDER_INDEX: string = 'import-folders.json';

function checkSettings(choice: ImportChoice, history: string): void {
  if (!IMPORT_KINDS.includes(choice.kind) || !HISTORY_MODES.includes(history) ||
    !choice.source || !AsrRouter.resolve(choice.source)) {
    throw new Error('import_invalid_choice');
  }
}

function save(ctx: common.Context, folders: WatchedFolder[]): void {
  AtomicFile.writeText(`${ctx.filesDir}/${FOLDER_INDEX}`, JSON.stringify(folders));
  ImportManager.touch();
}

function current(ctx: common.Context, id: string): WatchedFolder {
  const folder = FolderWatch.all(ctx).find((item: WatchedFolder): boolean => item.id === id);
  if (folder === undefined) {
    throw new Error('import_missing');
  }
  return folder;
}

function change(ctx: common.Context, id: string, callback: (folder: WatchedFolder) => void): void {
  const folders = FolderWatch.all(ctx);
  const target = folders.find((folder: WatchedFolder): boolean => folder.id === id);
  if (!target) {
    throw new Error('import_missing');
  }
  callback(target);
  save(ctx, folders);
}

/** 沿用已运行应用的定时检查和前台恢复机会，不为扫描单独启动保活任务。 */
export class FolderWatch {
  private static running: boolean = false;
  private static timer: number = -1;
  private static next: number = 0;
  private static cursors: Map<string, number> = new Map<string, number>();

  static busy(): boolean {
    return FolderWatch.running;
  }

  static all(ctx: common.Context): WatchedFolder[] {
    const path = `${ctx.filesDir}/${FOLDER_INDEX}`;
    AtomicFile.recover(path);
    if (!fileIo.accessSync(path)) {
      if (fileIo.accessSync(path + '.bak')) {
        throw new Error('import_unreadable');
      }
      return [];
    }
    const folders = JSON.parse(AtomicFile.readText(path)) as WatchedFolder[];
    if (!Array.isArray(folders)) {
      throw new Error('import_unreadable');
    }
    for (const folder of folders) {
      validateId(folder.id);
      checkSettings({ source: folder.source, kind: folder.kind, organize: folder.organize }, folder.history);
      if (!Array.isArray(folder.files) || !folder.uri.startsWith('file://')) {
        throw new Error('import_unreadable');
      }
    }
    return folders;
  }

  static async preview(ctx: common.Context, uri: string): Promise<WatchedFolder> {
    if (BackupLocation.current(ctx) === uri || new ChannelStore(ctx).usesFolder(uri) ||
      FolderWatch.all(ctx).some((folder: WatchedFolder): boolean => folder.uri === uri)) {
      throw new Error('import_same_folder');
    }
    const path = await RecordingFolders.path(uri);
    const now = Date.now();
    const folder: WatchedFolder = {
      id: `${now}`, name: RecordingFolders.folderName(uri), uri: uri, added: now, lastScan: 0,
      history: 'new', enabled: true, accessible: true, error: '', kind: 'normal',
      source: AsrRouter.current(), organize: false, files: []
    };
    folder.files = await RecordingFolders.list(path, folder, true);
    return folder;
  }

  static async add(ctx: common.Context, folder: WatchedFolder, history: string, choice: ImportChoice): Promise<void> {
    checkSettings(choice, history);
    if (!AsrRouter.ready(ctx, choice.source)) {
      throw new Error('import_no_service');
    }
    if (BackupLocation.current(ctx) === folder.uri || new ChannelStore(ctx).usesFolder(folder.uri) ||
      FolderWatch.all(ctx).some((f: WatchedFolder): boolean => f.uri === folder.uri)) {
      throw new Error('import_same_folder');
    }
    await RecordingFolders.persist(folder.uri);
    try {
      const all = FolderWatch.all(ctx);
      if (all.some((f: WatchedFolder): boolean => f.uri === folder.uri)) {
        return;
      }
      folder.source = choice.source;
      folder.kind = choice.kind;
      folder.organize = choice.organize;
      expandHistory(folder, history);
      all.push(folder);
      save(ctx, all);
    } catch (_) {
      await RecordingFolders.revoke(folder.uri);
      throw new Error('import_storage');
    }
    FolderWatch.tick(ctx, true);
  }

  static setEnabled(ctx: common.Context, id: string, enabled: boolean): void {
    change(ctx, id, (folder: WatchedFolder): void => { folder.enabled = enabled; });
    if (enabled) {
      FolderWatch.tick(ctx, true);
    }
  }

  static configure(ctx: common.Context, id: string, history: string, choice: ImportChoice): void {
    checkSettings(choice, history);
    if (!AsrRouter.ready(ctx, choice.source)) {
      throw new Error('import_no_service');
    }
    change(ctx, id, (folder: WatchedFolder): void => {
      folder.kind = choice.kind;
      folder.source = choice.source;
      folder.organize = choice.organize;
      expandHistory(folder, history);
      for (const item of folder.files) {
        if (item.state === 'failed') {
          item.state = 'waiting';
        }
      }
      folder.lastScan = 0;
    });
    FolderWatch.tick(ctx, true);
  }

  static async remove(ctx: common.Context, id: string): Promise<void> {
    const folder = current(ctx, id);
    FolderWatch.setEnabled(ctx, id, false);
    await RecordingFolders.revoke(folder.uri);
    const all = FolderWatch.all(ctx);
    save(ctx, all.filter((f: WatchedFolder): boolean => f.id !== id));
  }

  static queueOne(ctx: common.Context, id: string, name: string): void {
    change(ctx, id, (folder: WatchedFolder): void => {
      const item = folder.files.find((r: FolderAudio): boolean => r.name === name);
      if (!item || !folder.enabled || item.state === 'linked') {
        throw new Error('import_missing');
      }
      item.state = 'waiting';
      folder.lastScan = 0;
    });
    FolderWatch.tick(ctx, true);
  }

  static tick(ctx: common.Context, force: boolean = false): void {
    if (!RecordingFolders.supported() || FolderWatch.running || (!force && Date.now() < FolderWatch.next)) {
      return;
    }
    if (!force && MediaBudget.deferScan()) return;
    FolderWatch.running = true;
    FolderWatch.next = Date.now() + SCAN_INTERVAL_MS;
    ImportManager.touch();
    FileUse.during<void>(() => FolderWatch.scan(ctx, force)).catch(() => {
      // 未能读取索引时保持原状，不创建空表。
    }).finally(() => {
      FolderWatch.running = false;
      ImportManager.touch();
    });
  }

  private static retry(ctx: common.Context, wait: number): void {
    if (FolderWatch.timer >= 0) {
      clearTimeout(FolderWatch.timer);
    }
    FolderWatch.timer = setTimeout(() => {
      FolderWatch.timer = -1;
      // 重试只检查已知的待收项，不能推进下一次发现新文件的时间。
      if (FolderWatch.running || MediaBudget.deferScan() || ImportManager.isPaused()) {
        FolderWatch.retry(ctx, 30000);
        return;
      }
      FolderWatch.running = true;
      FileUse.during<void>(() => FolderWatch.resume(ctx)).catch(() => {
        // 清单不可读时等下次完整扫描，不能据此删除记录。
      }).finally(() => {
        FolderWatch.running = false;
      });
    }, wait);
  }

  private static queued(ctx: common.Context): number {
    return ImportLibrary.load(ctx).filter((r: ImportEntry): boolean => r.state === 'queued').length;
  }

  private static async resume(ctx: common.Context): Promise<void> {
    // 上限四条，回落到一半再续收。排队期间不打开源目录。
    let slots = 4 - FolderWatch.queued(ctx);
    if (slots < 2) {
      FolderWatch.retry(ctx, 30000);
      return;
    }
    let waiting = false;
    for (const folder of FolderWatch.all(ctx)) {
      if (!folder.enabled || !folder.files.some((f: FolderAudio): boolean => f.state === 'waiting')) continue;
      if (slots <= 0) {
        waiting = true;
        break;
      }
      try {
        await RecordingFolders.activate(folder.uri);
        const path = await RecordingFolders.path(folder.uri);
        let attempts = 0;
        const start = FolderWatch.cursors.get(folder.id) ?? 0;
        FolderWatch.cursors.delete(folder.id);
        for (let i = start; i < folder.files.length; i++) {
          const item = folder.files[i];
          if (item.state !== 'waiting') continue;
          if (slots <= 0 || attempts >= 8 || ImportManager.isPaused() || MediaBudget.deferScan()) {
            FolderWatch.cursors.set(folder.id, i);
            waiting = true;
            break;
          }
          if (!stable(item, Date.now())) {
            waiting = true;
            continue;
          }
          const live = current(ctx, folder.id);
          if (!live.enabled || !AsrRouter.ready(ctx, live.source)) break;
          // 复制前后仍检查大小和修改时间。单个文件消失不清理历史或推进完整扫描。
          attempts++;
          if (await FolderWatch.accept(ctx, live, item, path, true)) slots--;
        }
      } catch (_) {
        // 单个目录的权限被撤销时，其余已授权目录仍可续收。
        if (FolderWatch.all(ctx).some((f: WatchedFolder): boolean => f.id === folder.id)) {
          change(ctx, folder.id, (f: WatchedFolder): void => {
            f.error = 'import_no_access';
            f.accessible = false;
          });
        }
      } finally {
        await RecordingFolders.deactivate(folder.uri);
      }
    }
    if (waiting) FolderWatch.retry(ctx, 15000);
  }

  private static async scan(ctx: common.Context, force: boolean): Promise<void> {
    const folders = FolderWatch.all(ctx);
    let pending = false;
    let writing = false;
    for (const original of folders) {
      if (!original.enabled || (!force && Date.now() - original.lastScan < SCAN_INTERVAL_MS)) {
        continue;
      }
      const id = original.id;
      FolderWatch.cursors.delete(id);
      try {
        await RecordingFolders.activate(original.uri);
        const path = await RecordingFolders.path(original.uri);
        const files = await RecordingFolders.list(path, original, false);
        const known = new Set<string>(ImportLibrary.load(ctx).map((entry: ImportEntry): string => entry.id));
        for (const audio of files) {
          if (audio.state === 'linked' && !known.has(audio.linkedId)) {
            audio.state = 'listed';
            audio.linkedId = '';
          }
        }
        const live = current(ctx, id);
        if (!live.enabled || live.history !== original.history || live.source !== original.source ||
          live.kind !== original.kind || live.organize !== original.organize) {
          pending = live.enabled || pending;
          continue;
        }
        // 列目录期间用户可能点了补转；新请求优先。
        const byName = new Map<string, FolderAudio>();
        for (const file of files) {
          byName.set(file.name, file);
        }
        for (const fresh of live.files) {
          if (fresh.state === 'waiting') {
            const listed = byName.get(fresh.name);
            if (listed && listed.state !== 'linked') {
              listed.state = 'waiting';
            }
          }
        }
        change(ctx, id, (folder: WatchedFolder): void => {
          folder.files = files;
          folder.accessible = true;
          folder.error = '';
          folder.lastScan = Date.now();
        });
        let submitted = 0;
        for (const item of files) {
          if (item.state !== 'waiting') {
            continue;
          }
          if (!stable(item, Date.now())) {
            writing = true;
            continue;
          }
          if (submitted >= 4 || ImportManager.isPaused() || (!force && MediaBudget.deferScan()) ||
            FolderWatch.queued(ctx) >= 4) {
            pending = true;
            break;
          }
          const watched = current(ctx, id);
          if (!watched.enabled) {
            break;
          }
          if (!AsrRouter.ready(ctx, watched.source)) {
            change(ctx, id, (f: WatchedFolder): void => { f.error = 'import_no_service'; });
            break;
          }
          await FolderWatch.accept(ctx, watched, item, path);
          submitted++;
        }
      } catch (_) {
        if (FolderWatch.all(ctx).some((f: WatchedFolder): boolean => f.id === id)) {
          change(ctx, id, (folder: WatchedFolder): void => {
            folder.error = 'import_no_access';
            folder.accessible = false;
          });
        }
      } finally {
        await RecordingFolders.deactivate(original.uri);
      }
    }
    if (pending || writing) {
      FolderWatch.retry(ctx, pending && !ImportManager.isPaused() ? 15000 : STABLE_FOR_MS);
    }
  }

  private static async accept(ctx: common.Context, folder: WatchedFolder, item: FolderAudio, path: string,
    partial: boolean = false): Promise<boolean> {
    let linked = '';
    try {
      const child = await RecordingFolders.child(path, item.name);
      const source: FolderSource = {
        id: folder.id, name: item.name, size: item.size, modified: item.modified, choice: {
          kind: folder.kind, source: folder.source, organize: folder.organize
        },
        allowed: (): boolean => {
          const live = current(ctx, folder.id);
          return live.enabled && live.source === folder.source && live.kind === folder.kind &&
            live.organize === folder.organize;
        }
      };
      const received = await ImportManager.receive(ctx, child, source);
      linked = received.entry.id;
    } catch (e) {
      if (partial) {
        // 正在增长或已移走。保留 waiting，交给定期完整扫描刷新元数据。
        return false;
      }
      if ((e as Error).message === 'import_cancelled' || (e as Error).message === 'import_changed') {
        FolderWatch.retry(ctx, STABLE_FOR_MS);
        return false;
      }
    }
    change(ctx, folder.id, (f: WatchedFolder): void => {
      const row = f.files.find((a: FolderAudio): boolean => a.name === item.name);
      if (row) {
        row.linkedId = linked;
        row.state = linked ? 'linked' : 'failed';
        if (!linked) {
          f.error = 'import_failed';
        }
      }
    });
    return linked !== '';
  }
}
