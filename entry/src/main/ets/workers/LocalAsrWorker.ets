import { cpuLimit } from '../core/AsrBudget';
import { groupReady } from '../core/NpuFiles';
import { Modules, Part } from '../core/modules/Modules';
/**
 * 本地离线整段转写 worker（对齐原版 TranscribeSource.Local）：
 * 用随包 SenseVoice / paraformer 模型对一段 WAV 做离线识别；不联网、不计云端用量。
 * - type15 SenseVoice：透传语言设置（auto/zh/en/yue/ja/ko）并开启 ITN（数字/标点规范化，对齐原版）；
 * - type14 paraformer-small：中文轻量档，忽略语言设置；
 * - WAV 解析支持任意 PCM16 采样率/声道，统一转 16k 单声道 Float32 再解码（导入录音也可靠）。
 */
import { ErrorEvent, MessageEvents, ThreadWorkerGlobalScope, util, worker } from '@kit.ArkTS';
import { OfflineRecognizer, OfflineRecognizerConfig, OfflineRecognizerResult, OfflineStream } from 'sherpa_onnx';
import { Context } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { tierModelConfig, tierModelPath, TIER_SENSE_VOICE } from '../core/ModelTier';
import { npuInit, npuTranscribe, npuRelease, npuStatus } from 'libtaoaac.so';

const workerPort: ThreadWorkerGlobalScope = worker.workerPort;
const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';
const SAMPLE_RATE: number = 16000;

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

interface InitMsg {
  msgType: string;
  context: Context;
  tier: number;
  numThreads: number;
  arenaOff: boolean;
  language: string;
  npuFlags?: string;
}

interface JobMsg {
  msgType: string;
  id: number;
  path: string;
  capturing?: boolean;
  autoThreads?: boolean;
}

interface WavData {
  samples: Float32Array;
  sampleRate: number;
  durMs: number;
}

interface PauseChunk {
  start: number;
  end: number;
  overlap: number;
}

interface ChunkResult {
  lang: string;
  start: number;
  end: number;
  text: string;
}

/** 对齐原版 PauseChunks：目标 20s，硬上限 28s，在停顿中点切块；找不到停顿才最安静处硬切并重叠 1s。 */
const CHUNK_TARGET: number = 20 * SAMPLE_RATE;
const CHUNK_LIMIT: number = 28 * SAMPLE_RATE;
/** NPU 固定 400 个 LFR 帧（4 前缀 + 400 帧，60ms/帧）≈ 24s；留余量取 23.5s。 */
const NPU_CHUNK_LIMIT: number = 23500 * SAMPLE_RATE / 1000;
const CHUNK_MIN_PAUSE: number = 320; // 20ms @16k，保持已有切分边界
const CHUNK_BLOCK: number = 320; // 20ms 能量窗

function pauseCuts(samples: Float32Array, from: number, until: number): PauseCuts {
  const found: number[] = [];
  let silenceStart: number = -1;
  let quiet: number = until - CHUNK_BLOCK;
  let quietEnergy: number = Number.MAX_VALUE;
  let at: number = from;
  while (at < until) {
    const end: number = Math.min(at + CHUNK_BLOCK, until);
    const n: number = Math.max(1, end - at);
    let energy: number = 0;
    for (let i = at; i < end; i++) {
      const x: number = samples[i];
      energy += x * x;
    }
    const rms: number = Math.sqrt(energy / n);
    if (rms <= quietEnergy) {
      quietEnergy = rms;
      quiet = Math.floor((at + end) / 2);
    }
    if (rms < 0.006) {
      if (silenceStart < 0) {
        silenceStart = at;
      }
    } else {
      if (silenceStart >= 0 && at - silenceStart >= CHUNK_MIN_PAUSE) {
        found.push(Math.floor((silenceStart + at) / 2));
      }
      silenceStart = -1;
    }
    at = end;
  }
  if (silenceStart >= 0 && until - silenceStart >= CHUNK_MIN_PAUSE) {
    found.push(Math.floor((silenceStart + until) / 2));
  }
  return { found: found, quiet: Math.max(0, Math.min(samples.length - 1, quiet)) };
}

interface PauseCuts {
  found: number[];
  quiet: number;
}

