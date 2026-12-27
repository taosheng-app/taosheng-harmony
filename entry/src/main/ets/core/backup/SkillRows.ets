import { SkillCard, SkillRunRec, SkillFieldDef, SkillValue } from '../Skills';
import { TopicSection } from '../Topic';
import { Values, recordOf } from './VolumeSchema';
import { NativeSnapshot, putIf } from './NativeSnapshot';
import { VolumeWriter } from './VolumeWriter';
import { boolOf, intOf, txt, normalDay } from './RestoreValues';

function encodeValues(source: Record<string, SkillValue>, writer: VolumeWriter): string {
  const out: Record<string, Object> = {};
  for (const key of Object.keys(source)) {
    const v = source[key];
    const quotes: Values[] = [];
    for (const quote of v.quotes || []) {
      const rec: Record<string, Object> = { 'speaker': quote.speaker, 'at': quote.at, 'text': quote.text };
      const id = writer.lookup('transcript_lines', quote.lineId);
      if (id) rec['lineId'] = id;
      quotes.push(rec);
    }
    const value: Record<string, Object> = { 'quotes': quotes, 'items': v.items || [], 'checked': v.checked || [] };
    putIf(value, 'text', v.text);
    putIf(value, 'number', v.number);
    putIf(value, 'unit', v.unit);
    putIf(value, 'rating', v.rating);
    putIf(value, 'sections', v.sections);
    out[key] = value;
  }
  return JSON.stringify(out);
}

export function exportCard(card: SkillCard, writer: VolumeWriter, key: string, entity: string = ''): number {
  const id = writer.id('skill_cards', key);
  const refs: number[] = [];
  for (const source of card.evidenceLineIds || []) {
    const id = writer.lookup('transcript_lines', source);
    if (id) refs.push(id);
  }
  const row: Record<string, Object> = {
    'id': id, 'skillId': card.skillId, 'skillName': card.skillName,
    'skillVersion': card.skillVersion || 1, 'icon': card.icon, 'date': Date.parse(card.date) / 86400000, 'entity': entity || card.entity || '',
    'at': card.at, 'title': card.title, 'summary': card.summary, 'fieldsJson': JSON.stringify(card.fields),
    'valuesJson': encodeValues(card.originalValues || card.values, writer), 'evidenceJson': JSON.stringify(refs),
    'generatedAt': card.generatedAt, 'manual': card.manual ? 1 : 0, 'aliasesJson': JSON.stringify(card.aliases || [])
  };
  if (card.edited) row['editedValuesJson'] = encodeValues(card.values, writer);
  if (card.endAt) row['endAt'] = card.endAt;
  if (card.deletedAt) row['deletedAt'] = card.deletedAt;
  writer.add('skill_cards', row);
  return id;
}

export function exportSkillRows(data: NativeSnapshot, writer: VolumeWriter): void {
  for (const card of data.list<SkillCard>('skills/cards.json', 'cards')) {
    exportCard(card, writer, 'skill:' + card.id);
  }
  for (const run of data.list<SkillRunRec>('skills/runs.json', 'runs')) {
    writer.add('skill_runs', {
      'id': writer.id('skill_runs', run.id), 'skillId': run.skillId, 'date': Date.parse(run.date) / 86400000,
      'at': run.at, 'ok': run.result === 'failed' ? 0 : 1, 'result': run.detail || run.result, 'tokens': run.tokens || 0,
      'kind': run.trigger, 'retryable': 0, 'purpose': 'skill:' + run.skillId
    });
  }
}

function decodeValues(raw: string, lines: Map<string, Values>): Values {
  const values = recordOf(JSON.parse(raw) as Object);
  for (const key of Object.keys(values)) {
    const value = recordOf(values[key]);
    const quotes = value['quotes'];
    if (!Array.isArray(quotes)) continue;
    for (const quote of quotes as Values[]) {
      quote['lineId'] = txt(lines.get(txt(quote['lineId']))?.['id']);
    }
  }
  return values;
}

export function restoreCard(row: Values, lines: Map<string, Values>): SkillCard {
  const card: Record<string, Object> = {
    'id': txt(row['id']), 'skillId': txt(row['skillId']), 'skillName': txt(row['skillName']),
    'skillVersion': intOf(row['skillVersion'], 1), 'icon': txt(row['icon']), 'date': normalDay(row['date']),
    'at': intOf(row['at']), 'endAt': intOf(row['endAt']), 'entity': txt(row['entity']),
    'title': txt(row['title']), 'summary': txt(row['summary']), 'generatedAt': intOf(row['generatedAt']),
    'manual': boolOf(row['manual']), 'aliases': JSON.parse(txt(row['aliasesJson']) || '[]') as string[]
  };
  const fields = JSON.parse(txt(row['fieldsJson'], '[]')) as SkillFieldDef[];
  if (!Array.isArray(fields)) throw new Error('Invalid card fields');
  card['fields'] = fields;
  card['values'] = decodeValues(txt(row['valuesJson'], '{}'), lines);
  const edit = txt(row['editedValuesJson']);
  card['edited'] = !!edit;
  if (edit) {
    card['originalValues'] = card['values'];
    card['values'] = decodeValues(edit, lines);
  }
  const refs: string[] = [];
  const ids = JSON.parse(txt(row['evidenceJson'], '[]')) as number[];
  for (const id of ids) {
    const local = txt(lines.get(txt(id))?.['id']);
    if (local) refs.push(local);
  }
  card['evidenceLineIds'] = refs;
  card['phoneNotificationPending'] = false;
  card['deletedAt'] = intOf(row['deletedAt']);
  return card as Object as SkillCard;
}

export function restoreSections(card: Values | undefined): TopicSection[] {
  if (!card || card['deletedAt']) return [];
  const fields = JSON.parse(txt(card['fieldsJson'], '[]')) as SkillFieldDef[];
  const data = recordOf(JSON.parse(txt(card['editedValuesJson']) || txt(card['valuesJson'], '{}')) as Object);
  const result: TopicSection[] = [];
  for (const field of fields) {
    const value = data[field.key] as SkillValue;
    if (!value) continue;
    const kind = field.type === 'Checklist' ? 'check' : (field.type === 'Bullets' ? 'bullets' : 'text');
    result.push({ key: field.key, label: field.label, kind: kind, text: value.text || '',
      items: value.items || [], required: boolOf(field.required) });
  }
  return result;
}
