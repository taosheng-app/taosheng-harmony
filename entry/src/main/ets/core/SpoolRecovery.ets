import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtomicFile } from './AtomicFile';
import { SPOOL_BYTES_PER_SAMPLE, SPOOL_CONFIRM_SAMPLES } from './SegmentSpool';

function log(key: string, value: string): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', key, value);
}

/** 只在写入停止后调用。按同一个目录快照区分未确认噪声、已经就绪和应留待重试的片段。 */
export function collectReadyPcm(dir: string): string[] {
  let names: string[];
  try {
    if (!fileIo.accessSync(dir)) {
      return [];
    }
    names = fileIo.listFileSync(dir);
  } catch (e) {
    log('spool_list_error', 'retry');
    return [];
  }
  const entries: Set<string> = new Set<string>(names);
  const pcms: string[] = [];
  for (let i = 0; i < names.length; i++) {
    const name: string = names[i];
    if (name.endsWith('.pcm')) {
      const recording: string = name.substring(0, name.length - 4) + '.recording';
      if (!entries.has(recording)) {
        pcms.push(name);
      }
      continue;
    }
    if (!name.endsWith('.recording')) {
      continue;
    }
    const base: string = name.substring(0, name.length - '.recording'.length);
    const recPath: string = `${dir}/${name}`;
    const marker: string = `${name}.confirmed`;
    const confPath: string = `${dir}/${marker}`;
    const pcmName: string = `${base}.pcm`;
    // 两个文件都可能有用。冲突时本轮不处理其中任何一份。
    if (entries.has(pcmName)) {
      log('spool_recover_conflict', base);
      continue;
    }
    try {
      if (!entries.has(marker) && !entries.has(`${marker}.bak`)) {
        if (!entries.has(`${marker}.tmp`)) {
          fileIo.unlinkSync(recPath);
          log('spool_drop_unconfirmed', base);
        }
        continue;
      }
      const confirmation: string = AtomicFile.readText(confPath).trim();
      if (confirmation !== String(SPOOL_CONFIRM_SAMPLES)) {
        log('spool_recover_invalid_marker', base);
        continue;
      }
      const bytes: number = fileIo.statSync(recPath).size;
      if (bytes < SPOOL_CONFIRM_SAMPLES * SPOOL_BYTES_PER_SAMPLE || bytes % SPOOL_BYTES_PER_SAMPLE !== 0) {
        log('spool_recover_incomplete', base);
        continue;
      }
      // 模式 1 在目标已存在时抛错，不能先删除上一份暂存。
      fileIo.moveFileSync(recPath, `${dir}/${pcmName}`, 1);
      pcms.push(pcmName);
      log('spool_recover_pcm', `${base}:${bytes}`);
    } catch (e) {
      log('spool_recover_promote_error', base);
      continue;
    }
    try {
      fileIo.unlinkSync(confPath);
    } catch (e) {
      log('spool_cleanup_error', base);
    }
  }
  return pcms;
}