function splitPauseChunks(samples: Float32Array, limitSamples: number = CHUNK_LIMIT): PauseChunk[] {
  const total: number = samples.length;
  const chunkLimit: number = Math.min(limitSamples, CHUNK_LIMIT);
  const chunks: PauseChunk[] = [];
  let start: number = 0;
  let overlap: number = 0;
  while (total - start > CHUNK_TARGET) {
    const back: number[] = pauseCuts(samples,
      Math.max(start + SAMPLE_RATE, start + CHUNK_TARGET - 5 * SAMPLE_RATE),
      start + CHUNK_TARGET).found;
    let cut: number = -1;
    let hard: boolean = false;
    if (back.length > 0) {
      cut = back[back.length - 1];
    } else if (total - start <= chunkLimit) {
      break;
    } else {
      const forward: number[] = pauseCuts(samples, start + CHUNK_TARGET, start + chunkLimit).found;
      if (forward.length > 0) {
        cut = forward[0];
      } else {
        cut = pauseCuts(samples, start + chunkLimit - 5 * SAMPLE_RATE, start + chunkLimit).quiet;
        hard = true;
      }
    }
    if (cut <= start) {
      cut = Math.min(total, start + CHUNK_TARGET);
    }
    chunks.push({ start: start, end: cut, overlap: overlap });
    overlap = hard ? SAMPLE_RATE : 0;
    start = Math.max(start + 1, cut - overlap);
  }
  if (total > start) {
    chunks.push({ start: start, end: total, overlap: overlap });
  }
  // 尾部过短（原版会单独出块）：若并回上一块不超过硬上限则合并，避免 1～2 秒碎片产生幻听尾字。
  if (chunks.length > 1) {
    const last: PauseChunk = chunks[chunks.length - 1];
    const prev: PauseChunk = chunks[chunks.length - 2];
    if (last.end - last.start < 3 * SAMPLE_RATE && last.end - prev.start <= chunkLimit) {
      prev.end = last.end;
      chunks.pop();
    }
  }
  if (chunks.length === 0) {
    chunks.push({ start: 0, end: total, overlap: 0 });
  }
  return chunks;
}

let recognizer: OfflineRecognizer | undefined = undefined;
let workerContext: Context | undefined = undefined;
let initTier: number = 0;
let initLang: string = 'auto';
let initThreads: number = 1;
let initArenaOff: boolean = true;
let initNpuFlags: string = '';
let npuLoaded: boolean = false;
let npuTried: boolean = false;
let npuFailure: string = 'ineligible';
const TOKENS_RAWFILE: string = 'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tokens.txt';
const KIRIN_RAWFILE: string = 'kirin/sensevoice.q8';

let cpuThreads: number = 0;

/** 对齐原版 LocalAsrLanguage.fromCode：仅接受原版支持的 6 个值，未知回落 auto。 */
function cleanLang(v: string): string {
  return (v === 'zh' || v === 'en' || v === 'yue' || v === 'ja' || v === 'ko') ? v : 'auto';
}

function ensureOrtConfig(context: Context): string {
  const path: string = `${context.filesDir}/ort.config`;
  const content: string = 'EnableCpuMemArena=0;EnableMemPattern=0;';
  const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
  fileIo.truncateSync(f.fd, 0);
  fileIo.writeSync(f.fd, content);
  fileIo.closeSync(f);
  return path;
}

function buildRecognizer(context: Context, tier: number, numThreads: number, arenaOff: boolean,
  language: string): OfflineRecognizer {
  const config: OfflineRecognizerConfig = new OfflineRecognizerConfig();
  config.modelConfig = tierModelConfig(tier);
  config.modelConfig.debug = false;
  config.ruleFsts = '';
  config.modelConfig.numThreads = numThreads;
  config.modelConfig.provider = arenaOff ? `cpu:${ensureOrtConfig(context)}` : 'cpu';
  if (tier === TIER_SENSE_VOICE) {
    config.modelConfig.senseVoice.language = cleanLang(language);
    // 对齐原版 LocalAsrLanguage.kt：useInverseTextNormalization = true
    config.modelConfig.senseVoice.useItn = true;
    log('local_asr_lang_cfg', config.modelConfig.senseVoice.language);
  } else {
    log('local_asr_lang_cfg', 'zh_only');
  }
  log('local_asr_model_file', tierModelPath(config.modelConfig, tier));
  const t0: number = Date.now();
  const r: OfflineRecognizer = new OfflineRecognizer(config, context.resourceManager);
  log('local_asr_model_load_ms', Date.now() - t0);
  return r;
}

