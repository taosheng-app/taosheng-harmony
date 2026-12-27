import { historyAccepts, STABLE_FOR_MS, suggestKind } from './ImportRules';

export interface FolderAudio {
  name: string;
  size: number;
  modified: number;
  startMs: number;
  durationMs: number;
  firstSeen: number;
  existing: boolean;
  state: string;
  linkedId: string;
}

export interface WatchedFolder {
  uri: string;
  id: string;
  name: string;
  added: number;
  lastScan: number;
  enabled: boolean;
  accessible: boolean;
  error: string;
  history: string;
  kind: string;
  source: string;
  organize: boolean;
  files: FolderAudio[];
}

export interface FolderCount {
  total: number;
  seconds: number;
  calls: number;
  waiting: number;
  imported: number;
  listed: number;
  failed: number;
}

export function countFolder(files: FolderAudio[], added: number, period: string = 'list'): FolderCount {
  const out: FolderCount = { total: 0, seconds: 0, calls: 0, waiting: 0, imported: 0, listed: 0, failed: 0 };
  for (const item of files) {
    if (period !== 'list' && !historyAccepts(period, added, item.startMs, true)) {
      continue;
    }
    out.total++;
    out.seconds += item.durationMs / 1000;
    if (suggestKind(item.name) === 'call') {
      out.calls++;
    }
    if (item.state === 'waiting') {
      out.waiting++;
    } else if (item.state === 'linked') {
      out.imported++;
    } else if (item.state === 'listed') {
      out.listed++;
    } else if (item.state === 'failed') {
      out.failed++;
    }
  }
  return out;
}

export function stable(item: FolderAudio, now: number): boolean {
  const time = item.modified > 0 && item.modified <= now ? item.modified : item.firstSeen;
  return item.size > 0 && now - time >= STABLE_FOR_MS;
}

/** 修改历史范围时只补录，不撤销已经确认的导入。 */
export function expandHistory(folder: WatchedFolder, history: string): void {
  folder.history = history;
  for (const item of folder.files) {
    if (item.state === 'hidden' || item.state === 'listed') {
      if (historyAccepts(history, folder.added, item.startMs, item.existing)) {
        item.state = 'waiting';
      } else if (history !== 'new') {
        item.state = 'listed';
      }
    }
  }
}

export function refreshedAudio(item: FolderAudio, previous: FolderAudio | undefined, added: number,
  history: string, now: number, preview: boolean): FolderAudio {
  if (previous && previous.size === item.size && previous.modified === item.modified) {
    return previous;
  }
  // 刚建立的基线和此前已写完、后来只改了文件名的旧录音不能被误判为新录音。
  const wasOld: boolean = preview || (item.modified > 0 && item.modified < added && !previous);
  item.existing = wasOld;
  item.firstSeen = now;
  item.state = historyAccepts(history, added, item.startMs, wasOld) ? 'waiting' :
    (history === 'new' ? 'hidden' : 'listed');
  item.linkedId = '';
  return item;
}

export function newestFirst(a: FolderAudio, b: FolderAudio): number {
  return (b.startMs - a.startMs) || a.name.localeCompare(b.name);
}
