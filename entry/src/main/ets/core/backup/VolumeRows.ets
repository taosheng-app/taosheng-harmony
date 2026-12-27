import { fileIo } from '@kit.CoreFileKit';
import { Slicer } from '../Coop';
import { RecordStream } from './RecordStream';
import { Values, parseVolumeRow, volumeKey } from './VolumeSchema';

export class RowStore {
  tables: Map<string, Map<string, Values>> = new Map<string, Map<string, Values>>();

  private streams = new Map<string, RecordStream>();
  private streamedIds = new Map<string, Set<number>>();

  constructor(work: string = '') {
    if (!work) return;
    for (const table of ['env_sounds', 'screen_events']) {
      this.streams.set(table, new RecordStream(work + '/' + table + '.jsonl'));
      this.streamedIds.set(table, new Set<number>());
    }
  }

  async visit(table: string, accept: (v: Values, index: number) => void): Promise<void> {
    const stream = this.streams.get(table);
    if (stream) {
      stream.flush();
      await RecordStream.visit<Values>(stream.path, accept);
    } else {
      this.list(table).forEach(accept);
    }
  }

  add(table: string, v: Values): void {
    const stream = this.streams.get(table);
    if (stream) {
      const id = (table === 'env_sounds' ? v['segmentId'] : v['id']) as number;
      const keys = this.streamedIds.get(table) as Set<number>;
      if (keys.has(id)) throw new Error('Duplicate backup record');
      keys.add(id);
      stream.add(v);
      return;
    }
    let rows = this.tables.get(table);
    if (!rows) {
      rows = new Map<string, Values>();
      this.tables.set(table, rows);
    }
    const key = volumeKey(table, v);
    if (rows.has(key)) throw new Error('Duplicate backup record');
    rows.set(key, v);
  }

  get(table: string, id: Object): Values | undefined {
    return this.tables.get(table)?.get(JSON.stringify([id]));
  }

  list(table: string): Values[] {
    const result: Values[] = [];
    this.tables.get(table)?.forEach((v: Values) => result.push(v));
    return result;
  }

  count(table: string): number {
    return this.streamedIds.get(table)?.size ?? this.tables.get(table)?.size ?? 0;
  }

  async load(path: string, global: boolean): Promise<void> {
    if (!fileIo.statSync(path).size) return;
    const lines = fileIo.readLinesSync(path);
    const slicer = new Slicer();
    let i = 0;
    while (true) {
      const line = lines.next();
      if (line.done) break;
      try {
        const row = parseVolumeRow(line.value, global);
        this.add(row.table, row.values);
      } catch (_) {
        // A JSON parse error can contain transcript text. Keep only the row number.
        throw new Error(`Invalid backup row ${i + 1}`);
      }
      if (++i % 100 === 0) await slicer.step();
    }
  }

  private verifyLink(table: string, key: string, parent: string): void {
    this.tables.get(table)?.forEach((row: Values) => {
      const id = row[key];
      if (id !== undefined && id !== null && !this.get(parent, id)) {
        throw new Error(`Missing ${parent} in backup`);
      }
    });
  }

  verifyLinks(): void {
    this.verifyLink('topic_spans', 'topicId', 'topics');
    this.verifyLink('topic_marks', 'topicId', 'topics');
    this.verifyLink('segments', 'importRecordId', 'import_records');
    this.verifyLink('transcript_lines', 'segmentId', 'segments');
    this.verifyLink('memory_items', 'eventId', 'memory_events');
    this.verifyLink('ask_messages', 'conversationId', 'ask_conversations');
    this.streamedIds.get('env_sounds')?.forEach((id: number) => {
      if (!this.get('segments', id)) throw new Error('Missing segments in backup');
    });
    this.verifyLink('env_sounds', 'segmentId', 'segments');
    this.verifyLink('night_events', 'nightId', 'nights');
    this.verifyLink('night_clips', 'nightId', 'nights');
    this.verifyLink('night_envelope', 'nightId', 'nights');
    this.verifyLink('night_feedback', 'nightId', 'nights');
    this.verifyLink('night_dreams', 'nightId', 'nights');
    this.verifyLink('voiceprint_others', 'segmentId', 'segments');
    this.verifyLink('night_tag_links', 'nightId', 'nights');
    this.verifyLink('night_tag_links', 'tagId', 'night_tags');
  }
}
