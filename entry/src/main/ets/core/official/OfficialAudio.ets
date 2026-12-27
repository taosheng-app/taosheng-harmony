import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AsrResult, AsrSegment } from '../CloudAsr';
import { AsrSchedule } from '../AsrSchedule';
import { AppFlags } from '../Settings';
import { Hotwords } from '../Hotwords';
import { localMidnight } from './AccountLedger';
import { readCatalog } from './Checkout';
import { hexDigest, utf8 } from './OfficialCrypto';
import { ServiceFailure } from './OfficialWire';
import { OfficialMeter, LedgerRun } from './OfficialMeter';
import { validAmount } from './Wallet';
import { explain } from './OfficialText';

interface Sentence {
  startMs: number;
  endMs: number;
  text: string;
  speakerTag?: string;
}

interface AudioReply {
  sentences: Sentence[];
}

export function audioMillis(bytes: Uint8Array): number {
  if (bytes.length < 46) throw new ServiceFailure('AUDIO_INVALID');
  const v = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (v.getUint32(0) !== 0x52494646 || v.getUint32(8) !== 0x57415645) throw new ServiceFailure('AUDIO_INVALID');
  let offset = 12;
  let rate = 0;
  while (offset <= bytes.length - 8) {
    const type = v.getUint32(offset);
    const n = v.getUint32(offset + 4, true);
    offset += 8;
    if (n > bytes.length - offset) break;
    if (type === 0x666d7420 && n >= 16 && v.getUint16(offset, true) === 1 &&
      v.getUint16(offset + 2, true) === 1 && v.getUint16(offset + 14, true) === 16) {
      rate = v.getUint32(offset + 4, true) * 2;
    }
    if (type === 0x64617461 && rate > 0 && n > 0 && n % 2 === 0) return Math.max(1, Math.round(n * 1000 / rate));
    offset += n + (n % 2);
  }
  throw new ServiceFailure('AUDIO_INVALID');
}

export function audioResult(raw: string, duration: number, elapsed: number): AsrResult {
  const sentences = (JSON.parse(raw) as AudioReply).sentences;
  if (!Array.isArray(sentences)) throw new ServiceFailure('INVALID_REPLY');
  let full = '';
  const rows: AsrSegment[] = [];
  for (const row of sentences) {
    if (!row || typeof row.text !== 'string' || !row.text.trim() || !validAmount(row.startMs) ||
      !validAmount(row.endMs) || row.startMs > row.endMs || row.endMs > duration) throw new ServiceFailure('INVALID_REPLY');
    const speaker = Number(row.speakerTag ?? '0');
    const text = AppFlags.hotwordFix ? Hotwords.correct(row.text).text : row.text;
    rows.push({ start: row.startMs / 1000, end: row.endMs / 1000, text: text, speaker: validAmount(speaker) ? speaker : 0 });
    full += text;
  }
  return { ok: true, text: full, segments: rows, durationMs: duration, elapsedMs: elapsed, err: '',
    httpCode: 200, source: 'official', modelTag: 'TaoSheng' };
}

function bytesAt(path: string): Uint8Array {
  const f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const n = fileIo.statSync(f.fd).size;
    if (n < 46 || n > 10 * 1024 * 1024) throw new ServiceFailure('AUDIO_INVALID');
    const bytes = new ArrayBuffer(n);
    if (fileIo.readSync(f.fd, bytes) !== n) throw new ServiceFailure('AUDIO_INVALID');
    return new Uint8Array(bytes);
  } finally {
    fileIo.closeSync(f);
  }
}

export function audioEstimate(duration: number, minutes: number): number {
  if (!Number.isFinite(minutes) || minutes <= 0 || !validAmount(duration)) throw new ServiceFailure('FEATURE_DISABLED');
  return Math.ceil(duration / (60 * minutes));
}

