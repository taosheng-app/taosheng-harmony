import { Want } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { systemShare } from '@kit.ShareKit';
import { PICK_LIMIT } from '../core/AudioImport';
import { audioName, displayName } from '../core/imports/ImportRules';

const SEND_AUDIO: string = 'ohos.want.action.sendData';

export interface IncomingMedia {
  names: string[];
  skipped: number;
  sequence: number;
}

/** 只接受系统授予读取的外部文件 URI，不能把 Want 中的字符串当本机路径或网络地址。 */
export function sharedFile(uri: string, ownBundle: string): boolean {
  const parts = /^file:\/\/([A-Za-z0-9_.-]+)(\/[^?#]+)(?:\?[^#]*)?$/.exec(uri);
  if (!parts || uri.length > 4096 || !ownBundle || parts[1].startsWith('.') ||
    parts[1].toLowerCase() === ownBundle.toLowerCase() || parts[1].toLowerCase() === 'localhost') {
    return false;
  }
  try {
    const path = decodeURIComponent(parts[2]);
    return !/[\x00-\x1f\\]/.test(path) && !/(?:^|\/)\.{1,2}(?:$|\/)/.test(path) &&
      !/%(?:2e|2f|5c|00)/i.test(path) && !!displayName(uri);
  } catch (_) {
    return false;
  }
}

function supported(record: systemShare.SharedRecord): boolean {
  if (!record.utd || record.utd === 'general.file') {
    return audioName(displayName(record.uri ?? ''));
  }
  if (record.utd === 'general.audio' || record.utd === 'general.video') {
    return true;
  }
  try {
    const type = uniformTypeDescriptor.getTypeDescriptor(record.utd);
    return type.belongsTo('general.audio') || type.belongsTo('general.video');
  } catch (_) {
    return false;
  }
}

/** URI 只在本次进程内暂存。列表只暴露经清理的文件名，用户点击后才读文件。 */
export class SharedRecordings {
  private static incoming: string[] = [];
  private static skipped: number = 0;
  private static sequence: number = 0;
  private static routed: number = 0;

  static isShare(want: Want): boolean {
    return want.action === SEND_AUDIO;
  }

  static async receive(want: Want, ownBundle: string): Promise<void> {
    if (!SharedRecordings.isShare(want)) {
      return;
    }
    try {
      const data = await systemShare.getSharedData(want);
      const records = data.getRecords();
      if (!records.length) {
        SharedRecordings.skipped++;
      }
      for (const record of records) {
        const uri = record.uri ?? '';
        if (SharedRecordings.incoming.length >= PICK_LIMIT || !sharedFile(uri, ownBundle) || !supported(record)) {
          SharedRecordings.skipped++;
        } else if (!SharedRecordings.incoming.includes(uri)) {
          SharedRecordings.incoming.push(uri);
        }
      }
    } catch (_) {
      SharedRecordings.skipped++;
    }
    SharedRecordings.signal();
  }

  private static signal(): void {
    SharedRecordings.sequence++;
    AppStorage.setOrCreate<number>('incomingRecordings', SharedRecordings.sequence);
  }

  static preview(): IncomingMedia {
    return { names: SharedRecordings.incoming.map((uri: string): string => displayName(uri)),
      skipped: SharedRecordings.skipped, sequence: SharedRecordings.sequence };
  }

  static shouldShow(): boolean {
    if (SharedRecordings.sequence === SharedRecordings.routed ||
      (SharedRecordings.incoming.length + SharedRecordings.skipped === 0)) {
      return false;
    }
    SharedRecordings.routed = SharedRecordings.sequence;
    return true;
  }

  static take(sequence: number): string[] {
    if (sequence !== SharedRecordings.sequence) {
      throw new Error('import_changed');
    }
    const records = SharedRecordings.incoming;
    SharedRecordings.incoming = [];
    SharedRecordings.skipped = 0;
    SharedRecordings.signal();
    return records;
  }
}
