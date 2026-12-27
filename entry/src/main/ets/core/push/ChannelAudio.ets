import { common } from '@kit.AbilityKit';
import { batteryInfo } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { FileUse } from '../FileUse';
import { MediaGuard } from '../MediaGuard';
import { SegmentStore, TranscriptRow } from '../SegmentStore';
import { Wav } from '../Wav';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { ChannelDelivery } from './ChannelDelivery';
import { ChannelPlan, folderKind, PushChannel } from './ChannelRules';
import { pushClock } from './PushContent';
import { Snapshot } from './PushSchedule';

const MAX_BYTES: number = 12 * 1024 * 1024;

export interface Clip {
  path: string;
  stamp: string;
  ms: number;
  size: number;
  lines: string;
}

export interface AudioPart {
  path: string;
  hour: number;
  bytes: number;
  clips: Clip[];
  text: string;
  stamp: string;
}

export function audioGate(row: PushChannel): string {
  if (!folderKind(row.kind) || row.plan.audio === 'off') return 'fields';
  if (row.plan.chargingOnly) {
    try {
      const status = batteryInfo.chargingStatus;
      if (status !== 1 && status !== 3) return 'charge';
    } catch (_) { return 'charge'; }
  }
  if (row.plan.wifiOnly && row.kind !== 'LocalFolder') {
    try {
      const network = connection.getDefaultNetSync();
      if (!network || !network.netId) return 'wifi';
      const types = connection.getNetCapabilitiesSync(network).bearerTypes;
      if (!types.includes(connection.NetBearType.BEARER_WIFI) &&
        !types.includes(connection.NetBearType.BEARER_ETHERNET)) return 'wifi';
    } catch (_) { return 'wifi'; }
  }
  return '';
}

// 同一段 WAV 可能对应多行。其中一行不符合来源限制时不能上传整段。
export function eligibleClip(plan: ChannelPlan, rows: TranscriptRow[], media: boolean, imported: boolean): boolean {
  if (plan.audio === 'off' || (imported && !rows.length)) return false;
  if (media && (plan.audio === 'speech' || plan.sub.excludeMedia)) return false;
  let speech = false;
  for (const line of rows) {
    if (line.spkName === '外放' && (plan.audio === 'speech' || plan.sub.excludeMedia)) return false;
    if (line.importKind === 'call') {
      if (!plan.calls) return false;
    } else if (line.importId || imported || line.importKind) {
      if (!plan.imports || !line.importKind) return false;
    }
    if (line.text.trim()) speech = true;
  }
  return plan.audio === 'all' || speech;
}

function stamp(path: string): string {
  const stat = fileIo.lstatSync(path);
  if (stat.isSymbolicLink() || !stat.isFile()) throw new Error('source');
  return 'w:' + stat.ino + ':' + (stat.mtimeNs ?? stat.mtime) + ':' + stat.size;
}

function collectClips(ctx: common.Context, day: string, plan: ChannelPlan): Clip[] {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) throw new Error('fields');
  const root = ctx.filesDir + '/segments';
  const dir = root + '/' + day;
  if (!fileIo.accessSync(dir)) return [];
  for (const folder of [root, dir]) {
    const st = fileIo.lstatSync(folder);
    if (st.isSymbolicLink() || !st.isDirectory()) throw new Error('source');
  }
  const rows = SegmentStore.loadTranscripts(ctx, day, true);
  const ranges = MediaGuard.ranges(rows);
  const grouped = new Map<string, TranscriptRow[]>();
  const removed = new Set(SegmentStore.loadTombstones(ctx, true));
  for (const row of rows) {
    const key = row.id.split('#')[0];
    const group: TranscriptRow[] = grouped.get(key) ?? [];
    group.push(row);
    grouped.set(key, group);
  }
  const clips: Clip[] = [];
  const seen = new Set<string>();
  for (const name of fileIo.listFileSync(dir)) {
    const match = name.match(/^\d{2}-\d{2}-\d{2}-\d{2,3}_(\d{10,15})_(\d{1,15})\.wav$/);
    if (!match) continue;
    const ms = Number(match[1]);
    const id = day + '_' + match[1] + '_' + match[2];
    if (removed.has(id) || seen.has(id)) continue;
    const lines: TranscriptRow[] = grouped.get(id) ?? [];
    const media = MediaGuard.isMedia(ms, ranges) || lines.some(line => MediaGuard.isMedia(line.startMs, ranges));
    if (!eligibleClip(plan, lines, media, match[2].length >= 13)) continue;
    const path = dir + '/' + name;
    const mark = stamp(path);
    const size = fileIo.statSync(path).size;
    if (size <= 44) continue;
    if (size > MAX_BYTES) throw new Error('size');
    const text: string[] = [];
    if (plan.audioText !== 'none') {
      for (const line of lines) {
        if (plan.sub.lines === 'me' && (line.spkName !== '我' || line.spkNotMe === true)) continue;
        if (line.text.trim()) text.push(pushClock(line.startMs) + ' ' + line.text.trim());
      }
    }
    seen.add(id);
    clips.push({ path: path, stamp: mark, ms: ms, size: size, lines: text.join('\n') });
  }
  return clips.sort((a: Clip, b: Clip): number => a.ms - b.ms || a.path.localeCompare(b.path));
}

