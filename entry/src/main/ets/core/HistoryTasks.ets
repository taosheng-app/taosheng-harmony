import { fileIo } from '@kit.CoreFileKit';
import { taskpool } from '@kit.ArkTS';
import type { StoredItem, TodoState } from './MemoryStore';
import { planDuplicates, DuplicatePlan } from './TodoIndex';
import { fileVersion } from './Resume';
import { wavDuration } from './WavDuration';

interface Archive {
  items: StoredItem[];
}

// 工作线程只读已提交的文件，不参与 .tmp/.bak 恢复，也不写待办状态。
@Concurrent
function duplicateJob(root: string): string {
  const data = JSON.parse(fileIo.readTextSync(root + '/items.json')) as Object;
  const all = Array.isArray(data) ? data as StoredItem[] : (data as Archive).items;
  const state = JSON.parse(fileIo.readTextSync(root + '/todos_state.json')) as TodoState;
  if (!Array.isArray(all) || !state.seeded) throw new Error('todo_snapshot_unavailable');
  return JSON.stringify(planDuplicates(all, state));
}

export async function duplicates(root: string): Promise<DuplicatePlan> {
  const result = await taskpool.execute(new taskpool.Task(duplicateJob, root), taskpool.Priority.LOW);
  return JSON.parse(String(result)) as DuplicatePlan;
}

interface SpeechTotals {
  ms: number;
  complete: boolean;
  durations: Record<string, number>;
}

// 关闭后的片段不可变。每次只打开新增文件，移除已清理的片段。
@Concurrent
function speechJob(dir: string, previous: string): string {
  const known = JSON.parse(previous) as Record<string, number>;
  const durations: Record<string, number> = {};
  const names: string[] = fileIo.accessSync(dir) ? fileIo.listFileSync(dir) : [];
  let ms = 0;
  let complete = true;
  for (const name of names) {
    if (!name.endsWith('.wav')) continue;
    const duration = known[name] ?? wavDuration(dir + '/' + name);
    if (duration > 0) {
      durations[name] = duration;
      ms += duration;
    } else {
      complete = false;
    }
  }
  const totals: SpeechTotals = { ms: ms, durations: durations, complete: complete };
  return JSON.stringify(totals);
}

export class SpeechIndex {
  private dir: string = '';
  private version: string = '';
  private totals: SpeechTotals = { ms: 0, durations: {}, complete: false };

  async read(dir: string): Promise<number> {
    const version = fileVersion(dir);
    if (dir === this.dir && version && version === this.version) return this.totals.ms;
    const previous = dir === this.dir ? JSON.stringify(this.totals.durations) : '{}';
    const result = await taskpool.execute(new taskpool.Task(speechJob, dir, previous), taskpool.Priority.LOW);
    this.totals = JSON.parse(String(result)) as SpeechTotals;
    this.dir = dir;
    this.version = this.totals.complete ? version : '';
    return this.totals.ms;
  }
}
