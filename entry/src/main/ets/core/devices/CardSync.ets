import { common } from '@kit.AbilityKit';
import { fileIo, statfs } from '@kit.CoreFileKit';
import { AtomicFile } from '../AtomicFile';
import { FileUse } from '../FileUse';
import { textHash } from '../backup/VolumeFiles';
import { audioInfo } from '../imports/ImportManager';
import { SavedRecorder, TAG } from './Discovery';
import { RecorderDriver, CardRecording } from './RecorderDriver';
import { cardDirectory, readCardState, partialPath } from './RecorderBook';
import { confirmedLive } from './LiveLedger';
import { TransferFile, packetAudio, yieldTransfer } from './TransferFile';
import { CardCommit, CardPart, publishCard, receipt, recoverCard, reloadCardQueue } from './CardQueue';
import { ConfirmedRange, mergeCoverage, missingSamples, placeSamples, wavSlice } from './Timeline';

const LIMIT = 1024 * 1024 * 1024;

export interface SyncResult {
  added: number;
  duplicate: boolean;
  confirmed: boolean;
}

export function transferKey(id: string, file: CardRecording): string {
  // 设备可能修正估算时间；只按稳定标识、版本和格式续传。D3200 的传输头才有精确包数。
  return textHash(JSON.stringify([id, file.name, file.revision, file.format, file.format === 'ogg' ? file.size : 0, file.checksum ?? -1]));
}

function remove(path: string): void {
  try { if (fileIo.accessSync(path)) fileIo.unlinkSync(path); } catch (_) { /* 下次同步再检查。 */ }
}

function check(stopped: () => boolean): void {
  if (stopped()) throw new Error('card_cancelled');
}

async function checkSpace(ctx: common.Context, file: CardRecording): Promise<void> {
  if (!Number.isSafeInteger(file.size) || !Number.isSafeInteger(file.duration) ||
    file.duration < 0 || file.duration > 86400000 || file.size < 0 || file.size > LIMIT ||
    !Number.isSafeInteger(file.start) || file.start <= 0) throw new Error('card_file');
  const source = file.size || file.duration * 32;
  const free = await statfs.getFreeSize(ctx.filesDir);
  const need = file.duration * 32 + source * (file.format.startsWith('opus') ? 2.1 : 1) + 16777216;
  if (free < need) throw new Error('card_storage');
}

async function receive(driver: RecorderDriver, file: CardRecording, path: string, stopped: () => boolean,
  progress: (n: number) => void): Promise<number> {
  const sink = new TransferFile(file, stopped, progress);
  try {
    try {
      await sink.open(path);
      check(stopped);
      await driver.pull(file, sink);
    } finally { sink.close(); }
    check(stopped);
    if (!sink.offset || fileIo.statSync(path).size !== sink.offset || (file.size && sink.offset !== file.size)) {
      throw new Error('card_gap');
    }
    if (file.checksum !== undefined && file.checksum !== sink.checksum) throw new Error('card_checksum');
    return sink.offset;
  } catch (e) {
    const code = (e as Error).message;
    if (code === 'card_checksum' || code === 'card_frame' ||
      (code === 'card_gap' && file.size > 0 && sink.offset > file.size)) remove(path);
    throw e as Error;
  }
}

async function split(file: CardRecording, key: string, work: string, count: number,
  coverage: ConfirmedRange[], stopped: () => boolean): Promise<CardPart[]> {
  const parts: CardPart[] = [];
  const seed = Number.parseInt(key.substring(0, 12), 16);
  let position = 0;
  for (let i = 0; i < count; i++) {
    check(stopped);
    const path = `${work}/${i}.wav`;
    const size = fileIo.statSync(path).size;
    const n = (size - 44) / 2;
    if (!Number.isInteger(n) || n < 1 || n > 400000) throw new Error('card_frame');
    const spans = file.spans ?? [];
    const slices = spans.length ? placeSamples(position, n, spans) : missingSamples(position, n, coverage);
    const whole = slices.length === 1 && slices[0].sample === 0 && slices[0].count === n;
    const original = !whole && slices.length ? AtomicFile.readBytes(path) : undefined;
    for (const slice of slices) {
      const dest = `${work}/part-${parts.length}.wav`;
      if (whole) fileIo.renameSync(path, dest);
      else if (original) {
        const bytes = wavSlice(new Uint8Array(original), slice);
        AtomicFile.writeBytes(dest, bytes.buffer as ArrayBuffer);
      } else throw new Error('card_storage');
      const suffix = String(seed + parts.length).padStart(15, '0');
      parts.push({ at: file.start + Math.round(slice.time / 16), size: 44 + slice.count * 2, suffix: suffix });
    }
    if (!whole) fileIo.unlinkSync(path);
    position += n;
    if (i % 12 === 11) await yieldTransfer();
  }
  // 不能把成功解出的前半段当成整份音频已收妥。部分设备只给出文件长度估算，不能用于硬性校验。
  const expectedMs = file.format === 'opus40' ? Math.floor(file.size / 40) * 20 :
    file.format === 'opus160' ? Math.floor(file.size / 160) * 20 : file.durationKnown ? file.duration : 0;
  if (!position || (expectedMs > 0 && Math.abs(position / 16 - expectedMs) >
    (file.format === 'ogg' ? 2000 : 40))) throw new Error('card_decode');
  return parts;
}