function onInit(msg: InitMsg): void {
  try {
    workerContext = msg.context;
    initTier = msg.tier;
    initLang = msg.language;
    initThreads = msg.numThreads;
    initArenaOff = msg.arenaOff;
    // Runtime 是线程内单例，worker 看不到主线程的调试开关，必须随 init 消息传过来。
    initNpuFlags = msg.npuFlags !== undefined ? msg.npuFlags : '';
    // CPU sherpa 改为懒加载：NPU（SenseVoice + auto）可用时无需加载 228MB CPU 模型，省约 4-6s 启动与内存；
    // NPU 不可用/失败/显式语种时在首次转写前自动加载。
    workerPort.postMessage({ msgType: 'ready', ok: true, err: '' });
    // #256：NPU 走 NPU 的配置在 worker 启动时就把 7 段 OM 加载好（约 8-11s，在本线程内进行，不阻塞主线程/录音），
    // 否则首句要等这么久才出字；加载期间到达的转写任务会排队到加载完成后执行（与之前懒加载行为一致）。
    if (npuEligible()) {
      const ok: boolean = ensureNpu(msg.context);
      workerPort.postMessage({ msgType: 'preload', npu: ok });
      log('local_asr_npu_preload', ok ? 'ok' : 'skip');
    }
  } catch (e) {
    const err = e as Error;
    log('local_asr_init_error', err.message);
    workerPort.postMessage({ msgType: 'ready', ok: false, err: err.message });
  }
}

function ensureCpu(threads: number): OfflineRecognizer | undefined {
  if (recognizer !== undefined) {
    return recognizer;
  }
  if (workerContext === undefined) {
    return undefined;
  }
  try {
    recognizer = buildRecognizer(workerContext, initTier, threads, initArenaOff, initLang);
    cpuThreads = threads;
    return recognizer;
  } catch (e) {
    const err = e as Error;
    log('local_asr_init_error', err.message);
    return undefined;
  }
}

/**
 * 解析 PCM16 WAV：按 RIFF 块找 fmt/data，不写死 44 字节头；
 * 多声道混成单声道，任意采样率线性重采样到 16k（原版由本地音频解码器完成这一步）。
 */
