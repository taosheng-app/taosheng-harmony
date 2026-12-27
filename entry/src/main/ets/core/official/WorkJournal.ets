import { util } from '@kit.ArkTS';
import { DeviceFiles } from './DeviceFiles';
import { ServiceFailure } from './OfficialWire';
import { hexDigest, utf8 } from './OfficialCrypto';

interface PendingWork {
  key: string;
  id: string;
  at: number;
}

export interface WorkTicket {
  key: string;
  id: string;
  resumed: boolean;
}

export function newWorkId(): string {
  return util.generateRandomUUID(false).toLowerCase();
}

/** 仅保存未决调用的随机编号和摘要。不保存鉴权头、录音、用户提示或回复正文。 */
export class WorkJournal {
  private readonly files: DeviceFiles;
  private readonly running: Set<string> = new Set<string>();

  constructor(files: DeviceFiles) { this.files = files; }

  private read(): PendingWork[] {
    const value = this.files.read('open-work');
    if (!value) return [];
    const rows = JSON.parse(value) as PendingWork[];
    if (!Array.isArray(rows) || rows.some(item => !item || !/^[0-9a-f]{64}$/.test(item.key) ||
      !/^[a-f0-9-]{36}$/.test(item.id) || !Number.isSafeInteger(item.at))) throw new ServiceFailure('LOCAL_STATE_INVALID');
    return rows;
  }

  begin(owner: string, purpose: string, digest: string): WorkTicket {
    const key = hexDigest(utf8(JSON.stringify([owner, purpose, digest])));
    if (this.running.has(key)) throw new ServiceFailure('BUSY');
    const rows = this.read();
    const previous = rows.find(row => row.key === key);
    const id = previous?.id ?? newWorkId();
    if (!previous) {
      const now = Date.now();
      const recent = rows.filter(row => this.running.has(row.key) || now - row.at < 7 * 86400000);
      if (recent.length >= 512) throw new ServiceFailure('BUSY');
      recent.push({ key: key, id: id, at: now });
      this.files.write('open-work', JSON.stringify(recent));
    }
    this.running.add(key);
    return { key: key, id: id, resumed: previous !== undefined };
  }

  end(item: WorkTicket, confirmed: boolean): void {
    this.running.delete(item.key);
    if (!confirmed) return;
    try {
      const next = this.read().filter(r => r.key !== item.key || r.id !== item.id);
      this.files.write('open-work', JSON.stringify(next));
    } catch (_) {}
  }
}
