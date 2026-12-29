# -*- coding: utf-8 -*-
"""#313 数据写入持久化对齐原版（防 App 突然中断/闪退丢数据）源码与行为契约自测。

覆盖：
1. AtomicFile：关键 JSON/状态用 `.tmp + fsync + rename`（带 `.bak` 恢复）替换整文件 TRUNC；
   JSONL/心跳/原文追加写完整行 + fsync，并给旧文件缺换行补换行；单行损坏不拖垮整份读取。
2. 录音片段 spool：对齐原版 SegmentFiles/SpeechSegmenter——逐帧落 `.recording`、1 秒人声写
   `.recording.confirmed`、断句原子改名 `.pcm`、页面保存 WAV+pending 后 ack 删除；启动恢复
   带 confirmed 且字节数达标的片段，重试失败留 `.pcm`，±1.5s 去重且可补 pending。
3. 睡眠/会话/状态关键写入：SleepStore meta、SleepDetectWorker wav、
   SessionStore meta/segments、recording_state.json、heartbeats 全部对齐持久化写法。
"""
import io
import os
import re

from pathlib import Path
REPO_ROOT = Path(__file__).resolve().parents[1]
SRC = str(REPO_ROOT / 'entry' / 'src' / 'main' / 'ets')
ATOMIC = os.path.join(SRC, 'core', 'AtomicFile.ets')
SPOOL = os.path.join(SRC, 'core', 'SegmentSpool.ets')
SEG = os.path.join(SRC, 'core', 'SegmentStore.ets')
SESS = os.path.join(SRC, 'core', 'SessionStore.ets')
SLEEP = os.path.join(SRC, 'core', 'SleepStore.ets')
SDET = os.path.join(SRC, 'workers', 'SleepDetectWorker.ets')
WORKER = os.path.join(SRC, 'workers', 'AsrWorker.ets')
RECORD = os.path.join(SRC, 'pages', 'Record.ets')

passed = 0
failed = 0


def check(name, cond, detail=''):
    global passed, failed
    if cond:
        passed += 1
        print('PASS', name)
    else:
        failed += 1
        print('FAIL', name, detail)


def read(p):
    return io.open(p, encoding='utf-8').read()


def block(text, start_pat, end_pat):
    a = text.find(start_pat)
    if a < 0:
        return ''
    b = text.find(end_pat, a + len(start_pat))
    return text[a:b if b > 0 else len(text)]


atomic = read(ATOMIC)
spool = read(SPOOL)
recovery = read(os.path.join(SRC, 'core', 'SpoolRecovery.ets'))
seg = read(SEG)
sess = read(SESS)
sleep = read(SLEEP)
sdet = read(SDET)
worker = read(WORKER)
messages = read(os.path.join(SRC, 'capture', 'AsrMessages.ets'))
record = read(RECORD)

# ---------- 1. AtomicFile ----------
check('AtomicFile 文件存在且导出类', 'export class AtomicFile' in atomic)
for m in ['static recover(path: string): void', 'static writeText(path: string, text: string): void',
          'static writeBytes(path: string, data: ArrayBuffer): void',
          'static readText(path: string): string', 'static readBytes(path: string): ArrayBuffer | undefined',
          'static appendLine(path: string, line: string): void']:
    check('AtomicFile 提供 ' + m.split('(')[0].replace('static ', ''), m in atomic)
wb = block(atomic, 'static writeBytes(', 'static readText(')
check('writeBytes 先写 .tmp 临时文件', "const tmp: string = `${path}.tmp`;" in wb and 'openSync(tmp,' in wb)
check('writeBytes 写完 fsyncSync 再 close', 'fileIo.writeSync(fp.fd, data);' in wb and
      wb.find('fileIo.fsyncSync(fp.fd)') > 0 and wb.find('fileIo.fsyncSync(fp.fd)') < wb.find('fileIo.closeSync(fp)'))
check('原子读写检测不完整的字节数', atomic.count('written !== data.byteLength') == 2 and
      atomic.count('fileIo.readSync(fp.fd, buf) !== buf.byteLength') == 2)
