import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from '../AtomicFile';
import { textHash } from '../backup/VolumeFiles';
import { BEAN, SONI, SavedRecorder } from './Discovery';
import { LiveOrigin } from './LiveOrigin';
import { cardDirectory, readCardState } from './RecorderBook';
import { CardRecording } from './RecorderDriver';
import { ConfirmedRange, mergeCoverage } from './Timeline';

export function liveKey(item: SavedRecorder, name: string): string {
  if (!name || name.length > 128) return '';
  return textHash(JSON.stringify([item.id, item.kind, name]));
}

function filename(ctx: common.Context, key: string): string {
  if (!/^[a-f0-9]{64}$/.test(key)) throw new Error('card_store');
  return cardDirectory(ctx) + '/' + key + '.live';
}

function ranges(path: string): ConfirmedRange[] {
  const text = readCardState(path);
  if (!text) return [];
  const spans = JSON.parse(text) as ConfirmedRange[];
  if (!Array.isArray(spans)) throw new Error('card_store');
  return mergeCoverage(spans);
}

/** Only called after segment audio AND its queue entry have both been saved. */
export function savedLive(ctx: common.Context, origin: LiveOrigin, count: number): void {
  if (!origin.key || count <= 0) return;
  const path = filename(ctx, origin.key);
  const spans = ranges(path);
  spans.push({ from: origin.from, to: origin.from + count });
  AtomicFile.writeText(path, JSON.stringify(mergeCoverage(spans)));
}

function forFile(ctx: common.Context, item: SavedRecorder, file: CardRecording): string {
  // 再编码的 WAV 和未知位置的声音不能按原来 Opus 的采样位置裁剪。
  if ((item.kind === SONI && file.format === 'opus40') || (item.kind === BEAN && file.format === 'opus160')) {
    return filename(ctx, liveKey(item, file.name));
  }
  return '';
}

export function confirmedLive(ctx: common.Context, item: SavedRecorder, file: CardRecording): ConfirmedRange[] {
  try {
    const path = forFile(ctx, item, file);
    return path ? ranges(path) : [];
  } catch (_) { return []; }
}

export function consumedLive(ctx: common.Context, item: SavedRecorder, file: CardRecording): void {
  try {
    const path = forFile(ctx, item, file);
    if (path && fileIo.accessSync(path)) fileIo.unlinkSync(path);
  } catch (_) { /* 收据仍独立生效。 */ }
}