function readWavSamples(path: string): WavData {
  const st: fileIo.Stat = fileIo.statSync(path);
  const buf: ArrayBuffer = new ArrayBuffer(st.size);
  const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  let n: number = 0;
  try {
    n = fileIo.readSync(f.fd, buf);
  } finally {
    fileIo.closeSync(f);
  }
  if (n !== st.size) throw new Error('WAV 文件读取不完整');
  if (n < 44) {
    throw new Error('WAV 文件过短');
  }
  const dv: DataView = new DataView(buf, 0, n);
  const riff: string = String.fromCharCode(dv.getUint8(0), dv.getUint8(1), dv.getUint8(2), dv.getUint8(3));
  const wave: string = String.fromCharCode(dv.getUint8(8), dv.getUint8(9), dv.getUint8(10), dv.getUint8(11));
  if (riff !== 'RIFF' || wave !== 'WAVE') {
    throw new Error('不是标准 WAV 文件');
  }
  let off: number = 12;
  let fmt: number = 1;
  let channels: number = 1;
  let sampleRate: number = SAMPLE_RATE;
  let bits: number = 16;
  let dataOff: number = -1;
  let dataLen: number = 0;
  while (off + 8 <= n) {
    const id: string = String.fromCharCode(dv.getUint8(off), dv.getUint8(off + 1), dv.getUint8(off + 2), dv.getUint8(off + 3));
    const size: number = dv.getUint32(off + 4, true);
    if (id === 'fmt ' && off + 8 + 16 <= n) {
      fmt = dv.getUint16(off + 8, true);
      channels = dv.getUint16(off + 10, true);
      sampleRate = dv.getUint32(off + 12, true);
      bits = dv.getUint16(off + 22, true);
    } else if (id === 'data') {
      dataOff = off + 8;
      dataLen = Math.min(size, n - dataOff);
      break;
    }
    off += 8 + size + (size % 2);
  }
  if (dataOff < 0 || dataLen <= 0) {
    throw new Error('WAV 缺少音频数据');
  }
  if (fmt !== 1 || bits !== 16) {
    throw new Error(`仅支持 16bit PCM WAV（fmt=${fmt}, bits=${bits}）`);
  }
  if (channels < 1 || channels > 2) {
    throw new Error(`不支持的声道数 ${channels}`);
  }
  if (sampleRate < 8000 || sampleRate > 96000) {
    throw new Error(`不支持的采样率 ${sampleRate}`);
  }
  const frameBytes: number = 2 * channels;
  const frames: number = Math.floor(dataLen / frameBytes);
  if (frames <= 0) {
    throw new Error('空音频');
  }
  const mono: Float32Array = new Float32Array(frames);
  for (let i = 0; i < frames; i++) {
    let sum: number = 0;
    for (let c = 0; c < channels; c++) {
      sum += dv.getInt16(dataOff + i * frameBytes + c * 2, true);
    }
    mono[i] = sum / (channels * 32768.0);
  }
  const durMs: number = Math.round(frames * 1000 / sampleRate);
  if (sampleRate === SAMPLE_RATE) {
    return { samples: mono, sampleRate: sampleRate, durMs: durMs };
  }
  const ratio: number = sampleRate / SAMPLE_RATE;
  const outLen: number = Math.max(1, Math.floor(frames / ratio));
  const out: Float32Array = new Float32Array(outLen);
  for (let i = 0; i < outLen; i++) {
    const pos: number = i * ratio;
    const i0: number = Math.floor(pos);
    const frac: number = pos - i0;
    const a: number = mono[i0];
    const b: number = i0 + 1 < frames ? mono[i0 + 1] : a;
    out[i] = a + (b - a) * frac;
  }
  return { samples: out, sampleRate: SAMPLE_RATE, durMs: durMs };
}

/** NPU 链只烘焙了 language=auto + withitn 前缀；显式语种仍走 CPU sherpa（语言设置语义不变）。 */
function npuEligible(): boolean {
  return Modules.has(Part.Npu) && initTier === TIER_SENSE_VOICE && cleanLang(initLang) === 'auto';
}

// Reject a mixed device graph before the short graph can start loading.
// Only an explicit diagnostic request disables our own CPU recognizer.
function engineFlags(): string {
  return initNpuFlags === '' ? 'nocompat,par,strictnpu' : initNpuFlags;
}

// Prefer the signed bundle. Never mix a new pack with short shards left by an older app.
function initLocalModels(ctx: Context, tokens: string): string {
  const dir = ctx.filesDir + '/om';
  const shortDir = ctx.filesDir + '/om128';
  const manager = ctx.resourceManager;
  const path = TOKENS_RAWFILE.replace('tokens.txt', 'model.int8.onnx');
  let bundled = false;
  try {
    const pack = manager.getRawFdSync(KIRIN_RAWFILE);
    bundled = true;
    try {
      const base = manager.getRawFdSync(path);
      try {
        return npuInit(dir, tokens, engineFlags(), shortDir, base.fd, base.offset, base.length,
          pack.fd, pack.offset, pack.length);
      } finally {
        manager.closeRawFdSync(path);
      }
    } finally {
      manager.closeRawFdSync(KIRIN_RAWFILE);
    }
  } catch (e) {
    // A rejected graph or an invalid base must go directly to the CPU recognizer.
    if (bundled) throw e as Error;
  }

  // Compatibility for installations with only the pre-bundle files.
  if (groupReady(ctx.filesDir, false, true)) {
    const base = manager.getRawFdSync(path);
    try {
      return npuInit(dir, tokens, engineFlags(), groupReady(ctx.filesDir, true, true) ? shortDir : '',
        base.fd, base.offset, base.length);
    } finally {
      manager.closeRawFdSync(path);
    }
  }
  if (groupReady(ctx.filesDir, false, false)) {
    return npuInit(dir, tokens, engineFlags(), groupReady(ctx.filesDir, true, false) ? shortDir : '');
  }
  return 'ERR\tom_missing';
}