check('writeBytes 已有正式文件先挪 .bak 再改名', 'fileIo.renameSync(path, bak);' in wb and 'fileIo.renameSync(tmp, path);' in wb)
check('writeBytes 失败清理 tmp 并恢复旧版', 'removeQuiet(tmp);' in wb and 'fileIo.renameSync(bak, path);' in wb)
check('writeBytes 抛错不静默成功', 'throw new Error(`atomic_write_failed:' in wb)
al = block(atomic, 'static appendLine(', 'static encodeUtf8(')
check('appendLine 用 APPEND 写并有 fsync', 'fileIo.OpenMode.APPEND' in al and 'fileIo.fsyncSync(fp.fd)' in al)
check('appendLine 检查上一行末尾换行并自动补换行', 'lseek(rp.fd, st.size - 1' in al and "needLf ? '\\n' : ''" in al)
check('读取前 recover：主文件缺失从 .bak 恢复并清 .tmp', 'static recover(' in atomic and
      'fileIo.renameSync(bak, path);' in block(atomic, 'static recover(', 'static writeText('))
check('readText/readBytes 都先 recover', 'AtomicFile.recover(path);' in block(atomic, 'static readText(', 'static readBytes(') and
      'AtomicFile.recover(path);' in block(atomic, 'static readBytes(', 'static appendLine('))
check('writeText 复用 UTF-8 编码 + writeBytes', 'AtomicFile.writeBytes(path, AtomicFile.encodeUtf8(text));' in atomic)

# ---------- 2. SegmentSpool 录音片段暂存 ----------
check('SegmentSpool 导出确认门槛 16000（1 秒人声）', 'SPOOL_CONFIRM_SAMPLES = 16000' in spool)
check('SegmentSpool begin 创建 .recording（独立新文件名）', '.recording' in spool and
      "this.fp = fileIo.openSync(rec, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);" in spool)
check('writeFrame 累计人声并写 confirmed 标记', 'this.voicedSamples += frame.length;' in spool and
      'this.voicedSamples >= SPOOL_CONFIRM_SAMPLES' in spool and 'AtomicFile.writeText(this.confPath, info)' in spool)
check('写 confirmed 前先 flush+fsync 音频', 'this.flushBuffer(true);' in spool and
      spool.find('this.flushBuffer(true);') < spool.find('AtomicFile.writeText(this.confPath, info)'))
fin = block(spool, 'finish(): SpoolFileInfo | undefined', 'discard(): void')
check('finish 先 flush+fsync+close', 'this.flushBuffer(true);' in fin and 'this.closeQuiet();' in fin)
check('finish 先 .recording→.pcm 改名再删 confirmed（崩溃可回收）',
      fin.find('fileIo.moveFileSync(this.recPath, pcmPath, 1)') > 0 and
      fin.find('fileIo.unlinkSync(this.confPath)') > fin.find('fileIo.moveFileSync(this.recPath, pcmPath, 1)'))
check('写满整批仍按需同步，写不全不确认', 'if (this.bufSamples > 0)' in spool and
      'written !== chunk.byteLength' in spool and 'fileIo.fsyncSync(this.fp.fd);' in spool)
check('正常收尾不覆盖已存在的 PCM', 'unlinkSync(pcmPath)' not in fin)
check('discard 清 .recording/.confirmed', 'discard(): void' in spool and 'fileIo.unlinkSync(recPath)' in spool)
check('removePcm 供页面 ack 删 .pcm', 'static removePcm(dir: string, id: string): boolean' in spool)
check('abandon 模拟进程被杀：不 flush 不删文件只释放句柄', 'abandon(): void' in spool and
      block(spool, 'abandon(): void', 'discard(): void').count('closeQuiet') == 1 and
      'unlinkSync' not in block(spool, 'abandon(): void', 'discard(): void'))
check('flushBuffer 按 4096 样本批量写，崩溃最多丢约 0.25 秒', 'const FLUSH_SAMPLES = 4096;' in spool and
      'fileIo.writeSync(this.fp.fd, chunk);' in spool)

# ---------- 3. SegmentStore 原子 WAV/JSON 与启动恢复 ----------
check('wavBytes 单块拼 44 字节头 + PCM', 'function wavBytes(i16: Int16Array): ArrayBuffer' in seg and
      'u8.set(new Uint8Array(wavHeader(i16.length * 2)), 0);' in seg and 'u8.set(new Uint8Array(i16.buffer), 44);' in seg)
