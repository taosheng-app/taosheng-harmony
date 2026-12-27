import { SleepEvent, SleepSession } from '../SleepStore';
import { SleepOnset } from '../SleepOnset';
import { RowStore } from './VolumeRows';
import { txt, intOf, writeNative, dayKey } from './RestoreValues';
import { Values } from './VolumeSchema';
import { NativeSnapshot } from './NativeSnapshot';
import { VolumeWriter } from './VolumeWriter';

interface SleepHistory {
  labels: Values[];
  links: Values[];
  weeks: Values[];
}

interface ArchivedSession extends SleepSession {
  sourceNight?: number;
  sourceDate?: string;
  sourceKind?: string;
  sourceWindow?: string;
  sourceSummary?: NightSummary;
}

interface NightSummary {
  id: number;
  date: string;
  state: string;
  times: Record<string, Object> | null;
  sleepMillis: number | null;
  awakeCount: number;
  awakeMillis: number;
  snoreMillis: number;
  coughCount: number;
  talkCount: number;
  confidence: string | null;
  reasons: string[];
  sentence: string | null;
  modes: Values[];
  snoreBreaks: number;
  tags?: Values[];
}

export function sleepKind(kind: string): string {
  switch (kind.toLowerCase()) {
    case 'gap': return 'gap';
    case 'snore':
    case 'snoring': return 'snore';
    case 'snorebreak': return 'snore_break';
    case 'sleeptalk':
    case 'talk':
    case 'playback': return 'talk';
    case 'cough': return 'cough';
    case 'awake': return 'awake';
    case 'loud': return 'loud';
    case 'turn': return 'turn';
    default: return '';
  }
}

function nightKind(e: SleepEvent): string {
  switch (e.kind) {
    case 'gap': return 'Gap';
    case 'snore': return 'Snore';
    case 'snore_break': return 'SnoreBreak';
    case 'talk': return e.label === 'media' ? 'Playback' : 'SleepTalk';
    case 'cough': return 'Cough';
    case 'awake': return 'Awake';
    case 'loud': return 'Loud';
    case 'turn': return 'Turn';
    default: return '';
  }
}

function saveEvent(e: SleepEvent, key: string, nid: number, summary: NightSummary, writer: VolumeWriter): void {
  const kind = nightKind(e);
  if (!kind) return;
  const id = writer.id('night_events', key);
  const feedback = e.label === 'ignored' || e.feedback === 'no' ? 'No' : (e.feedback === 'yes' ? 'Yes' : 'None');
  const payload: Record<string, Object> = {
    'id': id, 'kind': kind, 'start': e.startMs, 'end': e.endMs, 'aboveBackgroundDb': Math.round(e.aboveDb || 0),
    'text': e.text || '', 'mine': e.mine === true, 'feedback': feedback, 'asked': false, 'audioAvailable': false
  };
  writer.add('night_events', {
    'id': id, 'nightId': nid, 'start': e.startMs, 'end': e.endMs, 'kind': kind,
    'payload': JSON.stringify(payload), 'certainty': Math.min(1, Math.max(0, e.score || 0)), 'vetoed': 0
  });
  if (feedback === 'No') return;
  if (kind === 'Snore') summary.snoreMillis += Math.max(0, e.endMs - e.startMs);
  if (kind === 'Cough') summary.coughCount++;
  if (kind === 'SleepTalk' && (e.mine || e.label === 'talk')) summary.talkCount++;
  if (kind === 'SnoreBreak') summary.snoreBreaks++;
}

