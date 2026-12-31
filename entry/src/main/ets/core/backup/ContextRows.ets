import { EnvRow } from '../EnvSound';
import { LocPoint, PlaceCache, ManualPlace } from '../LocationStore';
import { PlaybackSpan } from '../PlaybackStore';
import { MemoryLinks } from './ExportMemories';
import { RestoredLinks } from './RestoreMemories';
import { NativeSnapshot, putIf } from './NativeSnapshot';
import { VolumeWriter } from './VolumeWriter';
import { RowStore } from './VolumeRows';
import { Values, recordOf } from './VolumeSchema';
import { txt, intOf, dayKey, strArr, writeNative } from './RestoreValues';
import { Slicer } from '../Coop';

interface HistoricalEnvRow extends EnvRow {
  sourceStatus?: string;
}

function compact(scores: Record<string, number>): Values {
  const result: Record<string, Object> = {};
  if (!scores) return result;
  for (const key of Object.keys(scores)) {
    const value = scores[key];
    if (value >= 0.001 && value <= 1) result[key] = Math.floor(value * 1000) / 1000;
  }
  return result;
}

function encodeScores(row: EnvRow): string {
  const scores = compact(row.whole);
  const gap: Record<string, Object> = {
    'availableSamples': row.availableGapSamples || 0, 'usedSamples': row.usedGapSamples || 0,
    'status': row.gapFailed ? 'failed' : (row.usedGapSamples >= 32000 ? 'ready' : 'insufficient'),
    'scores': compact(row.gaps)
  };
  if (row.tiny !== undefined) scores['_tiny'] = row.tiny;
  scores['_gap075'] = gap;
  return JSON.stringify(scores);
}

function labels(source: string): string[] {
  if (source.startsWith('[')) return strArr(source);
  return source.split(',').map((s: string) => s.trim()).filter((s: string) => s.length > 0);
}

export function restoreEnvironment(row: Values, db: Values, segmentIds: Map<number, string>): void {
  const id = intOf(db['segmentId']);
  row['segmentId'] = segmentIds.get(id) || 'env_' + id;
  // Old device paths cannot be used to read or requeue audio on this one.
  row['path'] = '';
  row['tags'] = labels(txt(db['tags']));
  row['sounds'] = labels(txt(db['sounds']));
  const raw = txt(db['scores']) || '{}';
  const scores = recordOf(JSON.parse(raw) as Object);
  const whole: Record<string, Object> = {};
  for (const key of Object.keys(scores)) {
    if (typeof scores[key] === 'number') whole[key] = scores[key];
  }
  const gap = scores['_gap075'] as Values | undefined;
  const empty: Record<string, Object> = {};
  if (scores['_tiny'] !== undefined) row['tiny'] = scores['_tiny'];
  row['whole'] = whole;
  row['gaps'] = gap?.['scores'] || empty;
  row['availableGapSamples'] = intOf(gap?.['availableSamples']);
  row['usedGapSamples'] = intOf(gap?.['usedSamples']);
  row['gapFailed'] = gap?.['status'] === 'failed';
}

export function restoredSegmentIds(store: RowStore, links: RestoredLinks): Map<number, string> {
  const ids = new Map<number, string>();
  for (const line of store.list('transcript_lines')) {
    const key = intOf(line['segmentId']);
    if (!ids.has(key)) ids.set(key, txt(links.lines.get(txt(line['id']))?.['id']));
  }
  return ids;
}

export function restorePlayback(store: RowStore, out: string): void {
  const days = new Map<string, PlaybackSpan[]>();
  for (const row of store.list('playback_rows')) {
    const start = intOf(row['fromAt']);
    const end = intOf(row['untilAt']) || intOf(row['lastSeenAt']);
    if (end <= start) continue;
    const day = dayKey(start);
    const spans = days.get(day) ?? [];
    const match = /^hmos:(local|media|music|video|other):/.exec(txt(row['sessionKey']));
    const span: PlaybackSpan = {
      start: start, end: end, kind: match ? match[1] : 'media',
      sessionKey: txt(row['sessionKey']), pkg: txt(row['pkg']), name: txt(row['name']),
      lastSeenAt: intOf(row['lastSeenAt'])
    };
    if (typeof row['title'] === 'string') span.title = txt(row['title']);
    if (typeof row['subtitle'] === 'string') span.subtitle = txt(row['subtitle']);
    spans.push(span);
    days.set(day, spans);
  }
  days.forEach((spans: PlaybackSpan[], day: string) => {
    spans.sort((a: PlaybackSpan, b: PlaybackSpan) => a.start - b.start);
    writeNative(out, 'playback/' + day + '.jsonl', spans.map((span: PlaybackSpan) => JSON.stringify(span)).join('\n') + '\n');
  });
}

