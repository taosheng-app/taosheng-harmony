import { fileIo } from '@kit.CoreFileKit';
import { RecordStream } from './RecordStream';
import { NativeSnapshot } from './NativeSnapshot';
import { VolumeWriter } from './VolumeWriter';
import { RowStore } from './VolumeRows';
import { Values } from './VolumeSchema';
import { writeVolumeText } from './VolumeFiles';

const ARCHIVES: Record<string, string> = {
  'screen_app_names': 'apps.jsonl',
  'screen_coverage_gaps': 'gaps.jsonl'
};

export interface ScreenBounds {
  first: number;
  last: number;
  through: number;
}

export function screenShard(at: number): string {
  return new Date(at).toISOString().slice(0, 10) + '.jsonl';
}

// UTC buckets keep a change of local time zone from hiding a midnight session.
// Preserve historical coverage only. No access grant or active sync cursor is restored.
export async function restoreScreenHistory(store: RowStore, out: string): Promise<void> {
  const dir = out + '/screen-time';
  if (store.count('screen_events')) {
    fileIo.mkdirSync(dir + '/events', true);
    const files = new Map<string, RecordStream>();
    let first = Number.MAX_SAFE_INTEGER;
    let last = 0;
    let current: RecordStream | undefined = undefined;
    let key = '';
    await store.visit('screen_events', (row: Values) => {
      const at = row['at'] as number;
      if (!Number.isSafeInteger(at) || at <= 0) throw new Error('Invalid screen time');
      first = Math.min(first, at);
      last = Math.max(last, at);
      const name = screenShard(at);
      if (!current || key !== name) {
        if (current) current.flush();
        current = files.get(name) ?? new RecordStream(dir + '/events/' + name);
        files.set(name, current);
        key = name;
      }
      current.add(row);
    });
    files.forEach((file: RecordStream) => file.flush());
    const state = store.get('screen_pull_state', 'screen');
    const at = state ? Number(state['coveredUntil']) : 0;
    const through = Number.isSafeInteger(at) && at > last && at - last <= 86400000 ? at : last;
    const bounds: ScreenBounds = { first: first, last: last, through: through };
    writeVolumeText(dir + '/bounds.json', JSON.stringify(bounds));
  }
  for (const table of Object.keys(ARCHIVES)) {
    if (!store.count(table)) continue;
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    const file = new RecordStream(dir + '/' + ARCHIVES[table]);
    await store.visit(table, (row: Values) => file.add(row));
    file.flush();
  }
}

export async function exportScreenHistory(data: NativeSnapshot, writer: VolumeWriter): Promise<void> {
  const files = data.names('screen-time/events').filter((name: string) => /^\d{4}-\d\d-\d\d\.jsonl$/.test(name));
  if (files.length) {
    for (const name of files.sort()) {
      await data.visit<Values>('screen-time/events/' + name, (row: Values) => writer.add('screen_events', row));
    }
  } else {
    await data.visit<Values>('screen-time/events.jsonl', (row: Values) => writer.add('screen_events', row));
  }
  for (const table of Object.keys(ARCHIVES)) {
    await data.visit<Values>('screen-time/' + ARCHIVES[table], (row: Values) => writer.add(table, row));
  }
}