export class CardSync {
  private static active: boolean = false;
  private stopRequested: boolean = false;
  private decoding: string = '';

  cancel(): void {
    this.stopRequested = true;
    if (this.decoding) {
      try { AtomicFile.writeText(this.decoding + '/cancel', '1'); } catch (_) { /* 分段提交前再次检查。 */ }
    }
  }

  async start(ctx: common.Context, record: SavedRecorder, driver: RecorderDriver, file: CardRecording,
    source: string, progress: (n: number) => void, coverage: ConfirmedRange[] = []): Promise<SyncResult> {
    if (CardSync.active) throw new Error('card_busy');
    if (!['custom', 'doubao', 'local', 'official'].includes(source)) throw new Error('card_source');
    CardSync.active = true;
    try {
      return await FileUse.during<SyncResult>(() =>
        this.run(ctx, record, driver, file, source, progress, mergeCoverage(coverage)));
    } finally {
      this.decoding = '';
      CardSync.active = false;
    }
  }

  private async run(ctx: common.Context, record: SavedRecorder, driver: RecorderDriver, file: CardRecording,
    source: string, progress: (n: number) => void, coverage: ConfirmedRange[]): Promise<SyncResult> {
    const stopped = (): boolean => this.stopRequested;
    check(stopped);
    const root = cardDirectory(ctx);
    if (recoverCard(ctx)) reloadCardQueue();
    const key = transferKey(record.id, file);
    const result: SyncResult = { added: 0, duplicate: !!receipt(ctx, key), confirmed: false };
    const raw = partialPath(root, record.id, key);
    // DayoTag 可能在收据持久化后断开。再收到同一文件只校验和重发确认。
    if (result.duplicate && record.kind !== TAG) {
      remove(raw);
      result.confirmed = true;
      return result;
    }
    const work = root + '/work';
    if (fileIo.accessSync(work)) fileIo.rmdirSync(work);
    await checkSpace(ctx, file);
    const bytes = await receive(driver, file, raw, stopped, progress);
    try {
      if (!result.duplicate) {
        fileIo.mkdirSync(work, true);
        progress(-1);
        let input = raw;
        if (file.format === 'opus40' || file.format === 'opus160') {
          input = work + '/audio.ogg';
          await packetAudio(raw, input, file.format === 'opus40' ? 40 : 160, stopped);
        }
        check(stopped);
        this.decoding = work;
        const info = await audioInfo(input, work);
        this.decoding = '';
        // The previous live worker may have saved its last utterance while this file was in transit.
        const known = mergeCoverage(coverage.concat(confirmedLive(ctx, record, file)));
        const parts = await split(file, key, work, info.count, known, stopped);
        check(stopped);
        const plan: CardCommit = { file: key, kind: record.kind, source: source, parts: parts,
          start: file.start, bytes: bytes, finished: Date.now() };
        publishCard(ctx, plan);
        result.added = parts.length;
      }
      remove(raw);
      try {
        await driver.accept(file);
        result.confirmed = true;
      } catch (_) {
        // 已入队的原声只随正常保留策略管理，重新确认时复核设备数据。
        return result;
      }
      return result;
    } catch (e) {
      const code = (e as Error).message;
      if (code === 'import_cancelled' || stopped()) throw new Error('card_cancelled');
      if (code === 'import_storage') throw new Error('card_storage');
      if (code === 'import_no_audio' || code === 'import_unsupported' || code === 'card_decode') {
        remove(raw);
        throw new Error('card_decode');
      }
      throw e as Error;
    } finally {
      this.decoding = '';
      try {
        if (!readCardState(root + '/publishing.json') && fileIo.accessSync(work)) fileIo.rmdirSync(work);
      } catch (_) { /* 绝不删除尚待发布的原声。 */ }
    }
  }
}
