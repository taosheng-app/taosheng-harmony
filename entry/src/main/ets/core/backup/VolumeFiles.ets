import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { readZip, writeZip } from 'libtaobackup.so';
import { BackupCrypto } from '../BackupCrypto';
import { cryptVolume } from './VolumeCipher';
import { recordOf, Values } from './VolumeSchema';

export const MAX_UNPACKED = 2 * 1024 * 1024 * 1024;
const EMPTY_SHA = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

export interface VolumeFile {
  path: string;
  sha256: string;
  size: number;
}

export interface DayFile extends VolumeFile {
  date: string;
  fingerprint: string;
  schema: number;
}

export interface FeatureEntry {
  name: string;
  sha256: string;
  bytes?: number;
  modified?: number;
}

export interface FeatureVolume extends VolumeFile {
  date: string;
  fingerprint: string;
  files: FeatureEntry[];
}

export interface VolumeManifest {
  format: number;
  schema: number;
  at: number;
  target: string;
  checkpoint: string;
  startedAt: number;
  encrypted: boolean;
  includesSecrets: boolean;
  uploadedPayloadBytes: number;
  files: VolumeFile[];
  days: DayFile[];
  features: FeatureVolume[];
  pendingDeletes: string[];
}

function hex(data: Uint8Array): string {
  let result = '';
  for (let i = 0; i < data.length; i++) result += data[i].toString(16).padStart(2, '0');
  return result;
}

export function textHash(data: string): string {
  if (!data.length) return EMPTY_SHA;
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: util.TextEncoder.create('utf-8').encodeInto(data) });
  return hex(md.digestSync().data);
}

export function fileHash(path: string): string {
  const size = fileIo.statSync(path).size;
  if (!size) return EMPTY_SHA;
  const md = cryptoFramework.createMd('SHA256');
  const buf = new ArrayBuffer(Math.min(size, 1024 * 1024));
  const f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    let read = 0;
    while (read < size) {
      const n = fileIo.readSync(f.fd, buf, { offset: read, length: Math.min(size - read, buf.byteLength) });
      if (n <= 0) throw new Error('Short backup read');
      md.updateSync({ data: new Uint8Array(buf, 0, n) });
      read += n;
    }
  } finally {
    fileIo.closeSync(f);
  }
  return hex(md.digestSync().data);
}

export function fileInfo(root: string, name: string): VolumeFile {
  const path = root + '/' + name;
  return { path: name, sha256: fileHash(path), size: fileIo.statSync(path).size };
}

export function volumeFiles(root: string, prefix: string = ''): string[] {
  const children = fileIo.listFileSync(root);
  const result: string[] = [];
  for (let i = 0; i < children.length; i++) {
    const name = children[i];
    const full = root + '/' + name;
    if (fileIo.statSync(full).isDirectory()) {
      volumeFiles(full, prefix + name + '/').forEach((child: string) => result.push(child));
    } else {
      result.push(prefix + name);
    }
  }
  return result.sort();
}

export function writeVolumeText(path: string, text: string): void {
  const f = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    if (text.length) {
      const bytes = util.TextEncoder.create('utf-8').encodeInto(text);
      if (fileIo.writeSync(f.fd, bytes.buffer as ArrayBuffer) !== bytes.length) throw new Error('Short backup write');
    }
  } finally {
    fileIo.closeSync(f);
  }
}

export function readVolumeJson(path: string): Values {
  if (fileIo.statSync(path).size > 32 * 1024 * 1024) throw new Error('Backup metadata too large');
  try {
    return recordOf(JSON.parse(fileIo.readTextSync(path)) as Object);
  } catch (_) {
    throw new Error('Invalid backup metadata');
  }
}

export function portableAsset(path: string): boolean {
  return /^files\/prompts\/(digest|review|ask|things|merge|night_week)\.md$/.test(path) ||
    path === 'files/skills/overrides.json' ||
    /^files\/skills\/prompts\/[a-z0-9_]+\.md$/.test(path) ||
    /^files\/skills\/mine\/my_[a-z0-9_]+\/(skill\.json|prompt\.md|default\.md)$/.test(path);
}

export async function packVolume(src: string, names: string[], dest: string, password: string): Promise<void> {
  const tmp = password ? dest + '.plain' : dest;
  await writeZip(src, names, tmp);
  if (password) {
    try {
      await cryptVolume(true, tmp, dest, '', password);
    } finally {
      fileIo.unlinkSync(tmp);
    }
  }
}

export async function unpackVolume(source: string, dir: string, remaining: number,
  stored: string, supplied: string): Promise<number> {
  const encrypted = source.endsWith('.enc');
  if (BackupCrypto.isEncrypted(source) !== encrypted) throw new Error('Inconsistent backup encryption');
  const zip = encrypted ? dir + '.zip' : source;
  fileIo.mkdirSync(dir, true);
  try {
    if (encrypted) await cryptVolume(false, source, zip, stored, supplied);
    return await readZip(zip, dir, remaining);
  } finally {
    if (encrypted && fileIo.accessSync(zip)) fileIo.unlinkSync(zip);
  }
}
