import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 只保留本进程最近几次的分段用时，不记录文件名或用户内容。 */
export class Resume {
  private static recent: string[] = [];
  private static epoch: number = 0;
  private static backgroundAt: number = 0;

  static mark(stage: string, ms: number): void {
    const line = stage + '=' + Math.max(0, ms) + 'ms';
    Resume.recent.push(new Date().toISOString().slice(11, 23) + ' ' + line);
    if (Resume.recent.length > 36) Resume.recent.shift();
    hilog.info(0x0001, 'TAOSHENG', 'resume %{public}s', line);
  }

  static report(): string {
    return Resume.recent.join('\n');
  }

  static start(): void {
    const epoch = ++Resume.epoch;
    const start = Date.now();
    if (Resume.backgroundAt > 0) Resume.mark('后台停留', start - Resume.backgroundAt);
    Resume.backgroundAt = 0;
    let last = -1;
    let worst = 0;
    const probe = (): void => {
      if (epoch !== Resume.epoch) return;
      const now = Date.now();
      if (last < 0) Resume.mark('首次调度', now - start);
      else {
        const lag = now - last - 100;
        if (lag >= 250 && lag > worst) Resume.mark('主线程延迟', lag);
        worst = Math.max(worst, lag);
      }
      last = now;
      if (now >= start && now - start < 12000) setTimeout(probe, 100);
      else if (worst < 250) Resume.mark('主线程最大延迟', worst);
    };
    setTimeout(probe, 0);
  }

  static stop(): void {
    Resume.backgroundAt = Date.now();
    Resume.epoch++;
  }
}

/** 文件被原子替换、原地追加、删除或跨日时失效。拿不到版本就不复用。 */
export function fileVersion(path: string): string {
  try {
    const s = fileIo.statSync(path);
    return s.ino + ':' + (s.mtimeNs ?? s.mtime) + ':' + s.size;
  } catch (e) {
    if ((e as BusinessError).code === 13900002) return '-';
    return '';
  }
}

export function homeVersion(root: string, day: string, next: string, today: string): string {
  const files = ['items.json', 'todos_state.json', 'things.json', 'things_state.json', 'stars.json', 'topics.json',
    'env-sound.json', 'env_sounds.jsonl', 'transcripts/' + day + '.jsonl', 'digest/' + day + '.json',
    'digest/' + next + '.json'];
  if (today !== day) files.push('transcripts/' + today + '.jsonl', 'digest/' + today + '.json');
  let key = day + '/' + today;
  for (const file of files) {
    const version = fileVersion(root + '/' + file);
    if (!version) return '';
    key += '|' + version;
  }
  return key;
}
