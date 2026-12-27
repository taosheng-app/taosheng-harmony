import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { readZip } from 'libtaobackup.so';
import { BackupCrypto } from '../BackupCrypto';
import { BackupScope, BACKUP_SCOPE_VERSION } from '../BackupScope';
import { backupName } from './BackupCatalog';
import { BackupDelta } from '../BackupDelta';
import { OrigRestore, ConvertResult } from '../OrigRestore';
import { Slicer } from '../Coop';
import { fileHash, MAX_UNPACKED, VolumeFile } from './VolumeFiles';
import { cryptVolume } from './VolumeCipher';
import { planRestore, PendingDescriptor } from './RestorePlan';

interface NativeManifest {
  createdAt: number;
  files: VolumeFile[];
  format?: number;
  baseName?: string;
  changed?: string[];
  deleted?: string[];
  scope?: string;
}

export interface RestorePreview {
  root: string;
  tree: string;
  digest: string;
  encrypted: boolean;
  hasSecrets: boolean;
  hasSettings: boolean;
  modern: boolean;
  incremental: boolean;
  files: number;
  bytes: number;
  createdAt: number;
  replaced: number;
  deleted: number;
  converted?: ConvertResult;
  error: string;
}

export function emptyPreview(): RestorePreview {
  return {
    root: '', tree: '', digest: '', encrypted: false, hasSecrets: false, hasSettings: false,
    modern: false, incremental: false, files: 0, bytes: 0, createdAt: 0, replaced: 0, deleted: 0, error: ''
  };
}

export function restoreTemp(ctx: common.Context): string {
  const root = `${ctx.cacheDir}/restore-session-${Date.now()}-${Math.random().toString(16).substring(2, 12) || '0'}`;
  fileIo.mkdirSync(root);
  return root;
}

export function removeSession(ctx: common.Context, root: string): void {
  const prefix = ctx.cacheDir + '/';
  if (!root.startsWith(prefix) || !/^restore-session-\d+-[0-9a-f]+$/.test(root.substring(prefix.length))) return;
  try {
    if (fileIo.accessSync(root)) fileIo.rmdirSync(root);
  } catch (_) {
    // A stale preview is cleared when the app next starts.
  }
}

export function removeStaleSessions(ctx: common.Context): void {
  try {
    for (const name of fileIo.listFileSync(ctx.cacheDir)) removeSession(ctx, ctx.cacheDir + '/' + name);
  } catch (_) {}
}

function manifest(root: string): NativeManifest {
  const path = root + '/manifest.json';
  if (fileIo.statSync(path).size > 32 * 1024 * 1024) throw new Error('restore_manifest_size');
  const mf = JSON.parse(fileIo.readTextSync(path)) as NativeManifest;
  if (mf.format !== undefined && mf.format !== 1 && mf.format !== 2) throw new Error('restore_unsupported_format');
  if (!Array.isArray(mf.files) || !mf.files.length) throw new Error('restore_empty');
  return mf;
}

async function extract(path: string, root: string, encrypted: boolean, pass: string): Promise<void> {
  fileIo.mkdirSync(root, true);
  const plain = root + '.zip';
  try {
    if (encrypted) await cryptVolume(false, path, plain, '', pass);
    await readZip(encrypted ? plain : path, root, MAX_UNPACKED);
  } finally {
    if (fileIo.accessSync(plain)) fileIo.unlinkSync(plain);
  }
}

async function nativeTree(out: RestorePreview, pass: string, fetch: (name: string) => Promise<string>): Promise<void> {
  const mf = manifest(out.tree);
  if (mf.format !== 2) return;
  out.incremental = true;
  const name = mf.baseName || '';
  if (!backupName(name) || !Array.isArray(mf.changed) || !Array.isArray(mf.deleted)) {
    throw new Error('restore_invalid_delta');
  }
  const zip = await fetch(name);
  if (!zip) throw new Error('restore_missing_base');
  if (BackupCrypto.isEncrypted(zip) !== out.encrypted) throw new Error('restore_base_domain');
  const base = out.root + '/base';
  await extract(zip, base, out.encrypted, pass);
  if (manifest(base).format === 2) throw new Error('restore_invalid_base');
  const merged = out.root + '/merged';
  BackupDelta.merge(base, out.tree, mf.changed, mf.deleted, merged);
  fileIo.rmdirSync(base);
  fileIo.rmdirSync(out.tree);
  out.tree = merged;
}