/** 设备内串行核对今日流水。音频以原始 WAV 作为签名请求体，不单独上传文件。 */
export class OfficialAudio {
  private static chain: Promise<void> = Promise.resolve();
  static reason: string = '';

  static request(ctx: common.Context, path: string, explicit: boolean, at: number,
    allowed?: () => boolean): Promise<AsrResult> {
    const task = OfficialAudio.chain.then(async (): Promise<AsrResult> => {
      const start = Date.now();
      try {
        const out = await OfficialAudio.recognize(ctx, path, explicit, at, allowed);
        OfficialAudio.reason = '';
        return out;
      } catch (e) {
        const err = e as ServiceFailure;
        const note = explain(e as Error);
        OfficialAudio.reason = note;
        return { ok: false, text: '', source: 'official', segments: [], durationMs: 0, elapsedMs: Date.now() - start,
          httpCode: err.status ?? 0, err: note, hold: err.code !== 'AUDIO_INVALID' };
      }
    });
    OfficialAudio.chain = task.then(() => {}, () => {});
    return task;
  }

  private static async recognize(ctx: common.Context, path: string, explicit: boolean, at: number,
    allowed?: () => boolean): Promise<AsrResult> {
    const now = Date.now();
    const meter = OfficialMeter.get(ctx);
    const account = meter.account;
    const cap = account.asrCap;
    const start = localMidnight(now);
    const check = (): void => {
      if (allowed && !allowed()) throw new ServiceFailure('CONSENT_REQUIRED');
      if (AppFlags.asrWifiOnly && !AsrSchedule.onWifi()) throw new ServiceFailure('NETWORK');
      if (account.asrCap !== cap || localMidnight(Date.now()) !== start) throw new ServiceFailure('DAILY_LIMIT');
    };
    check();
    const permit = await meter.authorize('asr', explicit);
    const bytes = bytesAt(path);
    const ms = audioMillis(bytes);
    const data = await readCatalog(account.api);
    const expected = audioEstimate(ms, data.minutesPerCredit?.['asr'] ?? 0);
    const wallet = await account.refresh();
    if (wallet.paid + wallet.current + (permit.trial ? wallet.trial : 0) < expected) {
      throw new ServiceFailure(!permit.trial && wallet.trial > 0 ? 'TRIAL_RESTRICTED' : 'INSUFFICIENT_TOKENS');
    }
    const maximum = cap * 1000;
    if (maximum > 0 && (expected > maximum || await account.ledger.asrSpent(start, maximum - expected) > maximum - expected)) {
      throw new ServiceFailure('DAILY_LIMIT');
    }
    check();
    const digest = hexDigest(utf8(String(at) + '|' + hexDigest(bytes)));
    const item = meter.journal.begin(permit.owner, 'asr', digest);
    let done = false;
    try {
      const run: LedgerRun = { id: explicit ? item.id : 'asr-day-' + String(start).padStart(13, '0'),
        action: explicit ? 'manual' : 'auto' };
      const headers: Record<string, string> = { 'X-TS-Run': JSON.stringify(run) };
      const route = '/v1/asr?format=wav&durationMs=' + ms + '&requestId=' + item.id;
      const raw = await meter.send(permit, item.id, { path: route, data: bytes, headers: headers,
        contentType: 'application/octet-stream', timeout: 300000 }, check);
      if (AppFlags.hotwordFix) Hotwords.load(ctx);
      const result = audioResult(raw, ms, Date.now() - now);
      done = true;
      return result;
    } catch (e) {
      const err = e as ServiceFailure;
      // 明确未接受的请求可以重新开始。结果不明时只保留同一个请求号。
      if (!item.resumed && [400, 401, 402, 403, 413, 429].includes(err.status)) done = true;
      if ((item.resumed && err.code === 'INVALID_REQUEST') || err.code === 'NETWORK') {
        throw new ServiceFailure('AUDIO_UNCERTAIN');
      }
      throw err;
    } finally {
      meter.journal.end(item, done);
    }
  }
}
