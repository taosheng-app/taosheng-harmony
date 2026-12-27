import { fileIo } from '@kit.CoreFileKit';
import { MAX_SCHEMA, VOLUME_FORMAT, Values, recordOf } from './VolumeSchema';
import { RowStore } from './VolumeRows';
import { VolumeFile, VolumeManifest, FeatureVolume, MAX_UNPACKED, fileHash, textHash, volumeFiles,
  portableAsset, readVolumeJson, unpackVolume } from './VolumeFiles';

export interface VolumeState {
  manifest: VolumeManifest;
  settings: Values;
  secrets: Values;
  files: string;
  remaining: number;
  hasSecrets: boolean;
}

function check(ok: boolean): void {
  if (!ok) throw new Error('Invalid or incomplete backup');
}

function exactFiles(root: string, names: string[]): void {
  const actual = volumeFiles(root);
  const expected = new Set<string>(names);
  check(names.length === expected.size && actual.length === expected.size);
  actual.forEach((name: string) => check(expected.has(name)));
}

function verify(root: string, file: VolumeFile): void {
  const path = root + '/' + file.path;
  check(fileIo.statSync(path).size === file.size && fileHash(path) === file.sha256);
}

function checkDate(date: string): void {
  check(typeof date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(date) &&
    new Date(date + 'T00:00:00Z').toISOString().slice(0, 10) === date);
}

function validatePreferences(settings: Values, secrets: Values): boolean {
  const types = ['boolean', 'int', 'long', 'float', 'set', 'string'];
  Object.keys(settings).forEach((group: string) => {
    const prefs = recordOf(settings[group]);
    Object.keys(prefs).forEach((key: string) => {
      const item = recordOf(prefs[key]);
      check(types.includes(item['type'] as string) && item['value'] !== undefined);
    });
  });
  let present = false;
  Object.keys(secrets).forEach((group: string) => {
    const values = recordOf(secrets[group]);
    Object.keys(values).forEach((key: string) => {
      check(typeof values[key] === 'string');
      if (values[key] !== '') present = true;
    });
  });
  return present;
}

function manifestFiles(m: VolumeManifest, encrypted: boolean): string[] {
  check(m.format === VOLUME_FORMAT && m.encrypted === encrypted && Number.isSafeInteger(m.at) && m.at > 0);
  check(Number.isInteger(m.schema) && m.schema > 0 && m.schema <= MAX_SCHEMA);
  check(Array.isArray(m.days) && Array.isArray(m.files) && Array.isArray(m.features));
  const suffix = encrypted ? '.zip.enc' : '.zip';
  const names = ['resound-state' + suffix];
  m.days.forEach((item) => {
    checkDate(item.date);
    check(Number.isInteger(item.schema) && item.schema > 0 && item.schema <= m.schema);
    check(item.path === 'days/resound-day-' + item.date + suffix);
    names.push(item.path);
  });
  m.features.forEach((item: FeatureVolume) => {
    checkDate(item.date);
    check(item.path === 'features/resound-features-' + item.date + suffix && Array.isArray(item.files));
    names.push(item.path);
  });
  return names;
}

function checkFiles(dir: string, files: VolumeFile[]): void {
  const required = ['settings.json', 'secrets.json', 'rows.jsonl'];
  const names = ['manifest.json'];
  files.forEach((item: VolumeFile) => {
    check(required.includes(item.path) || portableAsset(item.path));
    names.push(item.path);
  });
  required.forEach((name: string) => check(names.includes(name)));
  exactFiles(dir, names);
  files.forEach((item: VolumeFile) => verify(dir, item));
}

export async function readState(outer: string, work: string, stored: string, supplied: string): Promise<VolumeState> {
  const plain = outer + '/resound-state.zip';
  const encrypted = fileIo.accessSync(plain + '.enc');
  check(fileIo.accessSync(plain) !== encrypted);
  const dir = work + '/state';
  const size = await unpackVolume(encrypted ? plain + '.enc' : plain, dir, MAX_UNPACKED, stored, supplied);
  const mf = readVolumeJson(dir + '/manifest.json') as Object as VolumeManifest;
  exactFiles(outer, manifestFiles(mf, encrypted));
  checkFiles(dir, mf.files);
  const settings = readVolumeJson(dir + '/settings.json');
  const secrets = readVolumeJson(dir + '/secrets.json');
  const hasSecrets = validatePreferences(settings, secrets);
  return { manifest: mf, files: dir + '/files', settings: settings, secrets: secrets,
    hasSecrets: hasSecrets, remaining: MAX_UNPACKED - size };
}

function verifyFeatures(dir: string, item: FeatureVolume, seen: Set<string>): void {
  const names: string[] = [];
  const pairs: string[] = [];
  item.files.forEach((file) => {
    check(/^[a-f0-9]{64}$/.test(file.name) && !seen.has(file.name));
    seen.add(file.name);
    names.push(file.name);
    pairs.push(file.name + ' ' + file.sha256);
  });
  exactFiles(dir, names);
  check(textHash(pairs.join('\n')) === item.fingerprint);
  item.files.forEach((file) => {
    const path = dir + '/' + file.name;
    check(fileHash(path) === file.sha256 && (file.bytes === undefined || fileIo.statSync(path).size === file.bytes));
  });
}

export async function readVolumes(outer: string, work: string, state: VolumeState,
  stored: string, supplied: string): Promise<RowStore> {
  let remaining = state.remaining;
  const rows = new RowStore(work);
  await rows.load(work + '/state/rows.jsonl', true);
  const mf = state.manifest;
  const dir = work + '/volume';
  for (let i = 0; i < mf.days.length; ++i) {
    const day = mf.days[i];
    verify(outer, day);
    remaining -= await unpackVolume(outer + '/' + day.path, dir, remaining, stored, supplied);
    exactFiles(dir, ['rows.jsonl']);
    const path = dir + '/rows.jsonl';
    check(fileHash(path) === day.fingerprint);
    await rows.load(path, false);
    fileIo.rmdirSync(dir);
  }
  const seen = new Set<string>();
  for (let i = 0; i < mf.features.length; ++i) {
    const feature = mf.features[i];
    verify(outer, feature);
    remaining -= await unpackVolume(outer + '/' + feature.path, dir, remaining, stored, supplied);
    verifyFeatures(dir, feature, seen);
    fileIo.rmdirSync(dir);
  }
  rows.verifyLinks();
  return rows;
}