save = block(seg, 'static save(ctx: common.Context', '/** 任意路径落一段 WAV')
check('SegmentStore.save 用 AtomicFile.writeBytes 原子写 WAV，不再 TRUNC 正式文件',
      'AtomicFile.writeBytes(path, wavBytes(i16));' in save and 'OpenMode.TRUNC' not in save and 'OpenMode.CREATE' not in save)
saveat = block(seg, 'static saveAt(', 'static findSegment(')
check('saveAt 原子写并保留失败返回 0', 'AtomicFile.writeBytes(path, wavBytes(i16));' in saveat and 'return 0;' in saveat)
tw = block(seg, 'static writeTempWav(', 'static loadPending(')
check('writeTempWav 原子写临时 WAV', 'AtomicFile.writeBytes(path, wavBytes(i16));' in tw)
lp = block(seg, 'static loadPending(', 'static savePending(')
check('loadPending 用 AtomicFile.readText（可自动从 .bak 恢复）', 'AtomicFile.readText(path);' in lp and 'OpenMode.READ_ONLY' not in lp)
sp = block(seg, 'static savePending(', 'private static looksAssistant(')
check('savePending 原子写并返回 boolean（失败可供调用方决定不 ack）',
      'static savePending(ctx: common.Context, jobs: PendingJob[]): boolean' in sp and
      'AtomicFile.writeText(path, JSON.stringify(jobs));' in sp and 'return true;' in sp and 'return false;' in sp)
tomb = block(seg, 'static markPrivacyDeleted(', 'static appendTranscript(')
check('markPrivacyDeleted 原子写墓碑', 'AtomicFile.writeText(SegmentStore.tombPath(ctx), JSON.stringify(list));' in tomb and 'TRUNC' not in tomb)
at = block(seg, 'static appendTranscript(', '// #232/#235 性能')
check('appendTranscript 原子追加完整 JSON 行', 'AtomicFile.appendLine(path, JSON.stringify(row));' in at and 'OpenMode.APPEND' not in at)
lt = block(seg, 'static loadTranscripts(', '/** 原文文件被本类改写后丢掉缓存')
check('loadTranscripts 读前 recover 且单行 try/catch 跳过坏行', 'AtomicFile.recover(path);' in lt and
      'catch (eLine)' in lt and "log('transcript_bad_line'" in lt)
st = block(seg, 'static setText(', '/**\n   * 原文行手术')
check('setText 原子回写原文', 'AtomicFile.writeText(path, `${out.join(' in st and 'TRUNC' not in st)
sr = block(seg, 'static spliceRows(', 'static appendFailed(')
check('spliceRows 原子回写原文', 'AtomicFile.writeText(path, `${out.join(' in sr and 'TRUNC' not in sr)
af = block(seg, 'static appendFailed(', 'private static findSegmentPathNear')
check('appendFailed 原子追加失败记录', 'AtomicFile.appendLine(path, JSON.stringify(rec));' in af and 'OpenMode.APPEND' not in af)
job = block(seg, 'private static recoveryJob(', 'static recoverSpool(')
rec = block(seg, 'static recoverSpool(', 'static dayOf(')
check('扫描 .recording 时按 confirmed 样本数检查长度和 PCM16 对齐',
      'collectReadyPcm(dir)' in rec and "name.endsWith('.recording')" in recovery and
      'confirmation !== String(SPOOL_CONFIRM_SAMPLES)' in recovery and
      'bytes < SPOOL_CONFIRM_SAMPLES * SPOOL_BYTES_PER_SAMPLE' in recovery and
      'bytes % SPOOL_BYTES_PER_SAMPLE !== 0' in recovery)
check('只清理没有确认文件或备份的短噪声，读写异常保留录音',
      '!entries.has(marker) && !entries.has(`${marker}.bak`)' in recovery and
      '!entries.has(`${marker}.tmp`)' in recovery and
      recovery.count('fileIo.unlinkSync(recPath);') == 1 and
      recovery.index('fileIo.unlinkSync(recPath);') < recovery.index('AtomicFile.readText(confPath)'))
check('已确认录音不覆盖同名 PCM，移动成功后才清确认标记',
      'entries.has(pcmName)' in recovery and
      0 < recovery.find('fileIo.moveFileSync(recPath, `${dir}/${pcmName}`, 1);') < recovery.find('fileIo.unlinkSync(confPath);'))
