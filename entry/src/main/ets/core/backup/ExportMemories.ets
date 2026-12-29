import { DigestEvent, DigestResult } from '../Digest';
import { ReviewDoc } from '../Diary';
import { TranscriptRow } from '../SegmentStore';
import { StarRec } from '../Stars';
import { StoredItem, TodoState, ManualTodo } from '../MemoryStore';
import { Slicer } from '../Coop';
import { NativeSnapshot, dayAt, dueMillis, putIf } from './NativeSnapshot';
import { Values } from './VolumeSchema';
import { ExportImports } from './ExportImports';
import { VolumeWriter } from './VolumeWriter';

export class MemoryLinks {
  events = new Map<string, number>();
  restoredEvents = new Map<number, number>();
  eventByLine = new Map<string, number>();
  lines = new Map<string, number>();
  restoredLines = new Map<string, string>();
  segments = new Map<string, number>();
  topics = new Map<number, number>();
}

function eventValues(event: DigestEvent, rows: TranscriptRow[], day: string, id: number, star?: StarRec): Values {
  const first = rows[event.from - 1];
  const last = rows[event.to - 1];
  const start = event.startMs || first?.startMs || dayAt(day);
  const end = event.endMs || (last ? last.startMs + last.durMs : start);
  const v: Record<string, Object> = {
    'id': id, 'startAt': start, 'endAt': Math.max(end, start), 'scene': event.scene || '', 'title': event.title,
    'summary': event.summary, 'peopleJson': JSON.stringify(event.people || []), 'pointsJson': JSON.stringify(event.points || []),
    'important': event.important ? 1 : 0, 'createdAt': event.createdAt ?? Math.max(start, end),
    'model': event.model || '', 'starred': star ? 1 : 0
  };
  putIf(v, 'emotion', event.emotion);
  putIf(v, 'intensity', event.intensity);
  putIf(v, 'strategy', event.strategy);
  putIf(v, 'place', event.place);
  putIf(v, 'starredAt', star?.at);
  putIf(v, 'editedAt', event.editedAt);
  putIf(v, 'transcriptEditedAt', event.transcriptEditedAt);
  putIf(v, 'originalTitle', event.origTitle);
  putIf(v, 'originalSummary', event.origSummary);
  if (event.origPoints) v['originalPointsJson'] = JSON.stringify(event.origPoints);
  if (event.peopleEdits) v['peopleEditsJson'] = JSON.stringify(event.peopleEdits);
  return v;
}

function exportEvents(day: string, digest: DigestResult, rows: TranscriptRow[], stars: StarRec[],
  writer: VolumeWriter, links: MemoryLinks): void {
  digest.events.forEach((event: DigestEvent, i: number) => {
    const id = writer.id('memory_events', day + ':' + (i + 1));
    const star = stars.find((s: StarRec) => s.day === day && s.from === event.from && s.to === event.to);
    const values = eventValues(event, rows, day, id, star);
    writer.add('memory_events', values);
    links.events.set(day + '#' + event.from, id);
    if (event.topicId) links.topics.set(event.topicId, id);
    for (let j = Math.max(0, event.from - 1); j < Math.min(rows.length, event.to); j++) {
      const row = rows[j];
      if (event.sourceEventId && row.sourceEventId !== undefined) continue;
      // A stale index after an edit must never attach a different conversation.
      if (event.startMs && row.startMs + row.durMs < event.startMs) continue;
      if (event.endMs && row.startMs > event.endMs) continue;
      if (!links.eventByLine.has(row.id)) links.eventByLine.set(row.id, id);
    }
  });
}

interface SegmentRange {
  start: number;
  end: number;
}