function ensureNpu(ctx: Context): boolean {
  if (npuLoaded) {
    return true;
  }
  if (npuTried) {
    return false;
  }
  npuTried = true;
  const t0: number = Date.now();
  try {
    if (npuStatus() === 'ERR\tbackend_unavailable') {
      npuFailure = 'unsupported_device';
      log('local_asr_npu_init', npuFailure);
      return false;
    }
    npuFailure = 'tokens_unavailable';
    const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(TOKENS_RAWFILE);
    const tokensText: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
    npuFailure = 'init_failed';
    const res: string = initLocalModels(ctx, tokensText);
    if (res === 'ERR\tom_missing') npuFailure = 'om_missing_or_invalid';
    log('local_asr_npu_init', `${res.length > 180 ? res.substring(0, 180) : res}:${Date.now() - t0}ms`);
    if (res.indexOf('OK\t') === 0) {
      npuLoaded = true;
      return true;
    }
    if (res.indexOf('ERR\tno_hiai') === 0) npuFailure = 'no_hiai';
    if (res.indexOf('ERR\tload_fail@') === 0) npuFailure = 'chunk_load_failed';
    if (res.indexOf('strict_rejected') >= 0) npuFailure = 'strict_rejected';
  } catch (e) {
    const err = e as Error;
    log('local_asr_npu_init_ex', err.message);
  }
  return false;
}

function chunkStartSec(ch: PauseChunk): number {
  return Math.round(ch.start * 1000 / SAMPLE_RATE) / 1000;
}

function chunkEndSec(ch: PauseChunk): number {
  return Math.round(ch.end * 1000 / SAMPLE_RATE) / 1000;
}

interface DecodedChunk {
  text: string;
  lang: string;
  err: string;
}

function decodeNpu(samples: Float32Array): DecodedChunk {
  // 同步调用，原生侧校验并仅借用视图覆盖的采样区间。
  try {
    const res = npuTranscribe(samples);
    const sep = res.indexOf('\t', 3);
    if (res.startsWith('OK\t') && sep >= 3) {
      return { lang: res.substring(3, sep), text: res.substring(sep + 1).trim(), err: '' };
    }
    return { lang: '', text: '', err: res.substring(0, 180) || 'invalid_response' };
  } catch (_) {
    return { lang: '', text: '', err: 'npu_exception' };
  }
}

function decodeCpu(rec: OfflineRecognizer, wav: WavData, ch: PauseChunk): DecodedChunk {
  // 第三方绑定要求完整缓冲区。单块直接复用，分块用原生切片，避免逐采样的 ArkTS 循环。
  const samples = ch.start === 0 && ch.end === wav.samples.length ?
    wav.samples : wav.samples.slice(ch.start, ch.end);
  const stream: OfflineStream = rec.createStream();
  stream.acceptWaveform({ samples: samples, sampleRate: SAMPLE_RATE });
  rec.decode(stream);
  const result: OfflineRecognizerResult = rec.getResult(stream);
  return { text: (result.text ?? '').trim(), lang: result.lang ?? '', err: '' };
}

// NPU 和 CPU 的单块上限不同。已解码前缀和下一块起点必须逐样本对齐。
function canResume(done: number, original: PauseChunk[], next: PauseChunk[]): boolean {
  if (done <= 0 || done >= next.length || done >= original.length ||
    original[done].start !== next[done].start || original[done].overlap !== next[done].overlap) return false;
  for (let i = 0; i < done; i++) {
    if (original[i].start !== next[i].start || original[i].end !== next[i].end ||
      original[i].overlap !== next[i].overlap) return false;
  }
  return true;
}

const RETRY_NPU_MS: number = 60000;
let npuFailures: number = 0;
let retryNpuAt: number = 0;

