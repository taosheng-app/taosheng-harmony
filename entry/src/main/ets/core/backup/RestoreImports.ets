import { fileIo } from '@kit.CoreFileKit';
import { ImportEntry, IMPORT_KINDS } from '../imports/ImportRules';
import { TranscriptRow } from '../SegmentStore';
import { notesFingerprint } from '../imports/NotesFingerprint';
import { SavedNotes } from '../imports/ImportRecords';
import { Values } from './VolumeSchema';
import { textHash, writeVolumeText } from './VolumeFiles';
import { restoreRecordingHistory } from './RecordingHistory';
import { restoreCard } from './SkillRows';
import { RowStore } from './VolumeRows';

function localDay(at: number): string {
  const d = new Date(at);
  return d.getFullYear() + '-' + (d.getMonth() + 1).toString().padStart(2, '0') + '-' + d.getDate().toString().padStart(2, '0');
}

export class RestoreImports {
  private store: RowStore;
  private imports = new Map<number, ImportEntry>();
  private notes = new Map<string, Values>();
  private lines = new Map<string, TranscriptRow[]>();

  constructor(store: RowStore) {
    this.store = store;
    const portable = new Map<number, string>();
    const native = new Map<number, string>();
    for (const saved of store.list('import_fingerprints')) {
      const owner = Number(saved['importRecordId']);
      const fp = String(saved['fingerprint']);
      if (/^[1-9]\d{0,15}:[a-f0-9]{64}$/.test(fp)) portable.set(owner, fp);
      if (/^hmos:[a-f0-9]{64}$/.test(fp)) native.set(owner, fp.slice(5));
    }
    const used = new Set<string>();
    for (const item of store.list('import_records')) {
      if (item['deviceRecording'] === 1 || item['ingestComplete'] === 0) continue;
      const key = Number(item['id']);
      const start = Number(item['startAt']);
      if (!(start > 0)) throw new Error('Missing recording time');
      const pending = String(item['pendingId']);
      const original = /^hmos-(\d{13,15})-(\d{13,15})$/.exec(pending);
      // Imported IDs live in a separate range from millisecond-based capture IDs.
      const id = original ? original[1] : String(10000000000000 + key);
      if (used.has(id) || !/^\d{13,15}$/.test(id)) throw new Error('Invalid recording id');
      used.add(id);
      const group = original ? original[2] : id;
      const kind = String(item['kind']).toLowerCase();
      const fp = portable.get(key);
      const entry: ImportEntry = {
        id: id, groupId: group, title: String(item['fileName'] || ''),
        fingerprint: native.get(key) ?? textHash('android:' + (fp ?? pending)), androidFingerprint: fp,
        sourceByChannel: item['byChannel'] === 1, sourceRevision: Number(item['revision']) || 0,
        fromAndroid: !native.has(key), sourceFailed: item['status'] === 'Failed', kind: IMPORT_KINDS.includes(kind) ? kind : 'normal',
        source: '', state: 'imported', received: Number(item['importedAt']) || start, startMs: start,
        durationMs: Math.max(0, Number(item['endAt']) - start), timeOrigin: item['startEstimated'] ? 'received' : 'manual',
        error: '', folderId: '', parts: 0, days: [], organize: false
      };
      this.imports.set(key, entry);
      const card = store.get('skill_cards', Number(item['cardId']));
      if (card) {
        this.notes.set(group, card);
        this.lines.set(group, []);
      }
    }
    for (const segment of store.list('segments')) {
      const entry = this.imports.get(Number(segment['importRecordId']));
      if (entry) entry.parts++;
    }
  }

  attach(row: Values, line: Values): void {
    const segment = this.store.get('segments', line['segmentId']);
    if (!segment) return;
    row['model'] = String(segment['asrSource'] || '');
    row['sourceSegment'] = Number(segment['id']);
    const source = String(segment['sourceId'] ?? '');
    if (source.startsWith('CardDevice:')) {
      // 安卓的旧来源可能含有设备地址，仅保留设备类别。
      const kind = source.substring('CardDevice:'.length);
      row['cardKind'] = ['sonicloud', 'dayotag', 'd3200'].includes(kind) ? kind : 'recorder';
    }
    const playback = Number(segment['playbackMillis']);
    const decision = Number(segment['playbackDigest']);
    if (Number.isSafeInteger(playback) && playback > 0) row['playbackMillis'] = playback;
    if (decision === 1 || decision === 2) row['playbackDigest'] = decision;
    row['sourceStart'] = Number(segment['startAt']);
    row['sourceEnd'] = Number(segment['endAt']);
    const entry = this.imports.get(Number(segment['importRecordId']));
    if (!entry) return;
    row['id'] = 'o_' + line['id'] + '_' + entry.id;
    row['importId'] = entry.id;
    row['importKind'] = entry.kind;
    const day = String(row['day']);
    if (!entry.days.includes(day)) entry.days.push(day);
    if (row['text']) this.lines.get(entry.groupId || entry.id)?.push(row as Object as TranscriptRow);
  }

  async write(out: string, refs: Map<string, Values>): Promise<number> {
    const keys = new Map<number, string>();
    this.imports.forEach((entry: ImportEntry, id: number) => keys.set(id, entry.id));
    await restoreRecordingHistory(out, this.store, keys);
    const entries: ImportEntry[] = [];
    this.imports.forEach((entry: ImportEntry) => {
      if (!entry.parts && !entry.fromAndroid) return;
      if (!entry.days.length) entry.days.push(localDay(entry.startMs));
      entries.push(entry);
    });
    if (!entries.length) return 0;
    entries.sort((a: ImportEntry, b: ImportEntry) => a.startMs - b.startMs);
    this.notes.forEach((card: Values, id: string) => {
      const members = entries.filter((entry: ImportEntry) => entry.groupId === id);
      const rows = this.lines.get(id);
      if (!members.length || !rows) return;
      rows.sort((a: TranscriptRow, b: TranscriptRow) => a.startMs - b.startMs);
      const notes: SavedNotes = {
        summary: card['deletedAt'] ? '' : String(card['summary'] || ''), sourceCard: restoreCard(card, refs),
        provider: '', at: Number(card['generatedAt']),
        fingerprint: notesFingerprint(members, rows)
      };
      if (notes.summary) members.forEach((entry: ImportEntry) => entry.summarizedAt = notes.at);
      if (!fileIo.accessSync(out + '/import-notes')) fileIo.mkdirSync(out + '/import-notes', true);
      writeVolumeText(out + '/import-notes/' + id + '.json', JSON.stringify(notes));
    });
    const saved: Record<string, Object> = { 'version': 1, 'records': entries };
    writeVolumeText(out + '/import-library.json', JSON.stringify(saved));
    return entries.length;
  }
}
