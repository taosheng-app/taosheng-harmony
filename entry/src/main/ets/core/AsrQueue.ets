/**
 * #247 转写队列状态与失败重试（对齐原版 TranscriptScreen QueueCard）：
 *  - Record 仅持有待转写窗口，持久队列由 SegmentStore 管理；
 *  - failed 队列在 files/asr_failed.jsonl（#247 起 appendFailed 写全量任务字段，旧行缺 path 忽略）；
 *  - 状态标题/详情按原版顺序：未就绪 → 正在转写 → 有 N 段没转成功 → 还有 N 段等着转 → 都转完了。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { JOB_PAGE } from './PendingDatabase';
import { AtomicFile } from './AtomicFile';
import { FailedRecord, PendingJob, SegmentStore } from './SegmentStore';

export interface QueueState {
  pending: number;
  failed: number;
  running: boolean;
  status: string;
  lastErr: string;
  runDone: number;
  runTotal: number;
}

function clock(ms: number): string {
  const d: Date = new Date(ms);
  const h: number = d.getHours();
  const mi: number = d.getMinutes();
  return `${h < 10 ? '0' : ''}${h}:${mi < 10 ? '0' : ''}${mi}`;
}

export class AsrQueue {
  private static path(ctx: common.Context): string {
    return `${ctx.filesDir}/asr_failed.jsonl`;
  }

  // 导入和重试会把录音插在队首，磁盘重载还会创建新对象。异步返回后按原任务定位。
  static indexOf(pending: PendingJob[], job: PendingJob): number {
    return pending.findIndex((item: PendingJob): boolean => item.id === job.id && item.path === job.path);
  }

  /** 已失效的单次云来源不能堵住其它可用来源，更不能自动改投另一家服务。 */
  static selectReady(pending: PendingJob[], current: string, ready: (source: string) => boolean,
    importsOnly: boolean = false, eligible?: (source: string, job: PendingJob) => boolean): boolean {
    const checked = new Set<string>();
    for (let i = 0; i < pending.length; i++) {
      const job = pending[i];
      if (importsOnly && !job.importId) {
        continue;
      }
      const source = job.source ?? (job.importId ? '' : current);
      if (!source || checked.has(source) || (eligible && !eligible(source, job))) {
        continue;
      }
      checked.add(source);
      if (ready(source)) {
        if (i > 0) {
          pending.splice(i, 1);
          pending.unshift(job);
        }
        return true;
      }
    }
    return false;
  }

  // 网络或来源门控可能挡住整页。跨页只取一个可运行任务，不对尚未消费的页做持久重排。
  static selectWindow(ctx: common.Context, pending: PendingJob[], total: number, current: string,
    ready: (source: string) => boolean, importsOnly: boolean = false,
    eligible?: (source: string, job: PendingJob) => boolean): boolean {
    if (AsrQueue.selectReady(pending, current, ready, importsOnly, eligible)) return true;
    if (!SegmentStore.database || total <= pending.length) return false;
    // 当前窗口可能已移除若干已完成项，或前一次跨页提升过单个任务。
    let offset = 0;
    while (offset < total) {
      const page = SegmentStore.database.page(ctx, offset);
      if (!page.length) break;
      offset += page.length;
      if (AsrQueue.selectReady(page, current, ready, importsOnly, eligible)) {
        if (pending.length >= JOB_PAGE) pending.pop();
        pending.unshift(page[0]);
        return true;
      }
    }
    return false;
  }

  static remove(pending: PendingJob[], job: PendingJob): void {
    const index: number = AsrQueue.indexOf(pending, job);
    if (index >= 0) {
      pending.splice(index, 1);
    }
  }

  static readFailed(ctx: common.Context): FailedRecord[] {
    const rows: FailedRecord[] = [];
    const lines: string[] = AtomicFile.readText(AsrQueue.path(ctx)).split('\n');
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].trim() === '') {
        continue;
      }
      try {
        const row: FailedRecord = JSON.parse(lines[i]) as FailedRecord;
        // 旧版失败行没有音频路径，无法重试。单条损坏不能遮掉之后的有效行。
        if (row !== null && typeof row.id === 'string' && typeof row.path === 'string' && row.path !== '') {
          rows.push(row);
        }
      } catch (e) {
        continue;
      }
    }
    return rows;
  }

  private static failedAt: number = -1;
  private static failedSize: number = 0;

  static countFailed(ctx: common.Context): number {
    try {
      if (AsrQueue.failedAt !== SegmentStore.failedRevision) {
        AsrQueue.failedSize = AsrQueue.readFailed(ctx).length;
        AsrQueue.failedAt = SegmentStore.failedRevision;
      }
      return AsrQueue.failedSize;
    } catch (e) {
      return 0;
    }
  }

  static clearFailed(ctx: common.Context): boolean {
    try {
      const path: string = AsrQueue.path(ctx);
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
        SegmentStore.failedRevision++;
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 先保存待转写队列，再清理失败记录。两步之间中断后再次点击重试也只入队一次。 */
  static retryFailed(ctx: common.Context, pending: PendingJob[], importId: string = ''): PendingJob[] {
    const rows: FailedRecord[] = AsrQueue.readFailed(ctx);
    const jobs: PendingJob[] = [];
    const unavailable: string[] = [];
    const known: Set<string> = new Set<string>(pending.map((job: PendingJob): string => job.path));
    for (let i = 0; i < rows.length; i++) {
      const r: FailedRecord = rows[i];
      if (importId && r.importId !== importId) {
        unavailable.push(JSON.stringify(r));
        continue;
      }
      const p: string = r.path;
      if (known.has(p)) {
        continue;
      }
      let accessible: boolean = false;
      try {
        accessible = fileIo.accessSync(p);
      } catch (e) {
        // 暂时无权读取这段录音，保留失败记录供稍后重试。
      }
      if (!accessible) {
        unavailable.push(JSON.stringify(r));
        continue;
      }
      known.add(p);
      jobs.push({
        id: r.id,
        path: p,
        day: r.day !== undefined && r.day !== '' ? r.day : SegmentStore.dayOf(r.at),
        startMs: r.startMs !== undefined ? r.startMs : r.at,
        attempts: 0,
        spkName: r.spkName !== undefined ? r.spkName : '',
        spkScore: r.spkScore !== undefined ? r.spkScore : 0,
        overlap: r.overlap === true,
        peakDb: r.peakDb !== undefined ? r.peakDb : 0,
        night: r.night === true,
        source: r.source, importId: r.importId, importKind: r.importKind, cardKind: r.cardKind,
      });
    }
    if (unavailable.length === rows.length) {
      throw new Error('no_retryable_jobs');
    }
    const merged: PendingJob[] = jobs.concat(pending);
    if (!SegmentStore.savePending(ctx, merged)) {
      throw new Error('pending_save_failed');
    }
    // 不可访问的文件仍在失败列表。若清理失败，以已经保存的待转写队列为准。
    if (unavailable.length === 0) {
      AsrQueue.clearFailed(ctx);
    } else {
      try {
        AtomicFile.writeText(AsrQueue.path(ctx), unavailable.join('\n') + '\n');
        SegmentStore.failedRevision++;
      } catch (e) {
        return merged;
      }
    }
    return merged;
  }

  /** 原版 QueueCard 标题：未就绪 / 正在转写… / 有 N 段没转成功 / 还有 N 段等着转 / 都转完了。 */
  static title(q: QueueState): string {
    if (q.running) {
      return '正在转写…';
    }
    if (q.failed > 0) {
      return `有 ${q.failed} 段没转成功`;
    }
    if (q.pending > 0) {
      return `还有 ${q.pending} 段等着转`;
    }
    return '都转完了';
  }

  /** 原版 QueueCard 详情：未就绪 → 正在转写 → lastError → 上次 HH:mm / 约 N 分钟后下一轮 / 录完就转。 */
  static detail(q: QueueState, hasKey: boolean, realtime: boolean, intervalMin: number,
    nextFlushAt: number, lastDoneAt: number, now: number): string {
    if (!hasKey) {
      return '请配置云端服务，或下载本地模型后开始转写';
    }
    if (q.running) {
      return '逐段识别中，可以离开这个页面';
    }
    if (q.lastErr !== '') {
      return q.lastErr;
    }
    if (q.pending > 0 && q.status) return q.status;
    const parts: string[] = [];
    if (realtime) {
      parts.push('录完就转');
    }
    if (lastDoneAt > 0) {
      parts.push(`上次 ${clock(lastDoneAt)}`);
    }
    if (!realtime) {
      const left: number = Math.max(0, nextFlushAt - now);
      if (nextFlushAt <= 0 || left <= 60000) {
        parts.push('马上进行下一轮');
      } else {
        parts.push(`约 ${Math.ceil(left / 60000)} 分钟后下一轮`);
      }
    }
    return parts.length > 0 ? parts.join(' · ') : '还没有转写过';
  }

  /** 原版 runLabel：运行中带进度，否则「现在转写」。 */
  static runLabel(q: QueueState): string {
    if (q.running) {
      return q.runTotal > 0 ? `转写中 ${Math.min(q.runDone, q.runTotal)}/${q.runTotal}` : '转写中…';
    }
    return '现在转写';
  }
}
