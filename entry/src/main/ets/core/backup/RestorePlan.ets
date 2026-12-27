import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { ImportArchive, IMPORT_INDEX } from '../imports/ImportArchive';
import { BackupScope, BACKUP_SCOPE_VERSION, SETTINGS_EXPORT_NAME } from '../BackupScope';
import { JournalData } from '../RestoreJournal';
import { Slicer } from '../Coop';
import { fileHash } from './VolumeFiles';

interface PendingFile {
  path: string;
  sha256: string;
}

interface PendingManifest {
  createdAt?: number;
  files: PendingFile[];
}

export interface PendingDescriptor {
  id: string;
  at: number;
  snapshotZip: string;
  encrypted: boolean;
  replaceSecrets: boolean;
  scope: string;
  hasSettings: boolean;
  verified: number;
  portable?: boolean;
  manifestHash?: string;
}

export interface RestorePlan {
  journal: JournalData;
  pkgAt: number;
  history: string;
}

const RECORDS = new Set<string>([
  'sleep/history.json', 'recording-history.jsonl', 'quiet-segments.jsonl', 'items.json', 'todos_state.json', 'stars.json', 'things.json', 'things_state.json',
  'topics.json', 'marks.json', 'ask.json', 'env_sounds.jsonl', 'location/place_cache.json',
  'location/manual_places.json', 'skills/cards.json', 'skills/runs.json'
]);

function legacyData(rel: string): boolean {
  return /^(transcripts|digest|location)\//.test(rel);
}

// 通用包只镜像有对应语义的历史记录。未携带的本机偏好、模板、声纹和任务保持原样。
function portableData(rel: string): boolean {
  return RECORDS.has(rel) || rel === 'screen-time/bounds.json' ||
    /^screen-time\/events\/\d{4}-\d\d-\d\d\.jsonl$/.test(rel) ||
    /^screen-time\/(events|apps|gaps)\.jsonl$/.test(rel) ||
    /^(?:transcripts|playback)\/\d{4}-\d\d-\d\d\.jsonl$/.test(rel) ||
    /^(?:digest|diary)\/\d{4}-\d\d-\d\d\.json$/.test(rel) ||
    /^location\/points-\d{4}-\d\d-\d\d\.json$/.test(rel) || /^sleep\/[^/]+\/meta\.json$/.test(rel) ||
    /^import-notes\/\d{13,15}\.json$/.test(rel);
}

export async function planRestore(ctx: common.Context, tree: string, desc: PendingDescriptor): Promise<RestorePlan> {
  const manifestPath = tree + '/manifest.json';
  if (desc.manifestHash && fileHash(manifestPath) !== desc.manifestHash) throw new Error('restore_manifest_changed');
  const mf = JSON.parse(fileIo.readTextSync(manifestPath)) as PendingManifest;
  if (!Array.isArray(mf.files) || !mf.files.length) throw new Error('restore_empty');
  const journal: JournalData = {
    id: desc.id, at: Date.now(), phase: 'applying', originals: true, snapshotZip: desc.snapshotZip,
    encrypted: desc.encrypted, created: [], replaced: [], deleted: [], settings: false
  };
  const v2 = desc.scope === BACKUP_SCOPE_VERSION;
  const keep = new Set<string>();
  const protectedFiles = ImportArchive.protectedFiles(ctx);
  const slice = new Slicer();
  let history = '';
  for (const file of mf.files) {
    const rel = file.path;
    if (!BackupScope.isSafeRelPath(rel) || keep.has(rel)) throw new Error('restore_invalid_path');
    keep.add(rel);
    if ((!v2 && !legacyData(rel)) || rel === 'README.md' || rel === 'manifest.json' ||
      protectedFiles.has(rel) || !BackupScope.shouldCollect(rel, desc.replaceSecrets)) continue;
    const src = tree + '/' + rel;
    if (fileHash(src) !== file.sha256) throw new Error('restore_pending_changed');
    await slice.step();
    if (rel === SETTINGS_EXPORT_NAME) {
      journal.settings = true;
      continue;
    }
    if (rel === IMPORT_INDEX) history = ImportArchive.mergeHistory(ctx, fileIo.readTextSync(src));
    const dst = ctx.filesDir + '/' + rel;
    if (fileIo.accessSync(dst)) {
      if (fileIo.statSync(dst).isDirectory()) throw new Error('restore_destination_directory');
      journal.replaced.push(rel);
    } else {
      journal.created.push(rel);
    }
  }

  if (!journal.created.length && !journal.replaced.length && !journal.settings) throw new Error('restore_empty');
  // 仅替换包内明确选中的凭据。缺失凭据、待处理的导入分组和文件不参与镜像删除。
  for (const rel of BackupScope.listRelFiles(ctx.filesDir, false)) {
    if (keep.has(rel) || protectedFiles.has(rel) || rel === IMPORT_INDEX || rel === SETTINGS_EXPORT_NAME ||
      (!keep.has(IMPORT_INDEX) && rel.startsWith('import-notes/'))) continue;
    if ((!v2 && !legacyData(rel)) || (desc.portable && !portableData(rel))) continue;
    journal.deleted.push(rel);
  }
  const at = mf.createdAt;
  return { journal: journal, history: history, pkgAt: at && Number.isSafeInteger(at) && at > 0 ? at : 0 };
}