check('recoverSpool 按开始时间排序，跳过无效时间', 'pcms.sort(' in rec and 'Number.isSafeInteger(startMs)' in rec)
check('恢复用 AudioPrep.normalize 后 SegmentStore.save 原子落 WAV',
      'AudioPrep.normalize(samples)' in job and 'SegmentStore.save(ctx, boosted, startMs, index, card)' in job)
check('队列加载异常阻止恢复和覆盖', 'SegmentStore.unreadablePending = path;' in lp and
      'if (!SegmentStore.pendingReadable(ctx))' in sp and 'if (!SegmentStore.pendingReadable(ctx))' in rec)
check('恢复和去重共用队列保存，失败撤回入队并保留 PCM',
      'findSegmentPathNear(ctx, startMs, 1500, card)' in job and 'path: existingPath' in job and
      'if (!queued.has(job.path))' in rec and rec.count('fileIo.unlinkSync(pcmPath);') == 1 and
      0 < rec.find('if (!SegmentStore.savePending(ctx, jobs))') < rec.find('jobs.pop();') <
      rec.find("log('spool_recover_pending_save_failed'") < rec.find('continue;', rec.find('jobs.pop();')) <
      rec.find('queued.add(job.path);') < rec.find('fileIo.unlinkSync(pcmPath);'))

# ---------- 4. AsrWorker 逐帧落盘 ----------
check('AsrWorker 引入 SegmentSpoolWriter', "from '../core/SegmentSpool'" in worker and 'new SegmentSpoolWriter()' in worker)
check('AudioMsg 支持 atMs，SegmentAudioMsg 带 spool', "from '../capture/AsrMessages'" in worker and
      'atMs?: number;' in block(messages, 'interface AudioMsg', '}') and
      'spool?: string;' in block(messages, 'interface SegmentAudioMsg', '}'))
upd = block(worker, 'function updateSpool(', 'function feed(')
check('updateSpool：det 首帧前带 1 秒 pre-roll 创建 .recording', 'frameStartAbs - PREROLL_SAMPLES' in upd and
      'historySlice(from, frameStartAbs)' in upd and "spool.begin(startMs, pre, activeInput?.kind ?? '')" in upd)
check('updateSpool：后续帧逐帧写 rawFrame + det', 'spool.writeFrame(rawFrame, det);' in upd)
feed = block(worker, 'function feed(', 'function onInit(')
check('feed 接收 atMs 并校准 chunk 终点', 'function feed(samples: Float32Array, atMs: number = 0, card?: LiveOrigin): void' in feed and
      'const chunkEndAbs: number = historyWrite;' in feed)
check('feed 在 vad.acceptWaveform/isDetected 之后、drainVad 之前写 spool',
      feed.find('vad.acceptWaveform(frame);') < feed.find('updateSpool(rawFrame, bufStartAbs + offset, det, chunkEndAbs, chunkAt);') < feed.find('drainVad();'))
dec = block(worker, 'function decodeSegment(', 'function drainVad(')
check('decodeSegment 过短/低频丢弃 spool', "if (endSec - startSec < 0.2) {\n    spool.discard();" in dec and
      'bandRatio < VAD_MIN_SPEECH_BAND' in dec and dec.count('spool.discard();') >= 2)
check('decodeSegment 正常断句先 spool.finish 再发 segaudio', 'const doneSpool: SpoolFileInfo | undefined = spool.finish();' in dec and
      dec.find('spool.finish()') < dec.find("msgType: 'segaudio'") and 'spool: spoolId,' in dec)
check('vadOnly 消息带 spool id 日志', 'spool=${spoolId}' in worker)
check('非 vadOnly 编码后清理 spool 副本', "SegmentSpoolWriter.removePcm(spool.getDir(), doneSpool.id);" in dec)
omsg = block(worker, "workerPort.onmessage =", 'workerPort.onerror')
check('worker 处理 spool_ack 删除 .pcm', "type === 'spool_ack'" in omsg and 'SegmentSpoolWriter.removePcm(spool.getDir(), sid);' in omsg)
check('worker stop：未断句但已确认的保留 .pcm，未确认丢弃', "log('spool_stop_kept'" in omsg and 'spool.isConfirmed()' in omsg and 'spool.discard();' in omsg)
check('worker shutdown 同样收口 spool', "type === 'shutdown'" in omsg and 'spool.finish();' in omsg)
check('worker onInit 初始化 spool 目录', 'spool.init(msg.context);' in worker)
check('feed 调用透传 atMs', 'feed(msg.samples, msg.atMs !== undefined ? msg.atMs : 0, msg.card);' in omsg)

