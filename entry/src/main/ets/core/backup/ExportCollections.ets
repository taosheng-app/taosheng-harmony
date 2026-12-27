import { exportCard } from './SkillRows';
import { TopicRec } from '../Topic';
import { MarkRec } from '../Marks';
import { ThingRow, ThingRec } from '../Things';
import { NativeSnapshot, putIf } from './NativeSnapshot';
import { VolumeWriter } from './VolumeWriter';
import { MemoryLinks } from './ExportMemories';
import { volumeDate } from './VolumeSchema';

function exportThings(data: NativeSnapshot, writer: VolumeWriter): void {
  const records = data.list<ThingRec>('things.json', 'records');
  for (const thing of data.list<ThingRow>('things.json', 'things')) {
    writer.add('things', {
      'id': writer.id('things', thing.id), 'name': thing.name, 'owner': thing.owner,
      'aliasesJson': JSON.stringify(thing.aliases || []), 'createdAt': thing.createdAt, 'updatedAt': thing.updatedAt,
      'deleted': thing.deleted ? 1 : 0
    });
  }
  for (const record of records) {
    const v: Record<string, Object> = {
      'id': writer.id('thing_records', record.id), 'name': record.name, 'action': record.action, 'owner': record.owner,
      'at': record.at, 'status': record.status, 'origin': record.origin, 'explicit': record.explicit ? 1 : 0,
      'createdAt': record.createdAt, 'aliasesJson': JSON.stringify(record.aliases || [])
    };
    const thing = writer.lookup('things', record.thingId);
    const same = writer.lookup('things', record.sameAsId);
    const line = writer.lookup('transcript_lines', record.sourceLineId);
    if (thing) v['thingId'] = thing;
    if (same) v['sameAsId'] = same;
    if (line) v['sourceLineId'] = line;
    if (record.acceptedAt) v['acceptedAt'] = record.acceptedAt;
    putIf(v, 'place', record.place);
    putIf(v, 'who', record.who);
    putIf(v, 'sourceText', record.sourceText);
    writer.add('thing_records', v);
  }
}

function exportTopicCard(t: TopicRec, id: number, writer: VolumeWriter): number {
  const card = writer.id('skill_cards', 'topic:' + id);
  const start = t.spans[0]?.startAt || t.createdAt;
  const fields: Record<string, Object>[] = [];
  const values: Record<string, Object> = {};
  for (const section of t.sections || []) {
    if (!/^[a-zA-Z][a-zA-Z0-9_]*$/.test(section.key) || section.key === 'constructor') continue;
    const field: Record<string, Object> = {
      'key': section.key, 'label': section.label, 'type': section.kind === 'check' ? 'Checklist' : (section.kind === 'bullets' ? 'Bullets' : 'Paragraph'),
      'hint': '', 'required': section.required || false
    };
    fields.push(field);
    const value: Record<string, Object> = {
      'text': section.text, 'items': section.items || [], 'checked': [], 'quotes': []
    };
    values[section.key] = value;
  }
  writer.add('skill_cards', {
    'id': card, 'skillId': 'topic_' + t.kind.toLowerCase(), 'skillName': t.name || t.kind, 'skillVersion': 1,
    'icon': 'meeting', 'date': Date.parse(volumeDate(start)) / 86400000, 'entity': 'topic:' + id,
    'at': start, 'endAt': t.spans[t.spans.length - 1]?.endAt || start, 'title': t.name || t.kind,
    'summary': t.summary || '', 'fieldsJson': JSON.stringify(fields), 'valuesJson': JSON.stringify(values),
    'evidenceJson': '[]', 'aliasesJson': '[]', 'generatedAt': t.spans[t.spans.length - 1]?.endAt || start, 'manual': 1
  });
  return card;
}

export function exportCollections(data: NativeSnapshot, writer: VolumeWriter, links: MemoryLinks): void {
  exportThings(data, writer);
  const topicMarks = new Map<number, number>();
  for (const t of data.list<TopicRec>('topics.json', 'list')) {
    const id = writer.id('topics', String(t.id));
    // A running session belongs to the device that captured it.
    const active = ['Running', 'Paused', 'Summarizing'].includes(t.status);
    const v: Record<string, Object> = {
      'id': id, 'kind': t.kind, 'name': t.name, 'status': active ? 'Ended' : t.status,
      'createdAt': t.createdAt, 'revision': t.revision || 0, 'quietOverride': 0,
      'retainedItemIds': '[]', 'starred': t.starred ? 1 : 0, 'sources': ',0,'
    };
    if (t.plannedStartAt) v['plannedStartAt'] = t.plannedStartAt;
    if (t.plannedEndAt) v['plannedEndAt'] = t.plannedEndAt;
    if (t.repeatMask) v['repeatRule'] = t.repeatMask;
    if (t.endingNotifiedAt) v['endingNotifiedAt'] = t.endingNotifiedAt;
    if (t.quietNotifiedAfter) v['quietNotifiedAfter'] = t.quietNotifiedAfter;
    putIf(v, 'eventId', links.topics.get(t.id));
    if (t.sourceCard && t.sourceSummary === t.summary) {
      v['cardId'] = exportCard(t.sourceCard, writer, 'topic:' + id, 'topic:' + id);
    } else if (t.summary || t.sections?.length) {
      v['cardId'] = exportTopicCard(t, id, writer);
    }
    writer.add('topics', v);
    for (let i = 0; i < t.spans.length; i++) {
      const span = t.spans[i];
      writer.add('topic_spans', {
        'id': writer.id('topic_spans', id + ':' + i), 'topicId': id, 'startAt': span.startAt,
        'endAt': span.endAt || Math.max(span.startAt, Date.now())
      });
    }
    for (let i = 0; i < t.marks.length; i++) {
      const mark = t.marks[i];
      const ref = writer.id('topic_marks', id + ':' + i);
      writer.add('topic_marks', { 'id': ref, 'topicId': id, 'at': mark.at });
      topicMarks.set(mark.at, ref);
    }
  }
  for (const mark of data.list<MarkRec>('marks.json', 'list')) {
    const v: Record<string, Object> = {
      'id': writer.id('marks', String(mark.id)), 'at': mark.at, 'beforeMillis': mark.beforeMs,
      'afterMillis': mark.afterMs, 'source': mark.source, 'createdAt': mark.createdAt
    };
    putIf(v, 'label', mark.label);
    if (mark.source === 'Topic' && topicMarks.has(mark.at)) {
      putIf(v, 'topicMarkId', topicMarks.get(mark.at));
      topicMarks.delete(mark.at);
    }
    writer.add('marks', v);
  }
}