function sidecar(path: string, text: string): AudioPart {
  return { path: path, hour: -1, bytes: utf8(text).length, clips: [], text: text, stamp: hexDigest(utf8(text)) };
}

/** 两小时一组。原生 PCM 未压缩，分卷约束单次传输和内存峰值。 */
export function audioParts(ctx: common.Context, day: string, plan: ChannelPlan): AudioPart[] {
  const groups: AudioPart[] = [];
  const dir = '录音/' + day + '/';
  for (const clip of collectClips(ctx, day, plan)) {
    const hour = Math.floor(new Date(clip.ms).getHours() / 2) * 2;
    let part = groups[groups.length - 1];
    if (!part || plan.audioLayout !== 'bundled' || part.hour !== hour || part.bytes + clip.size > MAX_BYTES) {
      const suffix = clip.path.substring(clip.path.lastIndexOf('/') + 1).replace(/\.wav$/, '');
      const name = day + ' ' + suffix.substring(0, 8).replace(/-/g, '.') + '-' + hexDigest(utf8(suffix)).slice(0, 12);
      part = { path: dir + name + (plan.audioLayout === 'bundled' ? '-group' : '') + '.wav',
        hour: hour, bytes: 0, clips: [], text: '', stamp: '' };
      groups.push(part);
    }
    part.bytes += clip.size;
    part.clips.push(clip);
  }
  const files: AudioPart[] = [];
  const daily: string[] = [];
  for (const group of groups) {
    group.stamp = hexDigest(utf8(group.clips.map((c: Clip): string => c.stamp).join('|')));
    files.push(group);
    const text = group.clips.map((c: Clip): string => c.lines).filter(s => !!s).join('\n');
    if (!text) continue;
    if (['both', 'segments'].includes(plan.audioText)) files.push(sidecar(group.path.slice(0, -4) + '.txt', text));
    if (['both', 'daily'].includes(plan.audioText)) daily.push(group.path.slice(dir.length) + '\n' + text);
  }
  if (daily.length) files.push(sidecar(dir + day + ' 逐字稿.txt', '\uFEFF' + day + '\n' + daily.join('\n\n')));
  return files;
}

export function assembleAudio(part: AudioPart): Uint8Array {
  if (!part.clips.length) return utf8(part.text);
  const data = new Uint8Array(part.bytes);
  let offset = 44;
  for (const clip of part.clips) {
    if (stamp(clip.path) !== clip.stamp) throw new Error('source');
    const fd = fileIo.openSync(clip.path, fileIo.OpenMode.READ_ONLY).fd;
    try {
      const head = Wav.head(fd, clip.size);
      if (head.dataOff < 44 || head.dataBytes < 2 || head.dataBytes % 2) throw new Error('source');
      let pos = 0;
      while (pos < head.dataBytes) {
        const block = new ArrayBuffer(Math.min(head.dataBytes - pos, 262144));
        const count = fileIo.readSync(fd, block, { offset: head.dataOff + pos, length: block.byteLength });
        if (count <= 0) throw new Error('source');
        data.set(new Uint8Array(block, 0, count), offset);
        offset += count;
        pos += count;
      }
      if (stamp(clip.path) !== clip.stamp) throw new Error('source');
    } finally { fileIo.closeSync(fd); }
  }
  data.set(new Uint8Array(Wav.header(offset - 44)), 0);
  return data.subarray(0, offset);
}

export async function deliverAudio(ctx: common.Context, row: PushChannel, day: string, delivery: ChannelDelivery,
  state: Snapshot, manual: boolean, check: () => void, persist: () => void): Promise<number> {
  const blocked = audioGate(row);
  if (blocked) throw new Error(blocked);
  return FileUse.during<number>(async (): Promise<number> => {
    const files = audioParts(ctx, day, row.plan);
    let count = 0;
    let bytes = 0;
    for (const part of files) {
      const id = hexDigest(utf8(part.path));
      const pos = state.ids.indexOf(id);
      if (!manual && pos >= 0 && state.hashes[pos] === part.stamp) continue;
      if (!manual && (count >= 8 || bytes >= MAX_BYTES)) break;
      check();
      const wait = audioGate(row);
      if (wait) throw new Error(wait);
      const data = assembleAudio(part);
      await delivery.save(part.path, data, part.clips.length ? 'audio/wav' : 'text/plain; charset=utf-8', manual);
      if (pos < 0) {
        state.ids.push(id);
        state.hashes.push(part.stamp);
      } else {
        state.hashes[pos] = part.stamp;
      }
      bytes += data.length;
      count++;
      persist();
    }
    return count;
  });
}
