import { UiLanguage } from '../../i18n/UiLanguage';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { folderKind, PushChannel } from './ChannelRules';
import { docPath, PushPart, RecordPayload, topicLabel, topicType } from './PushContent';
import { PushMessage } from './PushMessage';
import { Snapshot, WindowKey } from './PushSchedule';

interface Operation {
  op: string;
  id: number;
  kind: string;
  data: RecordPayload;
}

export interface Publication {
  message: PushMessage;
  ids: string[];
  hashes: string[];
  count: number;
  same: boolean;
}

function localId(id: string): number {
  return Number.parseInt(id.substring(1, 14), 16);
}

function idKind(id: string): string {
  if (id.startsWith('e')) return 'event';
  if (id.startsWith('b')) return 'item';
  return 'line';
}

function idPrefix(kind: string): string {
  return kind === 'event' ? 'e' : kind === 'item' ? 'b' : 'a';
}

export function isDocument(kind: string): boolean {
  return folderKind(kind) || kind === 'Notion' || kind === 'Ima';
}

function dailyJson(message: PushMessage, changes: Operation[], delta: boolean): string {
  if (delta) {
    message.type = 'records_delta';
    return JSON.stringify({ type: message.type, version: 1, app: 'resound', date: message.date, changes: changes });
  }
  const offset = -new Date(message.at).getTimezoneOffset();
  const zone = (offset >= 0 ? '+' : '-') + String(Math.floor(Math.abs(offset) / 60)).padStart(2, '0') +
    ':' + String(Math.abs(offset) % 60).padStart(2, '0');
  const events: RecordPayload[] = [];
  const items: RecordPayload[] = [];
  const lines: RecordPayload[] = [];
  for (const change of changes) {
    if (change.kind === 'event') events.push(change.data);
    else if (change.kind === 'item') items.push(change.data);
    else if (change.kind === 'line') lines.push(change.data);
  }
  const data: Record<string, RecordPayload[]> = { 'events': events, 'items': items, 'lines': lines };
  return JSON.stringify({ type: message.type, version: 1, app: 'resound', date: message.date,
    generatedAt: message.at, utcOffset: zone, title: message.title, markdown: message.markdown,
    data: data });
}

/** 指纹覆盖结构化字段。行号来自来源 id 的稳定映射，避免保存原文作为增量基线。 */
export function publication(row: PushChannel, task: WindowKey, parts: PushPart[], prev: Snapshot,
  now: number, manual: boolean): Publication {
  const ids: string[] = [];
  const hashes: string[] = [];
  const prior = new Map<string, string>();
  prev.ids.forEach((id: string, i: number) => { prior.set(id, prev.hashes[i]); });
  const delta = !manual && !task.verify && !isDocument(row.kind) &&
    (task.topic === 'reminders' || row.plan.incremental) && prev.ids.length > 0;
  const json = row.kind === 'Webhook' && row.format === 'Json' && ['records', 'lines'].includes(task.topic);
  const changes: Operation[] = [];
  const lines: string[] = [];
  const seen = new Map<string, number>();
  const path = docPath(task.topic, task.day, row.plan.sub.layout);
  let same = prev.ids.length === parts.length;
  for (const part of parts) {
    const index = seen.get(part.id) ?? 0;
    seen.set(part.id, index + 1);
    const key = task.day + '|' + task.topic + '|' + part.id + '|' + index;
    const id = idPrefix(part.kind ?? '') + hexDigest(utf8(key)).slice(1);
    const hash = hexDigest(utf8(path + '\n' + row.format + '\n' + part.text + '\n' + JSON.stringify(part.data ?? null)));
    const unchanged = prior.get(id) === hash;
    if (!unchanged || prev.ids[ids.length] !== id) same = false;
    prior.delete(id);
    ids.push(id);
    hashes.push(hash);
    if (delta && unchanged) continue;
    lines.push(part.text);
    if (json && part.data) {
      const data = JSON.parse(JSON.stringify(part.data)) as RecordPayload;
      data.id = localId(id);
      changes.push({ op: 'upsert', kind: idKind(id), id: data.id, data: data });
    }
  }
  if (delta && prior.size && task.topic !== 'reminders') {
    lines.push(UiLanguage.text($r('app.string.ui_ch_removed'), [String(prior.size)]));
    if (json) {
      prior.forEach((_v: string, id: string) => {
        changes.push({ op: 'delete', kind: idKind(id), id: localId(id), data: {} });
      });
    }
  }
  const title = UiLanguage.text(topicLabel(task.topic)) + ' · ' + task.day;
  const msg: PushMessage = { title: title, type: topicType(task.topic), at: now, date: task.day,
    markdown: lines.join(task.topic === 'lines' ? '\n' : '\n\n'), path: path };
  if (json) msg.json = dailyJson(msg, changes, delta);
  return { message: msg, ids: ids, hashes: hashes, count: lines.length, same: same };
}