function exportLine(row: TranscriptRow, day: string, index: number, writer: VolumeWriter, links: MemoryLinks,
  ranges: Map<string, SegmentRange>): void {
  const id = writer.id('transcript_lines', row.id);
  const end = row.startMs + Math.max(0, row.durMs);
  const imported = writer.lookup('import_records', row.importId);
  const base = row.id.split('#')[0];
  const range = ranges.get(base);
  const group = row.sourceSegment ? 'source:' + row.sourceSegment : 'line:' + base;
  if (row.sourceSegment && row.id.startsWith('o_')) links.restoredLines.set(row.id.split('_')[1], row.id);
  let seg = writer.lookup('segments', group);
  if (!seg) {
    seg = writer.id('segments', group);
    const fromRecorder = row.cardKind && ['sonicloud', 'dayotag', 'd3200', 'recorder'].includes(row.cardKind) ?
      'CardDevice:' + row.cardKind : 'mic';
    const segment: Record<string, Object> = {
      'id': seg, 'startAt': row.sourceStart ?? range?.start ?? row.startMs, 'endAt': row.sourceEnd ?? range?.end ?? end,
      'sourceId': imported ? 'import' : fromRecorder, 'path': 'harmony-' + seg + '.wav',
      'sizeBytes': 0, 'status': 'Done', 'completedAt': row.at || end, 'voiceprintProcessedAt': row.at || end
    };
    if (row.playbackMillis) segment['playbackMillis'] = row.playbackMillis;
    if (row.playbackDigest) segment['playbackDigest'] = row.playbackDigest;
    if (imported) segment['importRecordId'] = imported;
    putIf(segment, 'asrSource', row.model);
    writer.add('segments', segment);
  }
  const line: Record<string, Object> = {
    'id': id, 'segmentId': seg, 'startAt': row.startMs, 'endAt': end, 'text': row.text,
    'speakerManual': row.spkManual ? 1 : 0
  };
  if (row.originalText !== undefined) line['originalText'] = row.originalText;
  putIf(line, 'speakerName', row.spkName);
  putIf(line, 'speakerTag', row.spkTag || (row.speaker > 0 ? 'S' + row.speaker : ''));
  putIf(line, 'speakerScore', row.spkScore);
  putIf(line, 'textEditedAt', row.textEditedAt);
  let person = writer.lookup('speaker-name', row.spkName);
  if (!person && row.sourcePerson && row.spkName && row.spkName !== '我') {
    person = writer.id('speaker-name', row.spkName);
    writer.add('voiceprint_people', { 'id': person, 'name': row.spkName, 'createdAt': row.at || end });
  }
  if (person || row.spkName === '我') line['speakerPersonId'] = person;
  const event = links.restoredEvents.get(row.sourceEventId || 0) ?? links.eventByLine.get(row.id);
  if (row.digestedAt) line['digestedAt'] = row.digestedAt;
  if (event) {
    line['eventId'] = event;
    links.eventByLine.set(row.id, event);
    line['digestedAt'] = row.digestedAt || row.at || end;
  }
  writer.add('transcript_lines', line);
  links.lines.set(day + ':' + (index + 1), id);
  const key = row.id.split('#')[0];
  if (!links.segments.has(key)) links.segments.set(key, seg);
  links.segments.set(row.id, seg);
}

function exportDiary(doc: ReviewDoc, writer: VolumeWriter): void {
  if (!doc.ok) return;
  const sections: Values[] = [];
  for (const section of doc.sections) {
    const lines: string[] = [];
    const ids: number[] = [];
    for (const line of section.lines) {
      lines.push(line.text);
      const eventDay = line.eventDay || doc.day;
      ids.push(writer.lookup('memory_events', eventDay + ':' + line.eventId));
    }
    const saved: Record<string, Object> = { 'title': section.title, 'lines': lines, 'eventIds': ids };
    sections.push(saved);
  }
  writer.add('reviews', {
    'id': writer.id('reviews', doc.day), 'type': 'daily', 'startDate': doc.day, 'endDate': doc.day,
    'brief': doc.brief, 'sectionsJson': JSON.stringify(sections), 'generatedAt': doc.at || dayAt(doc.day),
    'model': doc.model || ''
  });
}

export async function exportMemories(data: NativeSnapshot, writer: VolumeWriter): Promise<MemoryLinks> {
  const links = new MemoryLinks();
  const imports = new ExportImports(data, writer);
  const days = new Set<string>();
  const dates: string[] = [];
  const slicer = new Slicer();
  for (const dir of ['transcripts', 'digest', 'diary']) {
    for (const name of data.names(dir)) {
      if (/^\d{4}-\d\d-\d\d\.jsonl?$/.test(name)) days.add(name.substring(0, 10));
    }
  }
  days.forEach((day: string) => dates.push(day));
  // 跨午夜或同一时间段有多条来源时，优先使用原始事件指向。
  for (const day of dates) {
    const digest = data.json<DigestResult>('digest/' + day + '.json');
    digest?.events.forEach((event: DigestEvent, index: number) => {
      if (event.sourceEventId) {
        links.restoredEvents.set(event.sourceEventId, writer.id('memory_events', day + ':' + (index + 1)));
      }
    });
  }
  const stars = data.list<StarRec>('stars.json');
  const migrateItems = !data.exists('items.json');
  const items = data.list<StoredItem>('items.json', 'items');
  for (const day of dates.sort()) {
    const rows = data.lines<TranscriptRow>('transcripts/' + day + '.jsonl');
    rows.sort((a: TranscriptRow, b: TranscriptRow) => a.startMs - b.startMs);
    const digest = data.json<DigestResult>('digest/' + day + '.json');
    if (digest) {
      exportEvents(day, digest, rows, stars, writer, links);
      if (migrateItems) {
        for (const item of digest.items) {
          items.push({ id: day + '|' + item.content, day: day, category: item.category, kind: item.kind,
            content: item.content, due: item.due, who: item.who, rowId: item.rowId, createdAt: dayAt(day) });
        }
      }
    }
    // 同一个 WAV 的多句必须共用段编号，否则回放中的后半段标记会落到首句。
    const ranges = new Map<string, SegmentRange>();
    for (const row of rows) {
      if (row.sourceSegment || !row.id.includes('#')) continue;
      const base = row.id.split('#')[0];
      const end = row.startMs + Math.max(0, row.durMs);
      const range = ranges.get(base);
      if (range) range.end = Math.max(range.end, end);
      else ranges.set(base, { start: row.startMs, end: end });
    }
    for (let i = 0; i < rows.length; i++) {
      imports.track(rows[i]);
      exportLine(rows[i], day, i, writer, links, ranges);
      if (i % 100 === 0) await slicer.step();
    }
    const diary = data.json<ReviewDoc>('diary/' + day + '.json');
    if (diary) exportDiary(diary, writer);
    await slicer.step();
  }
  imports.finish(data, writer);
  exportItems(items, data.json<TodoState>('todos_state.json'), writer, links);
  return links;
}