# ---------- 5. Record 页面接线 ----------
check('PageSink.onPcm 透传 atMs', 'onPcm(samples: Float32Array, seq: number, atMs?: number, card?: LiveOrigin): void' in record and
      'this.host.handlePcm(samples, seq, atMs, card);' in record)
check('handlePcm 接收 atMs 并随 AudioMsg 发给 worker', 'handlePcm(samples: Float32Array, seq: number, atMs?: number, card?: LiveOrigin): void' in record and
      "const msg: AudioMsg = { msgType: 'audio', samples: samples, seq: seq, atMs: atMs, card: card };" in record)
check('Record 使用共享的 SegmentAudioMsg 与 spoolAck', "from '../capture/AsrMessages'" in record and
      'private onSegmentAudio(m: SegmentAudioMsg)' in record and
      'private spoolAck(ctx: common.UIAbilityContext, spoolId: string): void' in record and
      "msgType: 'spool_ack', spool: spoolId" in record)
osa = block(record, 'private onSegmentAudio(', '/** 内存泄漏回归')
check('quietDrop 早退也 ack 删 spool', osa.count('this.spoolAck(ctx, spoolId);') >= 3)
check('保存 WAV+pending 成功才 ack；savePending 失败保留 .pcm', 'const pendingSaved: boolean = SegmentStore.appendJob(ctx, job);' in osa and
      'if (pendingSaved) {' in osa and "log('seg_spool_keep'" in osa and
      osa.find('const pendingSaved: boolean') < osa.find('if (pendingSaved) {') <
      osa.find('this.spoolAck(ctx, spoolId);', osa.find('if (pendingSaved) {')))
check('保存段先 SegmentStore.save 再 savePending 再 ack',
      0 <= osa.find("SegmentStore.save(ctx, boosted, epoch, m.index, m.card?.kind ?? '')") < osa.find('const pendingSaved: boolean') <
      osa.find('if (pendingSaved) {') < osa.find('this.spoolAck(ctx, spoolId);', osa.find('if (pendingSaved) {')))
check('录音卡已处理范围必须在原声和入队确认后登记',
      0 <= osa.find('if (pendingSaved) {') < osa.find('savedLive(ctx, m.card, m.samples.length);') <
      osa.find('this.spoolAck(ctx, spoolId);', osa.find('if (pendingSaved) {')))
check('切换来源必须分段，崩溃恢复不得复用其他来源的 WAV',
      'differentInput(activeInput, card, historyWrite)' in feed and
      "if ((live ? live[1] : '') !== card) continue;" in seg)
# 导入、重试可以在 await 期间插入队首，磁盘重载后的对象引用也会变化。
queue = read(os.path.join(SRC, 'core', 'AsrQueue.ets'))
pump = block(record, 'private async pumpUploads(', 'private async writeSegmentResult(')
retry = block(queue, 'static retryFailed(', 'static title(')
check('环境声判定和转写完成只移除原任务，保留中途插入的录音',
      'item.id === job.id && item.path === job.path' in queue and 'this.pending.shift()' not in pump and
      'this.finishJob(ctx, checking, true)' in pump and 'this.finishJob(ctx, job, true)' in pump and
      0 < record.find('SegmentStore.commitJob(ctx, job, remove)') < record.find('AsrQueue.remove(this.pending, job)'))
check('失败记录写入成功才从待转写队列移除，重试时顺序相反',
      0 < pump.find('if (!SegmentStore.appendFailed(') < pump.find('this.finishJob(ctx, failed, true)') and
      0 < retry.find('if (!SegmentStore.savePending(') < retry.find('AsrQueue.clearFailed(ctx)'))
check('重试保留夜间标记和暂时无权读取的录音，处理异常后释放队列',
      'night: job.night' in af and 'night: r.night === true' in retry and 'unavailable.push(' in retry and
      0 < pump.find('finally {') < pump.find('this.uploading = false;'))
