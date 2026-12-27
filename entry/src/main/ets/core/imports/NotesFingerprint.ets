import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { ImportEntry } from './ImportRules';
import { TranscriptRow } from '../SegmentStore';

export function notesFingerprint(records: ImportEntry[], rows: TranscriptRow[]): string {
  const md = cryptoFramework.createMd('SHA256');
  const data: string[] = records.map((r: ImportEntry): string => r.id + ':' + r.kind);
  for (const row of rows) {
    data.push(JSON.stringify([row.id, row.startMs, row.durMs, row.text, row.spkName, row.speaker, row.spkTag]));
  }
  md.updateSync({ data: util.TextEncoder.create('utf-8').encodeInto(JSON.stringify(data)) });
  return Array.from(md.digestSync().data).join('.');
}
