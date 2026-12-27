import { util } from '@kit.ArkTS';
import { PersonMeta, SpeakerFile } from '../Voiceprint';
import { VolumeWriter } from './VolumeWriter';
import { Values, recordOf } from './VolumeSchema';
import { NativeSnapshot } from './NativeSnapshot';
import { RowStore } from './VolumeRows';
import { intOf, txt, writeNative } from './RestoreValues';

// 两端使用相同 CAM++ 模型。线上的 BLOB 是 192 个小端 float32。
const DIMENSION = 192;

function encode(values: number[]): Values {
  if (values.length !== DIMENSION) throw new Error('Unexpected speaker dimension');
  const data = new ArrayBuffer(DIMENSION * 4);
  const view = new DataView(data);
  for (let i = 0; i < values.length; i++) {
    view.setFloat32(i * 4, values[i], true);
    if (!Number.isFinite(values[i]) || !Number.isFinite(view.getFloat32(i * 4, true))) {
      throw new Error('Invalid speaker sample');
    }
  }
  const result: Record<string, Object> = {
    'blob': new util.Base64Helper().encodeToStringSync(new Uint8Array(data))
  };
  return result;
}

function decode(value: Object): number[] {
  const b64 = recordOf(value)['blob'] as string;
  if (!b64 || b64.length !== 1024) throw new Error('Invalid speaker data');
  const bytes = new util.Base64Helper().decodeSync(b64);
  if (bytes.length !== DIMENSION * 4) throw new Error('Unexpected speaker dimension');
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const vector: number[] = [];
  for (let i = 0; i < DIMENSION; i++) {
    const v = view.getFloat32(i * 4, true);
    if (!Number.isFinite(v)) throw new Error('Invalid speaker sample');
    vector.push(v);
  }
  return vector;
}

function origin(value: string | undefined): string {
  if (value === 'enroll' || value === 'line') return value;
  return 'legacy';
}

export function exportSpeakers(data: NativeSnapshot, writer: VolumeWriter, encrypted: boolean): void {
  const doc = data.json<SpeakerFile>('voiceprint/speakers.json');
  if (!doc) return;
  for (let i = 0; i < doc.names.length; i++) {
    const name = doc.names[i];
    const meta = doc.people?.find((p: PersonMeta) => p.name === name);
    const pid = name === '我' ? 0 : writer.id('speaker-name', name);
    if (pid) {
      writer.add('voiceprint_people', { 'id': pid, 'name': name, 'createdAt': meta?.createdAt ?? 0 });
    }
    if (!encrypted) continue;
    const samples = doc.vectors[i];
    const total = Math.round((doc.seconds?.[i] ?? samples.length * 2) * 1000);
    for (let j = 0; j < samples.length; j++) {
      const source = doc.sources?.[i]?.[j];
      if (source === 'auto' || source === 'line-review') continue;
      const duration = Math.floor((j + 1) * total / samples.length) - Math.floor(j * total / samples.length);
      writer.add('voiceprint_samples', {
        'id': writer.id('voiceprint_samples', i + '-' + j), 'personId': pid,
        'source': origin(source), 'createdAt': doc.createdAt?.[i]?.[j] ?? meta?.createdAt ?? 0,
        'durationMillis': duration, 'vector': encode(samples[j])
      });
    }
  }
}

export function restoreSpeakers(outDir: string, store: RowStore, names: Map<string, string>): number {
  const people: PersonMeta[] = [];
  const labels: string[] = [];
  const vectors: number[][][] = [];
  const seconds: number[] = [];
  const sources: string[][] = [];
  const created: number[][] = [];
  const registered = new Map<string, number>();
  for (const person of store.list('voiceprint_people')) {
    registered.set(txt(person['id']), intOf(person['createdAt']));
  }
  const grouped = new Map<string, Values[]>();
  for (const sample of store.list('voiceprint_samples')) {
    const source = txt(sample['source']);
    if (source === 'auto' || source === 'line-review') continue;
    const id = txt(sample['personId']);
    if (id !== '0' && !names.has(id)) continue;
    const group = grouped.get(id) ?? [];
    group.push(sample);
    grouped.set(id, group);
  }
  if (!grouped.size) return 0;
  // “我”使用隐含 id 0。保留其他已命名但尚未积累样本的人。
  for (const id of registered.keys()) {
    if (!grouped.has(id)) grouped.set(id, []);
  }
  let count = 0;
  grouped.forEach((samples: Values[], id: string) => {
    const name = id === '0' ? '我' : names.get(id) ?? '';
    if (!name || labels.includes(name)) throw new Error('Invalid speaker name');
    people.push({ id: Number(id), name: name, createdAt: registered.get(id) ?? 0 });
    labels.push(name);
    vectors.push(samples.map((r: Values) => decode(r['vector'])));
    sources.push(samples.map((r: Values) => origin(txt(r['source']))));
    created.push(samples.map((r: Values) => intOf(r['createdAt'])));
    let duration = 0;
    for (const row of samples) duration += intOf(row['durationMillis']);
    seconds.push(duration > 0 ? duration / 1000 : samples.length);
    count += samples.length;
  });
  const doc: SpeakerFile = {
    people: people, names: labels, vectors: vectors, seconds: seconds, sources: sources, createdAt: created
  };
  writeNative(outDir, 'voiceprint/speakers.json', JSON.stringify(doc));
  return count;
}
