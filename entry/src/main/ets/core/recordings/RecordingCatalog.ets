import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { coopTick } from '../Coop';
import { EnvSound } from '../EnvSound';
import { ENV_VERDICT_MEDIA } from '../EnvSoundRules';
import { MediaGuard } from '../MediaGuard';
import { MemoryStore } from '../MemoryStore';
import { recordingFile } from './RecordingFile';
import { SegmentStore, TranscriptRow } from '../SegmentStore';
import { SleepEvent, SleepStore } from '../SleepStore';
import { UiLanguage } from '../../i18n/UiLanguage';
import { clipName, clipWords, packDay, PackSource } from './RecordingSelection';

function nightLabel(e: SleepEvent): string {
  const k = e.feedback || e.kind;
  if (k === 'snore') return UiLanguage.text($r('app.string.ui_rp_snore'));
  if (k === 'cough') return UiLanguage.text($r('app.string.ui_rp_cough'));
  if (k === 'talk') return e.mine ? UiLanguage.text($r('app.string.ui_rp_dream')) : UiLanguage.text($r('app.string.ui_rp_night_voice'));
  return UiLanguage.text($r('app.string.ui_rp_misc'));
}

function regular(path: string): number {
  try {
    const s = fileIo.lstatSync(path);
    if (s.isFile() && !s.isSymbolicLink() && s.size > 44) return s.size;
  } catch (_) {}
  return 0;
}

function directory(path: string): boolean {
  const st = fileIo.lstatSync(path);
  return !st.isSymbolicLink() && st.isDirectory();
}

function labelMap(ctx: common.Context, day: string, rows: TranscriptRow[]): Map<string, string> {
  const titles = new Map<string, string>();
  for (const event of MemoryStore.loadDay(ctx, day).events) {
    if (!event.title || !(event.from > 0) || event.to < event.from) continue;
    for (let i = event.from - 1; i < Math.min(event.to, rows.length); i++) {
      const id = rows[i].id.split('#')[0];
      if (!titles.has(id)) titles.set(id, event.title);
    }
  }
  return titles;
}

/** Only recordings created by the recorder. Imported files are managed by their own source settings. */
async function dayClips(ctx: common.Context, day: string, removed: Set<string>,
  cancelled: () => boolean): Promise<PackSource[]> {
  const root = ctx.filesDir + '/segments/' + day;
  if (!directory(root)) return [];
  const names = await fileIo.listFile(root);
  const rows = SegmentStore.loadTranscripts(ctx, day, true);
  const grouped = new Map<string, TranscriptRow[]>();
  const excluded = new Set<string>();
  const titles = labelMap(ctx, day, rows);
  const ranges = MediaGuard.ranges(rows);
  for (const item of EnvSound.flagged(ctx, day)) {
    const r = item.row;
    if (!r.reportedWrong && !r.restored && (r.skipped || r.markMedia || r.verdict === ENV_VERDICT_MEDIA)) {
      excluded.add(r.segmentId);
    }
  }
  for (const row of rows) {
    const id = row.id.split('#')[0];
    const lines: TranscriptRow[] = grouped.get(id) ?? [];
    lines.push(row);
    grouped.set(id, lines);
    if (row.spkName === '外放' || (row.playbackDigest ?? 0) > 0 || MediaGuard.isMedia(row.startMs, ranges)) excluded.add(id);
  }

  const result: PackSource[] = [];
  const seen = new Set<string>();
  for (let i = 0; i < names.length; i++) {
    if (i % 128 === 0) {
      await coopTick();
      if (cancelled()) throw new Error('cancel');
    }
    const name = names[i];
    const file = recordingFile(day, name);
    if (!file || file.imported || removed.has(file.id) || seen.has(file.id)) continue;
    const id = file.id;
    const lines: TranscriptRow[] = grouped.get(id) ?? [];
    if (lines.some((line: TranscriptRow): boolean => !!line.importKind || !!line.importId)) continue;
    const at = file.at;
    const size = regular(root + '/' + name);
    if (!size) continue;
    seen.add(id);
    result.push({ id: id, day: day, at: at, source: 'segments/' + day + '/' + name,
      duration: Math.round((size - 44) / 32), size: size, label: clipName(titles.get(id) ?? '', lines),
      text: clipWords(lines), night: false,
      excluded: excluded.has(id) || file.playback || MediaGuard.isMedia(at, ranges) });
  }
  return result;
}

export async function recordingCatalog(ctx: common.Context, cancelled: () => boolean): Promise<PackSource[]> {
  const clips: PackSource[] = [];
  const root = ctx.filesDir + '/segments';
  const removed = new Set<string>(SegmentStore.loadTombstones(ctx, true));
  const today = packDay(Date.now());
  if (fileIo.accessSync(root) && directory(root)) {
    const days = (await fileIo.listFile(root)).filter((day: string): boolean => /^\d{4}-\d{2}-\d{2}$/.test(day) && day <= today);
    for (const day of days.sort()) {
      if (cancelled()) throw new Error('cancel');
      for (const clip of await dayClips(ctx, day, removed, cancelled)) clips.push(clip);
    }
  }
  const used = new Set<string>();
  for (const s of SleepStore.list(ctx)) {
    if (cancelled()) throw new Error('cancel');
    if (!/^[A-Za-z0-9_-]+$/.test(s.id)) continue;
    for (const e of s.events ?? []) {
      if (!/^events\/[\w-]+\.wav$/.test(e.clip) || e.endMs <= e.startMs) continue;
      const source = 'sleep/' + s.id + '/' + e.clip;
      if (used.has(source)) continue;
      const size = regular(ctx.filesDir + '/' + source);
      if (!size) continue;
      used.add(source);
      clips.push({ id: source, day: packDay(e.startMs), at: e.startMs, duration: e.endMs - e.startMs, source: source,
        size: size, label: nightLabel(e), text: '', night: true, excluded: false });
    }
  }
  return clips;
}