init_pos = record.find('this.reloadWindow(ctx);')
rec_init_pos = record.find('SegmentStore.recoverSpool(ctx);')
check('Record 初始化：先 recoverSpool 再 loadPending', rec_init_pos > 0 and init_pos > rec_init_pos)
start_block = block(record, 'async startRecording(userInitiated', 'private inAutoWindow')
check('startRecording 开录前补回收上一轮 stop 遗留 .pcm', 'SegmentStore.recoverSpool(ctx)' in start_block and
      start_block.find('recoverSpool(ctx)') < start_block.find('this.store.open(ctx'))
state_file = read(os.path.join(SRC, 'core', 'RecordingState.ets'))
check('录音状态共用原子读写，停录清理备份',
      'this.stateFile?.save(' in record and 'this.stateFile?.clear();' in record and
      'AtomicFile.writeText(this.path, JSON.stringify(state));' in state_file and
      'AtomicFile.readText(this.path);' in state_file and '`${this.path}.bak`' in state_file and
      'OpenMode.TRUNC' not in state_file)
check('heartbeats.jsonl 原子追加（补换行 + fsync）', 'AtomicFile.appendLine(path, row);' in record)
check('真机自检钩子 --ps spooltest：入口参数 → Runtime → Record 真 spool/恢复/清理',
      "Runtime.spoolTest = `${want.parameters?.['spooltest']}` === '1';" in read(os.path.join(SRC, 'entryability', 'EntryAbility.ets')) and
      'static spoolTest: boolean = false;' in read(os.path.join(SRC, 'core', 'Runtime.ets')) and
      'private runSpoolRecoverySelfTest(ctx: common.UIAbilityContext): void' in record and
      'confirmedBefore = w1.isConfirmed();' in record and 'w1.abandon();' in record and
      'recovered = SegmentStore.recoverSpool(ctx);' in record and 'spool_test_result.json' in record and
      'fileIo.unlinkSync(wavPath);' in record and 'jobs.splice(hitIdx, 1);' in record)

# ---------- 6. 睡眠 / 会话关键写入 ----------
check('SleepStore.save 原子写 meta.json（整夜 meta 不被截半）',
      "AtomicFile.writeText(p, JSON.stringify(s));" in sleep and
      'OpenMode.TRUNC' not in block(sleep, 'static save(ctx: common.Context, s: SleepSession)', '/** 报告摘要重算'))
check('SleepStore.load 读盘前 recover（.bak 恢复）', 'AtomicFile.recover(p);' in block(sleep, 'static load(ctx: common.Context, id: string)', 'static list(ctx'))
check('SleepDetectWorker.writeWav 先写 .part + fsync 再改名正式 wav', "const part: string = `${path}.part`;" in sdet and
      sdet.find('fileIo.fsyncSync(fp.fd)') > 0 and 'fileIo.renameSync(part, path);' in sdet and
      "log('sleep_wav_write_error'" in sdet)
check('SessionStore.appendSegment 原子追加 JSONL', 'AtomicFile.appendLine(path, line);' in sess)
check('SessionStore.close meta.json 原子写', 'AtomicFile.writeText(metaPath, meta);' in sess)
check('关键新路径无新增整文件 TRUNC 覆盖最终 WAV/JSON', 'OpenMode.TRUNC' not in save and 'OpenMode.TRUNC' not in sp)
# 原有 AudioFile/状态写入不再直接覆盖最终文件：检查核心函数段
for label, text_block in [('SegmentStore.save', save), ('SegmentStore.savePending', sp), ('SleepStore.save', block(sleep, 'static save(ctx: common.Context, s: SleepSession)', '/** 报告摘要重算'))]:
    check(label + ' 不再整文件 TRUNC', 'OpenMode.TRUNC' not in text_block)

# 其他每日依赖的核心 JSON 数据层同步原子化（原版这些都在 Room 事务里）
for fname in ['LocationStore.ets', 'Things.ets', 'MemoryStore.ets', 'Marks.ets']:
    t = read(os.path.join(SRC, 'core', fname))
    check(fname + ' 读写统一走 AtomicFile 且不再整文件 TRUNC', 'AtomicFile.writeText(' in t and
          'AtomicFile.readText(' in t and 'OpenMode.TRUNC' not in t)

# 汇总
print('\nRESULT: %d passed / %d failed' % (passed, failed))
raise SystemExit(0 if failed == 0 else 1)