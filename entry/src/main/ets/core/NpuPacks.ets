import { Modules, Part } from './modules/Modules';
import { fileIo, hash, statfs } from '@kit.CoreFileKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { GENERAL, SHORT, NpuShard } from './NpuManifest';
import { LocalAsr } from './LocalAsr';

const SOURCE: string = 'https://modelscope.cn/models/OpenRecode/SenseVoiceSmall-Kirin-NPU/resolve/master/';
const RESERVE: number = 2 * 1000 * 1000 * 1000;

function directory(root: string, short: boolean): string {
  return root + (short ? '/om128' : '/om');
}

function sized(path: string, shard: NpuShard): boolean {
  try {
    const st = fileIo.statSync(path);
    return st.isFile() && st.size === shard.size;
  } catch (_) {
    return false;
  }
}

async function valid(path: string, shard: NpuShard): Promise<boolean> {
  return sized(path, shard) && (await hash.hash(path, 'sha256')).toLowerCase() === shard.sha;
}

// A single transfer survives navigation. Only verified files are visible to LocalAsrWorker.
export class NpuPacks {
  static busy: boolean = false;
  static percent: number = 0;
  static error: string = '';
  private static cancelled: boolean = false;
  private static interrupt: () => void = () => {};

  static ready(root: string, short: boolean): boolean {
    const shards = short ? SHORT : GENERAL;
    return shards.every((s: NpuShard, i: number) => sized(directory(root, short) + '/sv_chunk' + i + '.om', s));
  }

  // Leave recordings, bundled models and any unrelated files untouched.
  static remove(root: string, shortOnly: boolean): boolean {
    if (NpuPacks.busy) return false;
    let ok = true;
    const groups: boolean[] = shortOnly ? [true] : [true, false];
    for (const short of groups) {
      const dir = directory(root, short);
      const names = (short ? SHORT : GENERAL).map((s: NpuShard, i: number) => 'sv_chunk' + i + '.om');
      names.push('download.part');
      for (const name of names) {
        const path = dir + '/' + name;
        try {
          if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
        } catch (_) { ok = false; }
      }
    }
    LocalAsr.modelRevision++;
    NpuPacks.error = '';
    return ok;
  }

  static cancel(): void {
    if (!NpuPacks.busy) return;
    NpuPacks.cancelled = true;
    try { NpuPacks.interrupt(); } catch (_) {}
  }

  private static async fetch(url: string, temp: string, shard: NpuShard, done: number, total: number): Promise<void> {
    if (fileIo.accessSync(temp)) fileIo.unlinkSync(temp);
    const session = rcp.createSession({ requestConfiguration: {
      transfer: { autoRedirect: true, timeout: { connectMs: 15000, transferMs: 1200000, inactivityMs: 60000 } },
      tracing: { httpEventsHandler: { onDownloadProgress: (length: number, count: number): void => {
        if (count > shard.size) NpuPacks.interrupt();
        NpuPacks.percent = Math.min(99, Math.floor((done + count) * 100 / total));
      } } }
    } });
    try {
      const request = new rcp.Request(url, 'GET');
      request.destination = { kind: 'file', file: temp, keepLocal: false };
      NpuPacks.interrupt = (): void => { session.cancel(request); };
      const response = await session.fetch(request);
      if (response.statusCode !== 200 || !await valid(temp, shard)) throw new Error('invalid');
    } finally {
      NpuPacks.interrupt = () => {};
      session.close();
    }
  }

  static async install(root: string, short: boolean): Promise<void> {
    if (!Modules.has(Part.Npu)) return;
    if (NpuPacks.busy || (short && !NpuPacks.ready(root, false))) return;
    NpuPacks.busy = true;
    NpuPacks.percent = 0;
    NpuPacks.cancelled = false;
    NpuPacks.error = '';
    const dir = directory(root, short);
    const temp = dir + '/download.part';
    const shards = short ? SHORT : GENERAL;
    let done = 0;
    let total = 0;
    try {
      if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
      if (fileIo.accessSync(temp)) fileIo.unlinkSync(temp);
      let need = RESERVE;
      for (let i = 0; i < shards.length; i++) {
        total += shards[i].size;
        if (!sized(dir + '/sv_chunk' + i + '.om', shards[i])) need += shards[i].size;
      }
      if (await statfs.getFreeSize(root) < need) throw new Error('space');
      for (let i = 0; i < shards.length; i++) {
        if (NpuPacks.cancelled) return;
        const name = 'sv_chunk' + i + '.om';
        const target = dir + '/' + name;
        const shard = shards[i];
        if (!await valid(target, shard)) {
          if (NpuPacks.cancelled) return;
          await NpuPacks.fetch(SOURCE + (short ? 'npu_om128/' : 'npu_om/') + name, temp, shard, done, total);
          if (NpuPacks.cancelled) return;
          fileIo.renameSync(temp, target);
        }
        done += shard.size;
        NpuPacks.percent = Math.floor(done * 100 / total);
      }
      LocalAsr.modelRevision++;
    } catch (e) {
      if (!NpuPacks.cancelled) NpuPacks.error = (e as Error).message === 'space' ? 'space' : 'retry';
    } finally {
      try { if (fileIo.accessSync(temp)) fileIo.unlinkSync(temp); } catch (_) {}
      NpuPacks.busy = false;
    }
  }
}