async function exportEnvironment(data: NativeSnapshot, writer: VolumeWriter, links: MemoryLinks): Promise<void> {
  // 环境音为追加日志。同一段的最后一次判断生效，索引只留行号。
  const latest = new Map<string, number>();
  await data.visit<HistoricalEnvRow>('env_sounds.jsonl', (row: HistoricalEnvRow, i: number) => latest.set(row.segmentId, i));
  const used = new Set<number>();
  await data.visit<HistoricalEnvRow>('env_sounds.jsonl', (row: HistoricalEnvRow, i: number) => {
    if (latest.get(row.segmentId) !== i) return;
    let id = links.segments.get(row.segmentId);
    if (!id || used.has(id)) {
      id = writer.id('segments', 'env:' + i);
      const original = row.sourceStatus;
      const status = original && ['Done', 'Empty', 'SkippedPlayback', 'SkippedEnv'].includes(original)
        ? original : (row.skipped ? 'SkippedEnv' : 'Empty');
      writer.add('segments', {
        'id': id, 'startAt': row.startAt, 'endAt': row.endAt, 'sourceId': 'mic', 'path': 'harmony-' + id + '.wav',
        'sizeBytes': 0, 'status': status, 'completedAt': row.endAt,
        'voiceprintProcessedAt': row.endAt
      });
    }
    used.add(id);
    writer.add('env_sounds', {
      'segmentId': id, 'startAt': row.startAt, 'endAt': row.endAt, 'path': 'harmony-' + id + '.wav',
      'verdict': row.verdict, 'reason': row.reason || '', 'tags': (row.tags || []).join(','),
      'sounds': (row.sounds || []).join(','), 'scores': encodeScores(row), 'skipped': row.skipped ? 1 : 0,
      'markMedia': row.markMedia ? 1 : 0, 'restored': row.restored ? 1 : 0, 'reportedWrong': row.reportedWrong ? 1 : 0,
      'elapsedMs': Math.round(row.elapsedMs || 0)
    });
  });
}

export async function exportContext(data: NativeSnapshot, writer: VolumeWriter, links: MemoryLinks): Promise<void> {
  await exportEnvironment(data, writer, links);
  const slicer = new Slicer();
  for (const name of data.names('location')) {
    if (!/^points-\d{4}-\d\d-\d\d\.json$/.test(name)) continue;
    const points = data.list<LocPoint>('location/' + name);
    for (let i = 0; i < points.length; i++) {
      const p = points[i];
      writer.add('location_points', {
        'id': writer.id('location_points', name + ':' + i), 'at': p.t, 'lat': p.lat, 'lng': p.lng,
        'accuracy': p.acc, 'provider': 'HarmonyOS'
      });
      if (i % 200 === 0) await slicer.step();
    }
  }
  const seen = new Set<string>();
  for (const p of data.list<ManualPlace>('location/manual_places.json')) {
    const key = 'm:' + p.lat.toFixed(6) + ',' + p.lng.toFixed(6);
    if (seen.has(key)) continue;
    seen.add(key);
    writer.add('location_places', {
      'cell': key, 'name': p.name, 'address': '', 'source': '手动', 'at': p.at,
      'lat': p.lat, 'lng': p.lng, 'home': p.home ? 1 : 0
    });
  }
  const cache = data.json<Record<string, PlaceCache>>('location/place_cache.json');
  const places: PlaceCache[] = [];
  if (cache) {
    for (const key of Object.keys(cache)) places.push(cache[key]);
  }
  for (const p of places) {
    const key = p.lat.toFixed(3) + ',' + p.lng.toFixed(3);
    if (seen.has(key) || p.source === '手动' || p.source === 'Manual') continue;
    seen.add(key);
    writer.add('location_places', {
      'cell': key, 'name': p.name, 'address': p.address || '', 'source': p.source || 'HarmonyOS', 'at': p.at,
      'lat': p.lat, 'lng': p.lng, 'home': 0
    });
  }
  for (const name of data.names('playback')) {
    if (!/^\d{4}-\d\d-\d\d\.jsonl$/.test(name)) continue;
    const spans = data.lines<PlaybackSpan>('playback/' + name);
    for (let i = 0; i < spans.length; i++) {
      const span = spans[i];
      if (span.end <= span.start) continue;
      const id = writer.id('playback_rows', name + ':' + i);
      const row: Record<string, Object> = {
        'id': id, 'sessionKey': span.sessionKey || 'hmos:' + span.kind + ':' + id,
        'pkg': span.pkg || '', 'name': span.name || '', 'fromAt': span.start, 'untilAt': span.end,
        'lastSeenAt': span.lastSeenAt ?? span.end
      };
      putIf(row, 'title', span.title);
      putIf(row, 'subtitle', span.subtitle);
      writer.add('playback_rows', row);
    }
  }
}
