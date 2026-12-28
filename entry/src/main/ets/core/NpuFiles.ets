import { fileIo } from '@kit.CoreFileKit';
import { GENERAL, SHORT, Q8_GENERAL, Q8_SHORT, NpuShard } from './NpuManifest';

export function directory(root: string, short: boolean): string {
  return root + (short ? '/om128' : '/om');
}

export function sized(path: string, shard: NpuShard): boolean {
  try {
    const st = fileIo.statSync(path);
    return st.isFile() && st.size === shard.size;
  } catch (_) {
    return false;
  }
}

// Size is a presence check. Download and native initialization verify SHA-256 separately.
export function groupReady(root: string, short: boolean, compact: boolean): boolean {
  const shards = compact ? (short ? Q8_SHORT : Q8_GENERAL) : (short ? SHORT : GENERAL);
  const prefix = directory(root, short) + '/sv_chunk';
  return shards.every((s: NpuShard, i: number) => sized(prefix + i + (compact ? '.q8' : '.om'), s));
}
