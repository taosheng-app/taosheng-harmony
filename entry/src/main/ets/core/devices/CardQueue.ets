import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from '../AtomicFile';
import { PendingJob, SegmentStore, TranscriptRow } from '../SegmentStore';
import { Runtime } from '../Runtime';
import { readCardState, cardDirectory } from './RecorderBook';
import { SONI, TAG, BEAN } from './Discovery';

export interface CardPart {
  at: number;
  size: number;
  suffix: string;
}

export interface CardCommit {
  file: string;
  kind: string;
  source: string;
  parts: CardPart[];
  bytes: number;
  start: number;
  finished: number;
}

export interface CardReceipt {
  bytes: number;
  start: number;
  parts: number;
  finished: number;
}

function validFile(key: string): boolean {
  return /^[0-9a-f]{64}$/.test(key);
}

export function receipt(ctx: common.Context, key: string): CardReceipt | undefined {
  if (!validFile(key)) throw new Error('card_store');
  const text = readCardState(cardDirectory(ctx) + '/' + key + '.done');
  if (!text) return undefined;
  const r = JSON.parse(text) as CardReceipt;
  if (!Number.isSafeInteger(r.bytes) || r.bytes < 1 || !Number.isSafeInteger(r.finished) || r.finished <= 0 ||
    !Number.isSafeInteger(r.start) || r.start <= 0 || !Number.isSafeInteger(r.parts) || r.parts < 0) {
    throw new Error('card_store');
  }
  return r;
}

function planJobs(ctx: common.Context, plan: CardCommit): PendingJob[] {
  if (!plan || !Array.isArray(plan.parts) || !validFile(plan.file) || ![SONI, TAG, BEAN].includes(plan.kind) ||
    !Number.isSafeInteger(plan.finished) || plan.finished <= 0 || !Number.isSafeInteger(plan.bytes) ||
    plan.bytes < 1 || !Number.isSafeInteger(plan.start) || plan.start <= 0 || typeof plan.source !== 'string') {
    throw new Error('card_store');
  }
  const jobs: PendingJob[] = [];
  const seen = new Set<string>();
  for (const part of plan.parts) {
    if (!Number.isSafeInteger(part.at) || part.at <= 0 || part.at > 9999999999999 ||
      !Number.isSafeInteger(part.size) || part.size < 46 || part.size > 850000 || !/^\d{15}$/.test(part.suffix)) {
      throw new Error('card_store');
    }
    const day = SegmentStore.dayOf(part.at);
    const id = `${day}_${part.at}_${part.suffix}`;
    if (seen.has(id)) throw new Error('card_store');
    seen.add(id);
    const dir = ctx.filesDir + '/segments/' + day;
    const name = 'card-' + plan.file.slice(0, 16) + '-' + SegmentStore.fileClock(part.at);
    jobs.push({ path: `${dir}/${name}_${part.at}_${part.suffix}.wav`, id: id, day: day,
      startMs: part.at, cardKind: plan.kind, source: plan.source, attempts: 0, spkName: '', spkScore: 0 });
  }
  return jobs;
}

export function publishCard(ctx: common.Context, plan: CardCommit): void {
  const root = cardDirectory(ctx);
  if (readCardState(root + '/publishing.json')) throw new Error('card_busy');
  if (receipt(ctx, plan.file)) throw new Error('card_duplicate');
  const jobs = planJobs(ctx, plan);
  for (const job of jobs) {
    if (fileIo.accessSync(job.path)) throw new Error('card_store');
  }
  AtomicFile.writeText(root + '/publishing.json', JSON.stringify(plan));
  try {
    recoverCard(ctx);
  } finally {
    // 持久队列可能已保存，而收据还在等待重试。及时替换录音页持有的旧快照。
    reloadCardQueue();
  }
}

export function reloadCardQueue(): void {
  try { Runtime.asrHook?.('import'); } catch (_) { /* 冷启动会重新载入已发布的任务。 */ }
}

/** 主线程的短事务。从头到尾不 await，队列写入后才发布收据。冷启动在转写队列恢复前续做。 */
export function recoverCard(ctx: common.Context): boolean {
  const root = cardDirectory(ctx);
  const manifest = root + '/publishing.json';
  const text = readCardState(manifest);
  if (!text) return false;
  const plan = JSON.parse(text) as CardCommit;
  const jobs = planJobs(ctx, plan);
  if (!receipt(ctx, plan.file)) {
    const pending = SegmentStore.loadPending(ctx);
    if (!SegmentStore.pendingReadable(ctx)) throw new Error('card_queue');
    const present = new Set<string>(pending.map((job: PendingJob): string => job.path));
    const deleted = new Set<string>(SegmentStore.loadTombstones(ctx, true));
    const processed = new Map<string, Set<string>>();
    for (let i = 0; i < jobs.length; i++) {
      const job = jobs[i];
      if (deleted.has(job.id)) continue;
      const source = `${root}/work/part-${i}.wav`;
      const dir = ctx.filesDir + '/segments/' + job.day;
      if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
      if (!fileIo.accessSync(source) && !present.has(job.path)) {
        // 冷启动前队列可能已被消费，不能因为上次没来得及落收据再次转写。
        let done = processed.get(job.day);
        if (!done) {
          const rows = SegmentStore.loadTranscripts(ctx, job.day, true);
          done = new Set<string>(rows.map((r: TranscriptRow) => r.id.split('#')[0]));
          processed.set(job.day, done);
        }
        if (done.has(job.id)) continue;
      }
      if (fileIo.accessSync(source)) {
        if (fileIo.accessSync(job.path) || fileIo.statSync(source).size !== plan.parts[i].size) throw new Error('card_store');
        fileIo.renameSync(source, job.path);
      }
      if (!fileIo.accessSync(job.path) || fileIo.statSync(job.path).size !== plan.parts[i].size) throw new Error('card_store');
      if (!present.has(job.path)) pending.push(job);
    }
    if (!SegmentStore.savePending(ctx, pending)) throw new Error('card_queue');
    const saved: CardReceipt = { bytes: plan.bytes, start: plan.start, parts: jobs.length, finished: plan.finished };
    AtomicFile.writeText(root + '/' + plan.file + '.done', JSON.stringify(saved));
  }
  fileIo.unlinkSync(manifest);
  return true;
}