function exportNight(day: string, kind: string, sessions: ArchivedSession[], writer: VolumeWriter): number {
  const id = writer.id('nights', day + ':' + kind);
  const start = sessions[0].startMs;
  let end = start;
  const payload: NightSummary = {
    id: id, date: day, state: 'Ready', times: null, sleepMillis: null, awakeCount: 0, awakeMillis: 0,
    snoreMillis: 0, coughCount: 0, talkCount: 0, confidence: null, reasons: [], sentence: null,
    modes: [], snoreBreaks: 0
  };
  for (const s of sessions) {
    if (s.state !== 'done') payload.state = 'Interrupted';
    const span = SleepOnset.compute(s);
    if (span.hasEvidence && sessions.length === 1) {
      payload.times = { 'bedtime': span.bedMs, 'onset': span.onsetMs, 'wake': span.wakeMs,
        'onsetEstimated': span.onsetEstimated };
      payload.sleepMillis = span.asleepMs;
    }
    payload.awakeCount += span.awakeCount;
    payload.awakeMillis += span.awakeMs;
    end = Math.max(end, s.endMs);
    const events = s.events || [];
    events.forEach((e: SleepEvent, i: number) => saveEvent(e, s.id + ':' + i, id, payload, writer));
    for (const dream of s.dreams || []) {
      const dreamId = writer.id('night_dreams', s.id + ':' + dream.id);
      const entry: Record<string, Object> = {
        'id': dreamId, 'nightId': id, 'at': dream.at, 'text': dream.text, 'segmentIds': [], 'transcribing': false
      };
      writer.add('night_dreams', {
        'id': dreamId, 'nightId': id, 'at': dream.at, 'until': dream.at, 'payload': JSON.stringify(entry)
      });
    }
  }
  const old = sessions[0].sourceSummary;
  if (old && sessions.length === 1) {
    // 保留用户校订过的作息时刻、解读和标签。事件统计仍以现存记录为准。
    payload.times = old.times ?? payload.times;
    payload.sleepMillis = old.sleepMillis ?? payload.sleepMillis;
    payload.confidence = old.confidence ?? null;
    payload.sentence = old.sentence ?? null;
    payload.modes = old.modes || [];
    payload.reasons = old.reasons || [];
    payload.tags = old.tags || [];
    payload.awakeCount = old.awakeCount ?? payload.awakeCount;
    payload.awakeMillis = old.awakeMillis ?? payload.awakeMillis;
  }
  const signals: Record<string, Object> = { 'screenOff': start, 'provisionalAt': start, 'lastAt': end };
  writer.add('nights', {
    'id': id, 'date': day, 'start': start, 'end': end, 'state': payload.state, 'payload': JSON.stringify(payload),
    'signals': JSON.stringify(signals), 'createdAt': start, 'updatedAt': end, 'kind': kind,
    'windowId': sessions[0].sourceWindow || kind
  });
  return id;
}

export function exportSleep(data: NativeSnapshot, writer: VolumeWriter): void {
  // Room 同一醒来日期、同一种类一行。分开午睡和夜里，不把中断的时间算成睡眠。
  const groups = new Map<string, ArchivedSession[]>();
  const nights = new Map<number, number>();
  for (const id of data.names('sleep')) {
    if (!/^\d{8}-\d{6}$/.test(id)) continue;
    const s = data.json<ArchivedSession>('sleep/' + id + '/meta.json');
    if (!s || s.endMs <= s.startMs || s.state === 'recording') continue;
    const day = s.sourceDate || dayKey(s.endMs);
    const kind = s.sourceKind === 'nap' ? 'nap' : 'night';
    const key = day + ':' + kind;
    const sessions = groups.get(key) || [];
    sessions.push(s);
    groups.set(key, sessions);
  }
  groups.forEach((sessions: ArchivedSession[], key: string) => {
    const id = exportNight(key.slice(0, 10), key.substring(11), sessions, writer);
    for (const s of sessions) {
      if (s.sourceNight) nights.set(s.sourceNight, id);
    }
  });
  const history = data.json<SleepHistory>('sleep/history.json');
  if (!history) return;
  for (const label of history.labels) writer.add('night_tags', label);
  const seen = new Set<string>();
  for (const link of history.links) {
    const night = nights.get(intOf(link['nightId']));
    const tag = intOf(link['tagId']);
    const key = night + ':' + tag;
    if (!night || seen.has(key)) continue;
    writer.add('night_tag_links', { 'nightId': night, 'tagId': tag, 'state': txt(link['state']) });
    seen.add(key);
  }
  for (const week of history.weeks) writer.add('night_weeks', week);
}

export function restoreSleepHistory(out: string, store: RowStore): void {
  const labels = store.list('night_tags');
  const links = store.list('night_tag_links');
  const weeks = store.list('night_weeks');
  if (labels.length || weeks.length) {
    const history: SleepHistory = { labels: labels, links: links, weeks: weeks };
    writeNative(out, 'sleep/history.json', JSON.stringify(history));
  }
}
