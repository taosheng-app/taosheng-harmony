import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

interface Sample {
  at: number;
  ms?: number;
  ok?: boolean;
  failKind?: string;
  source?: string;
  seq?: number;
  running?: boolean;
  overrun?: number;
  watchdog?: number;
  bg?: boolean;
  soc?: number;
}

// 只取最近的完整行，不枚举历史录音、转写和睡眠目录。
function recentRows(path: string, limit: number): Sample[] {
  const rows: Sample[] = [];
  if (!fileIo.accessSync(path)) return rows;
  const size = fileIo.statSync(path).size;
  if (!size) return rows;
  const start = Math.max(0, size - limit);
  const buf = new ArrayBuffer(size - start);
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  let n = 0;
  try {
    if (start && fileIo.lseek(file.fd, start, fileIo.WhenceType.SEEK_SET) !== start) throw new Error('seek');
    n = fileIo.readSync(file.fd, buf);
  } finally {
    fileIo.closeSync(file);
  }
  const raw = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf, 0, n));
  const lines = raw.split('\n');
  for (let i = start ? 1 : 0; i < lines.length; i++) {
    if (!lines[i]) continue;
    try {
      const row = JSON.parse(lines[i]) as Sample;
      if (row && Number.isFinite(row.at) && row.at > 0 && row.at < 8640000000000000) rows.push(row);
    } catch (_) {
      // 文件可能正在追加，跳过未写完的行。
    }
  }
  return rows;
}

function stamp(ms: number): string {
  return new Date(ms).toISOString();
}

function heartbeats(root: string, now: number, expected: boolean): string {
  const rows = recentRows(root + '/heartbeats.jsonl', 512 * 1024);
  if (!rows.length) return '近期心跳不可用';
  const last = rows[rows.length - 1];
  const gaps: string[] = [];
  for (let i = 1; i < rows.length; i++) {
    const delta = rows[i].at - rows[i - 1].at;
    if (delta > 120000) gaps.push('心跳缺口 ' + stamp(rows[i - 1].at) + '..' + stamp(rows[i].at) + ' ' + delta + 'ms');
  }
  const lines = [
    `最近心跳 ${stamp(last.at)} seq=${last.seq} running=${last.running} bg=${last.bg} overrun=${last.overrun} watchdog=${last.watchdog} soc=${last.soc}`,
    `心跳样本=${rows.length} 超过两分钟的间隔=${gaps.length}（含暂停和休眠）`
  ];
  if (expected && now - last.at > 120000) lines.push('当前尚未恢复的心跳缺口 ' + (now - last.at) + 'ms');
  return lines.concat(gaps.slice(-20)).join('\n');
}

interface Summary {
  count: number;
  first: number;
  last: number;
  maxMs: number;
}

function pipeline(name: string, samples: Sample[], now: number): string {
  const groups = new Map<string, Summary>();
  for (const row of samples) {
    if (row.at < now - 7 * 86400000 || row.at > now + 60000) continue;
    const failure = row.ok === false || !!row.failKind;
    const kind = failure ? '失败 ' + (row.failKind || 'unknown') : (row.ok === true ? '成功' : '耗时');
    const key = kind.slice(0, 64).replace(/[\r\n]/g, ' ');
    const group: Summary = groups.get(key) ?? { count: 0, first: row.at, last: row.at, maxMs: 0 };
    group.count++;
    group.first = Math.min(group.first, row.at);
    group.last = Math.max(group.last, row.at);
    if (typeof row.ms === 'number') group.maxMs = Math.max(group.maxMs, row.ms);
    groups.set(key, group);
  }
  const lines: string[] = [];
  groups.forEach((g: Summary, key: string) => {
    lines.push(`${name} ${key} ×${g.count} ${stamp(g.first)}..${stamp(g.last)} 最长=${g.maxMs}ms`);
  });
  return lines.length ? lines.slice(-24).join('\n') : name + ' 暂无近期样本';
}

function month(ms: number): string {
  const d = new Date(ms);
  return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0');
}

export function sampleEvidence(root: string, now: number, expected: boolean): string {
  const lines: string[] = [];
  try {
    lines.push(heartbeats(root, now, expected));
  } catch (_) {
    lines.push('心跳读取失败');
  }
  lines.push('最近七天日志尾部采样（时间为 UTC）');
  try {
    const dir = root + '/usage/';
    const prev = month(now - 7 * 86400000);
    const cur = month(now);
    const older = prev === cur ? [] : recentRows(dir + prev + '.jsonl', 256 * 1024);
    lines.push(pipeline('整理', older.concat(recentRows(dir + cur + '.jsonl', 256 * 1024)), now));
  } catch (_) {
    lines.push('整理日志读取失败');
  }
  try {
    lines.push(pipeline('转写', recentRows(root + '/asr_usage.jsonl', 256 * 1024), now));
  } catch (_) {
    lines.push('转写日志读取失败');
  }
  return lines.join('\n');
}