function exportItems(items: StoredItem[], state: TodoState | undefined, writer: VolumeWriter, links: MemoryLinks): void {
  const records = new Map<string, StoredItem>();
  const manualEntries = new Map<string, ManualTodo>();
  const manual = new Set<string>();
  const merged = new Map<string, string>();
  const order = new Map<string, number>();
  const done = new Set<string>(state?.done || []);
  const accepted = new Set<string>(state?.accepted || []);
  const hidden = new Set<string>(state?.hidden || []);
  const ignored = new Set<string>(state?.ignored || []);
  const strong = new Set<string>(state?.strong || []);
  items.forEach((item: StoredItem) => records.set(item.id, item));
  for (const item of (state?.manual || [])) {
    manual.add(item.id);
    manualEntries.set(item.id, item);
    records.set(item.id, { id: item.id, day: item.day, category: item.category, kind: item.kind, content: item.content,
      due: item.due, timing: item.timing, rowId: item.rowId, sourceEventId: item.sourceEventId, who: item.who, createdAt: item.createdAt });
  }
  state?.order?.forEach((id: string, i: number) => order.set(id, i));
  if (state?.merged) {
    for (const id of Object.keys(state.merged)) {
      if (!records.has(id)) continue;
      for (const other of state.merged[id].ids) {
        if (id !== other) merged.set(other, id);
      }
    }
  }
  records.forEach((_item: StoredItem, key: string) => writer.id('memory_items', key));
  records.forEach((item: StoredItem, key: string) => {
    const created = item.createdAt || dayAt(item.day);
    const complete = done.has(key);
    const dismissed = ignored.has(key) || (hidden.has(key) && !merged.has(key));
    const active = !state?.seeded || accepted.has(key) || manual.has(key);
    const status = dismissed ? 'Ignored' : (complete ? 'Done' : (active ? 'Accepted' : 'Pending'));
    const v: Record<string, Object> = {
      'id': writer.id('memory_items', key), 'category': item.category, 'content': item.content, 'createdAt': created,
      'origin': manual.has(key) ? manualEntries.get(key)?.origin || 'typed' : 'digest', 'status': status, 'strongReminder': strong.has(key) ? 1 : 0
    };
    const time = item.timing;
    if (time?.noMerge) v['noMerge'] = 1;
    if (time?.uncertain) v['attributionUncertain'] = 1;
    if (complete && !dismissed) {
      const finished = state?.doneAt?.[key];
      v['doneAt'] = time && time.doneAt && finished === time.doneDay ? time.doneAt : (finished ? dayAt(finished) : created);
      v['statusChangedAt'] = v['doneAt'];
    } else if (status !== 'Pending') {
      v['statusChangedAt'] = created;
    }
    if (time && status === time.status && time.statusAt && (!complete || v['doneAt'] === time.doneAt)) {
      v['statusChangedAt'] = time.statusAt;
    }
    putIf(v, 'sortOrder', order.get(key));
    putIf(v, 'kind', item.kind);
    putIf(v, 'who', item.who);
    putIf(v, 'sourceText', manualEntries.get(key)?.sourceText);
    const match = time && time.display === item.due ? time : undefined;
    putIf(v, 'dueText', match ? match.text : item.due);
    const due = match ? match.at : dueMillis(item.due || '');
    if (due) v['dueAt'] = due;
    const parent = writer.lookup('memory_items', merged.get(key));
    if (parent) v['mergedInto'] = parent;
    const line = writer.lookup('transcript_lines', item.rowId);
    if (line && item.rowId) {
      v['lineId'] = line;
      putIf(v, 'eventId', links.eventByLine.get(item.rowId));
    }
    if (item.sourceEventId) putIf(v, 'eventId', links.restoredEvents.get(item.sourceEventId));
    const hint = state?.doneHints?.[key];
    if (hint?.startsWith('line:')) putIf(v, 'doneHintLineId', links.lines.get(hint.substring(5)));
    writer.add('memory_items', v);
  });
}