async function verify(ctx: common.Context, out: RestorePreview): Promise<void> {
  const mf = manifest(out.tree);
  out.modern = mf.scope === BACKUP_SCOPE_VERSION;
  out.createdAt = Number.isSafeInteger(mf.createdAt) && mf.createdAt > 0 ? mf.createdAt : 0;
  out.digest = fileHash(out.tree + '/manifest.json');
  const seen = new Set<string>();
  const slicer = new Slicer();
  for (const f of mf.files) {
    const rel = f.path;
    if (!BackupScope.isSafeRelPath(rel) || seen.has(rel)) throw new Error('restore_invalid_path');
    seen.add(rel);
    if (!out.modern && !/^(transcripts|digest|location)\//.test(rel)) continue;
    if (!BackupScope.shouldCollect(rel, out.encrypted) || rel === 'manifest.json' || rel === 'README.md') continue;
    const path = out.tree + '/' + rel;
    if (fileIo.statSync(path).size !== f.size || fileHash(path) !== f.sha256) throw new Error('restore_digest');
    if (rel === 'settings.json') {
      JSON.parse(fileIo.readTextSync(path));
      out.hasSettings = true;
    }
    if (BackupScope.isSensitive(rel)) out.hasSecrets = true;
    out.bytes += f.size;
    out.files++;
    await slicer.step();
  }
  if (!out.files) throw new Error('restore_empty');
  const desc: PendingDescriptor = {
    id: 'preview', at: 0, snapshotZip: '', encrypted: false, replaceSecrets: false, verified: out.files,
    scope: out.modern ? BACKUP_SCOPE_VERSION : 'legacy-v1', hasSettings: out.hasSettings,
    portable: out.converted !== undefined, manifestHash: out.digest
  };
  const plan = await planRestore(ctx, out.tree, desc);
  out.deleted = plan.journal.deleted.length;
  out.replaced = plan.journal.replaced.length;
}

// Validate once in a private workspace. The user confirms the exact decoded tree,
// even if a cloud provider subsequently replaces the source file.
export async function previewRestore(ctx: common.Context, zip: string, pass: string,
  fetch: (name: string) => Promise<string>): Promise<RestorePreview> {
  const out = emptyPreview();
  try {
    out.encrypted = BackupCrypto.isEncrypted(zip);
    if (out.encrypted && !pass) throw new Error('restore_locked');
    out.root = restoreTemp(ctx);
    out.tree = out.root + '/outer';
    await extract(zip, out.tree, out.encrypted, pass);
    const probe = OrigRestore.probeOuter(out.tree);
    if (probe.original) {
      out.encrypted = out.encrypted || probe.encrypted;
      if (out.encrypted && !pass) throw new Error('restore_locked');
      const work = out.root + '/work';
      const native = out.root + '/native';
      const conv = await OrigRestore.convert(ctx, out.tree, pass, work, native, out.encrypted);
      if (!conv.ok) throw new Error(conv.err);
      out.converted = conv;
      if (fileIo.accessSync(work)) fileIo.rmdirSync(work);
      fileIo.rmdirSync(out.tree);
      out.tree = native;
    } else {
      await nativeTree(out, pass, fetch);
    }
    await verify(ctx, out);
  } catch (e) {
    const error = String(e);
    if (out.encrypted && (!pass || error.includes('口令不对'))) out.error = pass ? 'password' : 'locked';
    else if (error.includes('restore_missing_base')) out.error = 'base';
    else if (error.includes('restore_empty')) out.error = 'empty';
    else if (error.includes('restore_unsupported_format')) out.error = 'version';
    else out.error = 'invalid';
    removeSession(ctx, out.root);
    out.tree = '';
    out.digest = '';
  }
  return out;
}
