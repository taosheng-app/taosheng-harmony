import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { writeZip } from 'libtaobackup.so';
import { DAY_SCHEMA, VOLUME_FORMAT, Values, encodeVolumeRow, volumeDay, volumeKey } from './VolumeSchema';
import { VolumeManifest, DayFile, fileInfo, fileHash, packVolume, portableAsset,
  volumeFiles, writeVolumeText } from './VolumeFiles';

export interface VolumePreferences {
  settings: Record<string, Object>;
  secrets: Record<string, Object>;
}

export class VolumeWriter {
  private work: string;
  private state: string;
  private bundle: string;
  private dayNames = new Set<string>();
  private ids = new Map<string, Map<string, number>>();
  private emitted = new Set<string>();
  private buffers = new Map<string, string>();
  private buffered: number = 0;
  private schema: number = DAY_SCHEMA;

  constructor(work: string) {
    this.work = work;
    this.state = work + '/state';
    this.bundle = work + '/bundle';
    fileIo.mkdirSync(this.state, true);
    fileIo.mkdirSync(this.bundle + '/days', true);
    writeVolumeText(this.state + '/rows.jsonl', '');
  }

  // Native string IDs are scoped to a table. Reserve the numeric ID before
  // serializing references so a late-night row can link to the following day.
  id(table: string, key: string): number {
    if (!key) throw new Error('Missing native id');
    let map = this.ids.get(table);
    if (!map) {
      map = new Map<string, number>();
      this.ids.set(table, map);
    }
    if (!map.has(key)) map.set(key, map.size + 1);
    return map.get(key) as number;
  }

  lookup(table: string, key: string | undefined): number {
    return key ? (this.ids.get(table)?.get(key) ?? 0) : 0;
  }

  add(table: string, values: Record<string, Object>): void {
    const line = encodeVolumeRow(table, values);
    const key = table + ':' + volumeKey(table, values);
    if (this.emitted.has(key)) throw new Error('Duplicate row in source');
    this.emitted.add(key);
    if (table === 'voiceprint_others') this.schema = 51;
    const day = volumeDay(table, values);
    if (day && !this.dayNames.has(day)) {
      this.dayNames.add(day);
      fileIo.mkdirSync(this.work + '/' + day, true);
    }
    this.buffers.set(day, (this.buffers.get(day) ?? '') + line);
    this.buffered += line.length;
    if (this.buffered >= 512 * 1024) this.flush();
  }

  private flush(): void {
    this.buffers.forEach((text: string, day: string) => {
      const dir = day ? this.work + '/' + day : this.state;
      const f = fileIo.openSync(dir + '/rows.jsonl', fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY |
        fileIo.OpenMode.APPEND);
      try {
        const bytes = util.TextEncoder.create('utf-8').encodeInto(text);
        if (fileIo.writeSync(f.fd, bytes.buffer as ArrayBuffer) !== bytes.byteLength) {
          throw new Error('Short backup write');
        }
      } finally {
        fileIo.closeSync(f);
      }
    });
    this.buffers.clear();
    this.buffered = 0;
  }

  asset(name: string, text: string): void {
    if (!portableAsset(name)) throw new Error('Unsupported asset');
    const dest = this.state + '/' + name;
    fileIo.mkdirSync(dest.substring(0, dest.lastIndexOf('/')), true);
    writeVolumeText(dest, text);
  }

  async close(dest: string, prefs: VolumePreferences, password: string): Promise<number> {
    this.flush();
    const encrypted = password !== '';
    const suffix = encrypted ? '.zip.enc' : '.zip';
    const dates: string[] = [];
    this.dayNames.forEach((d: string) => dates.push(d));
    dates.sort();
    const at = Date.now();
    const hasSecrets = encrypted && Object.keys(prefs.secrets).length > 0;
    const manifest: VolumeManifest = {
      format: VOLUME_FORMAT, schema: this.schema, at: at, startedAt: at,
      target: 'export', checkpoint: util.generateRandomUUID(), encrypted: encrypted, includesSecrets: hasSecrets,
      uploadedPayloadBytes: 0, files: [], days: [], features: [], pendingDeletes: []
    };
    writeVolumeText(this.state + '/settings.json', JSON.stringify(prefs.settings));
    writeVolumeText(this.state + '/secrets.json', hasSecrets ? JSON.stringify(prefs.secrets) : '{}');
    const files = volumeFiles(this.state);
    for (let i = 0; i < files.length; i++) manifest.files.push(fileInfo(this.state, files[i]));
    const names: string[] = [];
    for (let i = 0; i < dates.length; i++) {
      const date = dates[i];
      const dir = this.work + '/' + date;
      const path = 'days/resound-day-' + date + suffix;
      await packVolume(dir, ['rows.jsonl'], this.bundle + '/' + path, password);
      const file = fileInfo(this.bundle, path);
      const day: DayFile = { date: date, fingerprint: fileHash(dir + '/rows.jsonl'), path: path,
        size: file.size, sha256: file.sha256, schema: DAY_SCHEMA };
      manifest.days.push(day);
      manifest.uploadedPayloadBytes += file.size;
      names.push(path);
      fileIo.rmdirSync(dir);
    }
    writeVolumeText(this.state + '/manifest.json', JSON.stringify(manifest));
    files.push('manifest.json');
    const stateName = 'resound-state' + suffix;
    await packVolume(this.state, files, this.bundle + '/' + stateName, password);
    names.unshift(stateName);
    return writeZip(this.bundle, names, dest);
  }
}