function onTranscribe(msg: JobMsg): void {
  const t0 = Date.now();
  try {
    const wav = readWavSamples(msg.path);
    const strict = initNpuFlags.split(',').includes('strictnpu');
    let npu = workerContext !== undefined && npuEligible() && (strict || t0 >= retryNpuAt) && ensureNpu(workerContext);
    if (!npu && strict) {
      throw new Error('npu:' + npuFailure);
    }
    let chunks = splitPauseChunks(wav.samples, npu ? NPU_CHUNK_LIMIT : CHUNK_LIMIT);
    const segs: ChunkResult[] = [];
    let lang = '';
    let completed = 0;
    let kept = 0;
    let rec: OfflineRecognizer | undefined = undefined;
    while (completed < chunks.length) {
      const ch = chunks[completed];
      const ct0 = Date.now();
      let result: DecodedChunk;
      if (npu) {
        result = decodeNpu(wav.samples.subarray(ch.start, ch.end));
        if (result.err !== '') {
          if (strict) throw new Error('npu:inference_failed');
          npuFailures++;
          if (npuFailures >= 2) retryNpuAt = Date.now() + RETRY_NPU_MS;
          const cpuChunks = splitPauseChunks(wav.samples, CHUNK_LIMIT);
          if (canResume(completed, chunks, cpuChunks)) {
            kept = completed;
          } else {
            completed = 0;
            segs.length = 0;
            lang = '';
          }
          log('local_asr_npu_fallback', `${msg.id}:kept=${kept}:failures=${npuFailures}:${result.err}`);
          chunks = cpuChunks;
          npu = false;
          continue;
        }
      } else {
        if (rec === undefined) {
          // NPU 故障时不与已驻留的加速模型争抢资源。短任务不为加线程重建热模型。
          const automatic = msg.autoThreads === true;
          const threads = npuLoaded || (automatic && chunks.length - completed < 4) ?
            1 : cpuLimit(initThreads, automatic, msg.capturing === true);
          rec = ensureCpu(threads);
          if (rec === undefined) throw new Error('本地模型未就绪');
        }
        result = decodeCpu(rec, wav, ch);
      }
      if (result.lang !== '') lang = result.lang;
      if (result.text !== '') {
        segs.push({ start: chunkStartSec(ch), end: chunkEndSec(ch), text: result.text, lang: result.lang });
      }
      completed++;
      log(npu ? 'local_asr_npu_chunk' : 'local_asr_chunk',
        `${msg.id}:${completed}/${chunks.length}:${Date.now() - ct0}ms:ov=${ch.overlap}`);
    }
    if (npu) {
      npuFailures = 0;
      retryNpuAt = 0;
      log('local_asr_provider', `npu:${npuStatus()}`);
    }
    const provider = npu ? 'npu' : (kept > 0 ? 'npu+cpu' : 'cpu');
    const text = segs.map((seg: ChunkResult): string => seg.text).join('');
    const elapsed = Date.now() - t0;
    log('local_asr_done', `${msg.id}:${wav.durMs}ms:${elapsed}ms:chunks=${completed}:src=${provider}:threads=${npu ? 0 : cpuThreads}`);
    workerPort.postMessage({
      msgType: 'result', id: msg.id, ok: true, text: text, segments: segs, ms: elapsed,
      err: '', durMs: wav.durMs, lang: lang, provider: provider, cpuThreads: cpuThreads,
    });
  } catch (e) {
    const err = e as Error;
    log('local_asr_error', err.message);
    workerPort.postMessage({
      msgType: 'result', id: msg.id, ok: false, text: '', segments: [], ms: Date.now() - t0,
      err: err.message, durMs: 0, lang: '', cpuThreads: cpuThreads,
    });
  }
}

workerPort.onmessage = (e: MessageEvents) => {
  try {
    const type: string = (e.data as Record<string, string>).msgType;
    if (type === 'init') {
      onInit(e.data as InitMsg);
    } else if (type === 'transcribe') {
      onTranscribe(e.data as JobMsg);
    } else if (type === 'shutdown') {
      if (npuLoaded) {
        try {
          npuRelease();
        } catch (e1) {
        }
      }
      workerPort.close();
    }
  } catch (err) {
    const e2 = err as Error;
    workerPort.postMessage({ msgType: 'error', where: 'local_worker', message: e2.message });
  }
};

workerPort.onerror = (err: ErrorEvent) => {
  log('local_asr_worker_error', err.message);
};
