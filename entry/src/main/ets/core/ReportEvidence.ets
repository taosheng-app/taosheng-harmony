import { taskpool } from '@kit.ArkTS';
import { sampleEvidence } from './ReportSamples';

@Concurrent
function evidenceJob(root: string, now: number, expected: boolean): string {
  return sampleEvidence(root, now, expected);
}

// 排队也计入等待上限。超时返回已有信息，晚到的结果不能改变用户预览过的附件。
export async function evidence(root: string, now: number, expected: boolean): Promise<string> {
  const fallback = '最近日志采样未完成，已保留基础诊断';
  let timer = -1;
  try {
    const timeout = new Promise<string>((resolve) => {
      timer = setTimeout(() => resolve(fallback), 1800);
    });
    const task = new taskpool.Task(evidenceJob, root, now, expected);
    const cfg: taskpool.Configs = { priority: taskpool.Priority.MEDIUM, timeout: 2500 };
    const result = taskpool.execute(task, cfg).then((data: Object): string => String(data));
    return await Promise.race([timeout, result]);
  } catch (_) {
    return fallback;
  } finally {
    if (timer >= 0) clearTimeout(timer);
  }
}
