/** 文件导入、系统分享和文件夹发现共用的时间、类型、校验规则。 */
export const IMPORT_EXTENSIONS: string[] = ['wav', 'm4a', 'mp3', 'ogg', 'aac', 'flac', 'amr', 'opus', 'mp4'];
export const IMPORT_KINDS: string[] = ['normal', 'meeting', 'training', 'call'];
export const HISTORY_MODES: string[] = ['new', 'week', 'month', 'list'];
export const STABLE_FOR_MS: number = 120000;
export const SCAN_INTERVAL_MS: number = 900000;

export interface ImportTime {
  startMs: number;
  origin: string;
}

export interface StartChoice {
  id: string;
  startMs: number;
  durationMs: number;
}

export interface ImportEntry extends StartChoice {
  title: string;
  fingerprint: string;
  androidFingerprint?: string;
  fromAndroid?: boolean;
  // 历史失败仅用于还原来源状态，不会在新设备重新执行。
  sourceFailed?: boolean;
  sourceRevision?: number;
  sourceByChannel?: boolean;
  kind: string;
  source: string;
  state: string;
  received: number;
  timeOrigin: string;
  error: string;
  folderId: string;
  parts: number;
  days: string[];
  organize: boolean;
  groupId?: string;
  notesError?: string;
  summarizedAt?: number;
}

export function displayName(uri: string): string {
  const path: string = uri.split('?')[0].split('#')[0];
  const name: string = path.substring(path.lastIndexOf('/') + 1);
  let decoded: string = name;
  try {
    decoded = decodeURIComponent(name);
  } catch (_) {
    // 原样保留只供显示，文件操作始终用选择器 URI。
  }
  return decoded.replace(/[\x00-\x1f\u007f\/\\\u202a-\u202e\u2066-\u2069]/g, '').slice(-240);
}

export function audioName(name: string): boolean {
  const dot = name.lastIndexOf('.');
  return dot > 0 && IMPORT_EXTENSIONS.includes(name.substring(dot + 1).toLowerCase());
}

export function suggestKind(title: string): string {
  if (/(通话|通話|電話|电话|來電|来电|call[\s_-]*(record|log)|录音_?1\d{10}|^1\d{10}[_-])/i.test(title)) {
    return 'call';
  }
  if (/(会议|會議|例会|例會|meeting|conference)/i.test(title)) {
    return 'meeting';
  }
  if (/(培训|培訓|讲座|講座|课程|課程|lecture|training)/i.test(title)) {
    return 'training';
  }
  return 'normal';
}

export function fileStart(title: string): number {
  const m = /(?:^|[^\d])((?:19|20)\d{2})[-_.年]?(\d\d)[-_.月]?(\d\d)[日 _T.-]*(\d\d)[-_.:时時]?(\d\d)[-_.:分]?(\d\d)(?:[^\d]|$)/.exec(title);
  if (!m) {
    return 0;
  }
  const year = Number(m[1]);
  const month = Number(m[2]) - 1;
  const date = Number(m[3]);
  const h = Number(m[4]);
  const min = Number(m[5]);
  const sec = Number(m[6]);
  const d = new Date(year, month, date, h, min, sec);
  if (d.getFullYear() !== year || d.getMonth() !== month || d.getDate() !== date ||
    d.getHours() !== h || d.getMinutes() !== min || d.getSeconds() !== sec) {
    return 0;
  }
  return d.getTime();
}

function valid(ms: number, received: number): boolean {
  return Number.isFinite(ms) && ms > 0 && ms <= received + 60000;
}

export function importTime(title: string, creation: string, modified: number, duration: number,
  received: number): ImportTime {
  // OH_MD_KEY_CREATION_TIME 可能返回 2026-12-27T01:02:03:123456Z。
  const utc = creation.trim().replace(/:(\d{3})\d{0,6}Z$/, '.$1Z');
  const meta: number = Date.parse(utc);
  const named = fileStart(title);
  if (valid(named, received) && (suggestKind(title) === 'call' || !valid(meta, received))) {
    return { startMs: named, origin: 'filename' };
  }
  if (valid(meta, received)) {
    return { startMs: meta, origin: 'metadata' };
  }
  if (valid(modified, received) && modified > duration) {
    return { startMs: modified - duration, origin: 'modified' };
  }
  return { startMs: Math.max(1, received - duration), origin: 'received' };
}

export function historyAccepts(history: string, added: number, start: number, existing: boolean): boolean {
  if (!existing) {
    return true;
  }
  if (history === 'week' || history === 'month') {
    return start >= added - (history === 'week' ? 7 : 30) * 86400000;
  }
  return false;
}

export function validateId(id: string): void {
  if (!/^\d{13,15}$/.test(id)) {
    throw new Error('invalid_import_id');
  }
}

export function ownsSegment(segmentId: string, importId: string): boolean {
  return segmentId.split('#')[0].endsWith('_' + importId);
}

export function clipTimes(startMs: number, sizes: number[]): number[] {
  let frames: number = 0;
  const out: number[] = [];
  for (const size of sizes) {
    if (!Number.isInteger(size) || size <= 44 || size > 44 + 25 * 32000 || size % 2 !== 0) {
      throw new Error('invalid_import_clip');
    }
    const at = startMs + Math.round(frames / 16);
    if (!Number.isSafeInteger(at) || at <= 0 || (out.length > 0 && out[out.length - 1] >= at)) {
      throw new Error('invalid_import_time');
    }
    out.push(at);
    frames += (size - 44) / 2;
  }
  return out;
}

/** 同一批中首尾相接的文件可共用一份纪要。音频、转写和去重记录始终保留各自来源。 */
export function nearbyGroups(rows: StartChoice[], join: boolean): string[][] {
  const groups: string[][] = [];
  let until = 0;
  for (const row of rows.slice().sort((a: StartChoice, b: StartChoice): number => a.startMs - b.startMs)) {
    if (groups.length === 0 || !join || row.startMs - until > 300000) {
      groups.push([row.id]);
    } else {
      groups[groups.length - 1].push(row.id);
    }
    until = Math.max(until, row.startMs + row.durationMs);
  }
  return groups;
}
