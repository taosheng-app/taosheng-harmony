import { fileIo } from '@kit.CoreFileKit';
import { RecordStream } from './RecordStream';
import { NativeSnapshot } from './NativeSnapshot';
import { VolumeWriter } from './VolumeWriter';
import { RowStore } from './VolumeRows';
import { Values } from './VolumeSchema';

// 仅迁移已经产生的记录、应用名称和缺口。拉取游标与授权属于原手机。
const ARCHIVES: Record<string, string> = {
  'screen_events': 'events.jsonl',
  'screen_app_names': 'apps.jsonl',
  'screen_coverage_gaps': 'gaps.jsonl'
};

export async function restoreScreenHistory(store: RowStore, out: string): Promise<void> {
  const dir = out + '/screen-time';
  for (const table of Object.keys(ARCHIVES)) {
    if (!store.count(table)) continue;
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    const file = new RecordStream(dir + '/' + ARCHIVES[table]);
    await store.visit(table, (row: Values) => file.add(row));
    file.flush();
  }
}

export async function exportScreenHistory(data: NativeSnapshot, writer: VolumeWriter): Promise<void> {
  for (const table of Object.keys(ARCHIVES)) {
    await data.visit<Values>('screen-time/' + ARCHIVES[table], (row: Values) => writer.add(table, row));
  }
}
