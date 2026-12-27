import { RowStore } from './VolumeRows';
import { VolumeWriter } from './VolumeWriter';
import { Values } from './VolumeSchema';
import { NativeSnapshot, putIf } from './NativeSnapshot';
import { RecordStream } from './RecordStream';
import { intOf, txt } from './RestoreValues';
import { Slicer } from '../Coop';

const SEGMENTS = 'quiet-segments.jsonl';
const LISTING = 'recording-history.jsonl';
const FINISHED = ['Done', 'Empty', 'SkippedPlayback', 'SkippedEnv'];

// 没有原话和环境音的已结束时段仍属于历史，例如跳过播放的时段。
// 仅保留时间和判断结果。原始文件、错误详情和等待重试的工作留在原设备。
export async function restoreQuietSegments(out: string, store: RowStore, attached: Set<number>): Promise<void> {
  const history = new RecordStream(out + '/' + SEGMENTS);
  const slicer = new Slicer();
  let count = 0;
  for (const segment of store.list('segments')) {
    if (attached.has(intOf(segment['id'])) || !FINISHED.includes(txt(segment['status']))) continue;
    const row: Record<string, Object> = {
      'startAt': segment['startAt'], 'endAt': segment['endAt'], 'status': segment['status'],
      'playbackMillis': intOf(segment['playbackMillis'])
    };
    history.add(row);
    if (++count % 100 === 0) await slicer.step();
  }
  history.flush();
}

export async function restoreRecordingHistory(out: string, store: RowStore, entries: Map<number, string>): Promise<void> {
  const history = new RecordStream(out + '/' + LISTING);
  await store.visit('folder_recordings', (record: Values) => {
    // 原设备的文件 URI、授权目录和自动导入凭据不能迁移。
    const item: Record<string, Object> = {
      'fileName': txt(record['fileName']), 'kind': txt(record['kind']), 'size': intOf(record['size']),
      'modified': intOf(record['modified']), 'startAt': intOf(record['startAt']), 'createdAt': intOf(record['createdAt']),
      'durationMillis': intOf(record['durationMillis'])
    };
    for (const key of ['fingerprint', 'number', 'partyName', 'direction']) {
      if (typeof record[key] === 'string' && record[key]) item[key] = record[key];
    }
    putIf(item, 'sourceImport', entries.get(intOf(record['importRecordId'])));
    history.add(item);
  });
  history.flush();
}

export async function exportRecordingHistory(data: NativeSnapshot, writer: VolumeWriter): Promise<void> {
  await data.visit<Values>(SEGMENTS, (r: Values, index: number) => {
    const status = txt(r['status']);
    if (!FINISHED.includes(status)) throw new Error('Invalid segment status');
    const id = writer.id('segments', 'quiet:' + index);
    writer.add('segments', {
      'id': id, 'path': 'harmony-' + id + '.wav', 'startAt': r['startAt'], 'endAt': r['endAt'], 'sourceId': 'mic',
      'status': status, 'playbackMillis': intOf(r['playbackMillis']), 'completedAt': r['endAt'],
      'voiceprintProcessedAt': r['endAt']
    });
  });
  await data.visit<Values>(LISTING, (record: Values, index: number) => {
    const id = writer.id('folder_recordings', 'history:' + index);
    const imported = writer.lookup('import_records', txt(record['sourceImport']));
    const item: Record<string, Object> = {
      'id': id, 'folderId': 'history', 'documentUri': 'resound-history:' + id, 'notified': 1,
      'fileName': record['fileName'], 'kind': record['kind'], 'size': record['size'], 'modified': record['modified'],
      'startAt': record['startAt'], 'createdAt': record['createdAt'], 'durationMillis': record['durationMillis'],
      'state': imported ? 'Imported' : 'Listed', 'backfill': 0
    };
    if (imported) item['importRecordId'] = imported;
    for (const key of ['fingerprint', 'number', 'partyName', 'direction']) putIf(item, key, record[key]);
    writer.add('folder_recordings', item);
  });
}
