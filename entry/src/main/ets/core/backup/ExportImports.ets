import { ImportEntry, ownsSegment, validateId } from '../imports/ImportRules';
import { SavedNotes } from '../imports/ImportRecords';
import { notesFingerprint } from '../imports/NotesFingerprint';
import { TranscriptRow } from '../SegmentStore';
import { NativeSnapshot } from './NativeSnapshot';
import { Values, volumeDate } from './VolumeSchema';
import { exportCard } from './SkillRows';
import { VolumeWriter } from './VolumeWriter';

function notesCard(writer: VolumeWriter, entry: ImportEntry, notes: SavedNotes, recordId: number): number {
  if (notes.sourceCard && (notes.sourceCard.summary === notes.summary || notes.sourceCard.deletedAt)) {
    return exportCard(notes.sourceCard, writer, 'notes:' + entry.id, 'import:' + recordId);
  }
  const id = writer.id('skill_cards', 'notes:' + entry.id);
  const field: Record<string, Object> = { 'key': 'notes', 'label': '纪要', 'type': 'Paragraph', 'hint': '', 'required': false };
  const content: Record<string, Object> = { 'text': notes.summary, 'items': [], 'quotes': [], 'checked': [] };
  const values: Record<string, Object> = { 'notes': content };
  writer.add('skill_cards', {
    'id': id, 'skillId': 'import_' + entry.kind, 'skillName': '录音纪要', 'skillVersion': 1, 'icon': 'mic',
    'date': Date.parse(volumeDate(entry.startMs)) / 86400000, 'entity': 'import:' + recordId,
    'at': entry.startMs, 'endAt': Math.round(entry.startMs + entry.durationMs), 'title': entry.title,
    'summary': notes.summary, 'fieldsJson': JSON.stringify([field]), 'valuesJson': JSON.stringify(values),
    'evidenceJson': '[]', 'aliasesJson': '[]', 'generatedAt': notes.at, 'manual': 1
  });
  return id;
}

export class ExportImports {
  private entries: ImportEntry[];
  private groups = new Map<string, ImportEntry[]>();
  private lines = new Map<string, TranscriptRow[]>();
  private groupIds = new Map<string, string>();

  constructor(data: NativeSnapshot, writer: VolumeWriter) {
    this.entries = data.list<ImportEntry>('import-library.json', 'records');
    for (const entry of this.entries) {
      validateId(entry.id);
      const group = entry.groupId || entry.id;
      validateId(group);
      if (entry.state !== 'imported' || !/^[a-f0-9]{64}$/i.test(entry.fingerprint)) {
        throw new Error('Invalid archived import');
      }
      writer.id('import_records', entry.id);
      this.groupIds.set(entry.id, group);
      const members = this.groups.get(group) || [];
      members.push(entry);
      this.groups.set(group, members);
      if (data.exists('import-notes/' + group + '.json')) this.lines.set(group, []);
    }
  }

  track(row: TranscriptRow): void {
    if (!row.importId || !row.text || !ownsSegment(row.id, row.importId)) return;
    const group = this.groupIds.get(row.importId);
    if (group) this.lines.get(group)?.push(row);
  }

  finish(data: NativeSnapshot, writer: VolumeWriter): void {
    const keys = new Set<string>();
    const cards = new Map<string, number>();
    this.lines.forEach((rows: TranscriptRow[], group: string) => {
      const entries = this.groups.get(group);
      if (!entries?.length) return;
      const notes = data.json<SavedNotes>('import-notes/' + group + '.json');
      entries.sort((a: ImportEntry, b: ImportEntry) => a.startMs - b.startMs);
      rows.sort((a: TranscriptRow, b: TranscriptRow) => a.startMs - b.startMs);
      if (notes && (notes.summary || notes.sourceCard) && notes.fingerprint === notesFingerprint(entries, rows)) {
        const first = entries[0];
        cards.set(first.id, notesCard(writer, first, notes, writer.id('import_records', first.id)));
      }
    });
    for (const entry of this.entries) {
      const id = writer.id('import_records', entry.id);
      const row: Record<string, Object> = {
        'id': id, 'pendingId': 'hmos-' + entry.id + '-' + (entry.groupId || entry.id), 'fileName': entry.title,
        'kind': entry.kind.charAt(0).toUpperCase() + entry.kind.slice(1), 'startAt': entry.startMs,
        'endAt': Math.round(entry.startMs + entry.durationMs), 'byChannel': entry.sourceByChannel ? 1 : 0,
        'status': entry.sourceFailed ? 'Failed' : 'Done', 'ingestComplete': 1,
        'revision': entry.sourceRevision || 0, 'summaryRequested': 0, 'speakersReady': 1, 'importedAt': entry.received,
        'startEstimated': entry.timeOrigin === 'received' ? 1 : 0, 'deviceRecording': 0
      };
      const card = cards.get(entry.id);
      if (card) row['cardId'] = card;
      writer.add('import_records', row);
      const fingerprints: string[] = [];
      if (entry.androidFingerprint) fingerprints.push(entry.androidFingerprint);
      if (!entry.fromAndroid || !entry.androidFingerprint) fingerprints.push('hmos:' + entry.fingerprint);
      for (const key of fingerprints) {
        if (keys.has(key)) continue;
        keys.add(key);
        writer.add('import_fingerprints', { 'fingerprint': key, 'seenAt': entry.received, 'importRecordId': id });
      }
    }
  }
}
