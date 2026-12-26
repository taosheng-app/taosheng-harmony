import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AsrRouter, ASR_CUSTOM } from './AsrRouter';
import { AppFlags } from './Settings';
import { PendingJob, SegmentStore } from './SegmentStore';

function extensionOf(uri: string): string {
  const lower: string = uri.toLowerCase();
  if (lower.endsWith('.m4a')) {
    return 'm4a';
  }
  if (lower.endsWith('.mp3')) {
    return 'mp3';
  }
  if (lower.endsWith('.ogg')) {
    return 'ogg';
  }
  return 'wav';
}

/** 只读系统选择器提供的原文件。复制成功且队列已保存，才向页面报告导入完成。 */
export async function enqueueImportedAudio(ctx: common.Context, uri: string): Promise<void> {
  const ext: string = extensionOf(uri);
  if (ext !== 'wav' &&
    (AsrRouter.current() !== ASR_CUSTOM || (AppFlags.asrApi === 'qwen' && ext === 'mp3'))) {
    throw new Error('导入 MP3/M4A/OGG 需要先切到自建服务（阿里百炼支持 m4a/ogg/wav，不支持 mp3）');
  }
  const dir: string = `${ctx.filesDir}/imports`;
  const now: number = Date.now();
  const dest: string = `${dir}/import_${now}.${ext}`;
  let source: fileIo.File;
  try {
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir);
    }
    if (fileIo.accessSync(dest)) {
      throw new Error('import_path_in_use');
    }
    source = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  } catch (e) {
    throw new Error('无法打开所选录音或导入目录，请重新选择文件');
  }
  try {
    try {
      await fileIo.copyFile(source.fd, dest);
    } finally {
      fileIo.closeSync(source);
    }
  } catch (e) {
    discardCopy(dest);
    throw new Error('复制录音失败，请检查存储空间和文件访问权限');
  }
  const job: PendingJob = {
    id: `imp_${now}`, path: dest, day: SegmentStore.dayOf(now), startMs: now,
    attempts: 0, spkName: '', spkScore: 0, overlap: false, peakDb: 0,
  };
  // 复制期间录音仍可能新增片段，在最后一步读取并同步更新队列。
  const pending: PendingJob[] = SegmentStore.loadPending(ctx);
  if (!SegmentStore.savePending(ctx, [job].concat(pending))) {
    discardCopy(dest);
    throw new Error('未能保存转写队列，原文件已保留，请稍后重试');
  }
}

function discardCopy(dest: string): void {
  try {
    if (fileIo.accessSync(dest)) {
      fileIo.unlinkSync(dest);
    }
  } catch (e) {
    throw new Error('导入未完成，应用内的副本清理失败，原文件仍保留');
  }
}
