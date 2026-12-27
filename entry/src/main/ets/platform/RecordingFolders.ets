import { common } from '@kit.AbilityKit';
import { fileIo, fileShare, picker } from '@kit.CoreFileKit';
import { audioInfo } from '../core/imports/ImportManager';
import { audioName, displayName, importTime, STABLE_FOR_MS } from '../core/imports/ImportRules';
import { FolderAudio, newestFirst, refreshedAudio, stable, WatchedFolder } from '../core/imports/FolderRules';

/** 只请求用户选择的目录，永不遍历子文件夹、写入源目录或跟随符号链接。 */
function policy(uri: string): fileShare.PolicyInfo[] {
  if (!uri.startsWith('file://') || uri.includes('\u0000')) {
    throw new Error('import_no_access');
  }
  return [{ uri: uri, operationMode: fileShare.OperationMode.READ_MODE }];
}

function validChild(name: string): boolean {
  return !!name && name !== '.' && name !== '..' && !/[\\/\x00]/.test(name);
}

export class RecordingFolders {
  static supported(): boolean {
    return canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection') &&
      canIUse('SystemCapability.FileManagement.AppFileService.FolderAuthorization');
  }

  static async pick(ctx: common.UIAbilityContext): Promise<string> {
    if (!RecordingFolders.supported()) {
      throw new Error('import_no_access');
    }
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.selectMode = picker.DocumentSelectMode.FOLDER;
    const result = await new picker.DocumentViewPicker(ctx).select(opts);
    return result.length === 0 ? '' : result[0];
  }

  static async persist(uri: string): Promise<void> {
    await fileShare.persistPermission(policy(uri));
  }

  static async revoke(uri: string): Promise<void> {
    const rules = policy(uri);
    if ((await fileShare.checkPersistentPermission(rules))[0]) {
      await fileShare.revokePermission(rules);
    }
  }

  static async activate(uri: string): Promise<void> {
    const rules = policy(uri);
    if (!(await fileShare.checkPersistentPermission(rules))[0]) {
      throw new Error('import_no_access');
    }
    await fileShare.activatePermission(rules);
  }

  static async deactivate(uri: string): Promise<void> {
    try {
      await fileShare.deactivatePermission(policy(uri));
    } catch (_) {
      // 已被系统撤销时没有需要停用的临时访问。
    }
  }

  static folderName(uri: string): string {
    return displayName(uri.replace(/\/+$/, ''));
  }

  static async path(uri: string): Promise<string> {
    policy(uri);
    // 持久授权保存为 URI，每次访问从已获授权的目录重新取沙箱路径。
    const handle = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try {
      if (!fileIo.statSync(handle.fd).isDirectory() || !handle.path.startsWith('/')) {
        throw new Error('import_no_access');
      }
      return handle.path.replace(/\/+$/, '');
    } finally {
      fileIo.closeSync(handle);
    }
  }

  static async child(path: string, name: string): Promise<string> {
    if (!validChild(name) || !audioName(name) || !path.startsWith('/')) {
      throw new Error('import_no_access');
    }
    const child = path + '/' + name;
    const info = await fileIo.lstat(child);
    if (info.isSymbolicLink() || !info.isFile()) {
      throw new Error('import_no_access');
    }
    return child;
  }

  static async list(path: string, folder: WatchedFolder, preview: boolean): Promise<FolderAudio[]> {
    const names = await fileIo.listFile(path);
    const old = new Map<string, FolderAudio>();
    for (const audio of folder.files) {
      old.set(audio.name, audio);
    }
    const result: FolderAudio[] = [];
    for (const name of names) {
      if (!validChild(name) || name.startsWith('.') || !audioName(name)) {
        continue;
      }
      const child = path + '/' + name;
      const meta = await fileIo.lstat(child);
      if (meta.isSymbolicLink() || !meta.isFile()) {
        continue;
      }
      const modified = Math.round(meta.mtime * 1000);
      const previous = old.get(name);
      const now = Date.now();
      if (previous && previous.modified === modified && previous.size === meta.size &&
        (previous.durationMs > 0 || !stable(previous, now) || previous.state === 'linked')) {
        result.push(previous);
        continue;
      }
      let created: string = '';
      let duration: number = 0;
      if (meta.size > 0 && (preview || modified <= now - STABLE_FOR_MS)) {
        try {
          const info = await audioInfo(child);
          duration = info.durationMs;
          created = info.created;
        } catch (_) {
          // 暂时不可解码的文件不能阻止其它录音显示；确认导入时再检查。
        }
      }
      const start = importTime(name, created, modified, duration, now);
      const item: FolderAudio = {
        name: name, modified: modified, size: meta.size, startMs: start.startMs, durationMs: duration,
        firstSeen: now, existing: preview, state: 'listed', linkedId: ''
      };
      const next = refreshedAudio(item, previous, folder.added, folder.history, now, preview);
      if (duration > 0) {
        next.startMs = start.startMs;
        next.durationMs = duration;
      }
      result.push(next);
    }
    return result.sort(newestFirst);
  }
}
