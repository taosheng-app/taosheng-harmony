import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import statvfs from '@ohos.file.statvfs';
import { writeRecordingZip } from 'libtaobackup.so';
import { AtomicFile } from '../AtomicFile';
import { FileUse } from '../FileUse';
import { SegmentStore } from '../SegmentStore';
import { Deliver } from '../Deliver';
import { coopTick } from '../Coop';
import { UiLanguage } from '../../i18n/UiLanguage';
import { PackSource, RecordingOptions, RecordingRange, selectRecordings, packEntries, packFileName } from './RecordingSelection';

function erase(path: string): void {
  try { fileIo.unlinkSync(path); } catch (_) {}
}

/** The sheet can be reopened while a job is running. Share only a closed, complete ZIP. */
export class RecordingPacker {
  private static current?: RecordingPacker;
  private cancelled: boolean = false;
  private handed: boolean = false;
  private required: number = 0;
  private folder: string = '';
  private temp: string = '';
  private path: string = '';
  name: string = '';
  running: boolean = false;
  saved: boolean = false;
  bytes: number = 0;
  error: string = '';

  static active(): RecordingPacker | undefined {
    return RecordingPacker.current;
  }

  static sweep(ctx: common.Context): void {
    try {
      const dir = ctx.cacheDir + '/recording-packs';
      if (!fileIo.accessSync(dir)) return;
      for (const id of fileIo.listFileSync(dir)) {
        if (!/^\d{13}$/.test(id) || Date.now() - Number(id) < 6 * 3600000) continue;
        const folder = dir + '/' + id;
        if (RecordingPacker.current?.folder !== folder && !fileIo.lstatSync(folder).isSymbolicLink()) {
          try { fileIo.rmdirSync(folder); } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static start(ctx: common.Context, all: PackSource[], range: RecordingRange, options: RecordingOptions): RecordingPacker {
    if (RecordingPacker.current?.running) return RecordingPacker.current;
    RecordingPacker.current?.dismiss();
    const task = new RecordingPacker();
    RecordingPacker.current = task;
    task.name = packFileName(range);
    task.running = true;
    task.run(ctx, all, range, options);
    return task;
  }

  private async run(ctx: common.Context, all: PackSource[], range: RecordingRange, options: RecordingOptions): Promise<void> {
    try {
      await coopTick();
      const clips = selectRecordings(all, range, options);
      if (!clips.length) throw new Error('empty');
      const removed = new Set<string>(SegmentStore.loadTombstones(ctx, true));
      for (const clip of clips) {
        if (removed.has(clip.id)) throw new Error('changed');
        this.required += clip.size;
      }
      this.folder = ctx.cacheDir + '/recording-packs/' + Date.now();
      fileIo.mkdirSync(this.folder, true);
      this.temp = this.folder + '/pack.part';
      this.path = this.folder + '/' + this.name;
      if (statvfs.getFreeSizeSync(this.folder) < this.required + clips.length * 512 + 16 * 1024 * 1024) throw new Error('space');
      const entries = packEntries(clips, options.withText);
      if (entries.names.length > 300000) throw new Error('size');
      await coopTick();
      if (this.cancelled) throw new Error('cancel');
      const size = await FileUse.during<number>(() => writeRecordingZip(ctx.filesDir, entries.names, entries.contents, this.temp));
      if (this.cancelled) throw new Error('cancel');
      const latest = new Set<string>(SegmentStore.loadTombstones(ctx, true));
      if (clips.some((r: PackSource): boolean => latest.has(r.id)) || size !== fileIo.statSync(this.temp).size) throw new Error('changed');
      fileIo.renameSync(this.temp, this.path);
      this.bytes = size;
    } catch (e) {
      const code = (e as Error).message;
      if (!this.cancelled) {
        this.error = code === 'size' ? UiLanguage.text($r('app.string.ui_rp_large')) : code === 'space' ? UiLanguage.text($r('app.string.ui_rp_enough')) :
          code === 'changed' ? UiLanguage.text($r('app.string.ui_rp_changed')) : UiLanguage.text($r('app.string.ui_rp_error'));
      }
    } finally {
      this.running = false;
      if (this.temp) erase(this.temp + '.cancel');
      if (this.cancelled || !this.bytes) this.clear();
      if (this.cancelled && RecordingPacker.current === this) RecordingPacker.current = undefined;
    }
  }

  progress(): number {
    if (this.bytes) return 100;
    try {
      if (this.temp && this.required) return Math.min(99, Math.floor(fileIo.statSync(this.temp).size * 100 / this.required));
    } catch (_) {}
    return 0;
  }

  cancel(): void {
    if (!this.running || this.cancelled) return;
    this.cancelled = true;
    if (this.temp) {
      try { AtomicFile.writeText(this.temp + '.cancel', '1'); } catch (_) {}
    }
  }

  private clear(): void {
    if (!this.folder || this.handed) return;
    try { fileIo.rmdirSync(this.folder); } catch (_) {}
  }

  dismiss(): void {
    if (this.running) return;
    this.clear();
    if (RecordingPacker.current === this) RecordingPacker.current = undefined;
  }

  async share(ctx: common.UIAbilityContext): Promise<string> {
    if (!this.bytes) return '';
    this.handed = true;
    const result = await Deliver.shareFile(ctx, this.path, { title: this.name, saveName: this.name,
      utd: 'general.zip-archive', mimes: ['application/zip', 'application/octet-stream'] });
    return result.message;
  }

  async save(ctx: common.UIAbilityContext): Promise<string> {
    if (!this.bytes) return '';
    let out: fileIo.File | undefined;
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [this.name];
      const uris = await new picker.DocumentViewPicker(ctx).save(options);
      if (!uris.length) return '';
      out = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      await fileIo.copyFile(this.path, out.fd);
      if (fileIo.statSync(out.fd).size !== this.bytes) throw new Error('incomplete');
      this.saved = true;
      return UiLanguage.text($r('app.string.ui_rp_saved'));
    } catch (_) {
      return UiLanguage.text($r('app.string.ui_rp_save_error'));
    } finally {
      if (out) fileIo.closeSync(out);
    }
  }
}
