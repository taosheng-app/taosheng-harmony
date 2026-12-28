import { fileIo } from '@kit.CoreFileKit';
import { directory } from './NpuFiles';
import { GENERAL, SHORT, Q8_GENERAL, NpuShard } from './NpuManifest';
import { LocalAsr } from './LocalAsr';

// Only remove user-selected downloads left by earlier versions. The HAP is read-only.
export class NpuPacks {
  static remove(root: string, shortOnly: boolean): boolean {
    let ok = true;
    const groups: boolean[] = shortOnly ? [true] : [true, false];
    for (const short of groups) {
      const dir = directory(root, short);
      const names = (short ? SHORT : GENERAL).map((s: NpuShard, i: number) => 'sv_chunk' + i + '.om');
      for (let i = 0; i < Q8_GENERAL.length; i++) names.push('sv_chunk' + i + '.q8');
      names.push('download.part');
      for (const name of names) {
        const path = dir + '/' + name;
        try {
          if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
        } catch (_) { ok = false; }
      }
    }
    LocalAsr.modelRevision++;
    return ok;
  }
}
