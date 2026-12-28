import { directory, sized, groupReady } from './NpuFiles';
import { Modules, Part } from './modules/Modules';
import { fileIo, hash, statfs } from '@kit.CoreFileKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { GENERAL, SHORT, Q8_GENERAL, Q8_SHORT, NpuShard } from './NpuManifest';
import { LocalAsr } from './LocalAsr';

const SOURCE: string = 'https://modelscope.cn/models/OpenRecode/SenseVoiceSmall-Kirin-NPU/resolve/master/';
const RESERVE: number = 2 * 1000 * 1000 * 1000;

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
    const compact = groupReady(root, false, true);
    if (!compact && !groupReady(root, false, false)) return false;
    return !short || groupReady(root, true, compact);
  }

  static legacy(root: string): boolean {
    return !groupReady(root, false, true) && groupReady(root, false, false);
  }

  // Leave recordings, bundled models and any unrelated files untouched.
  static remove(root: string, shortOnly: boolean): boolean {
    if (NpuPacks.busy) return false;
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
    // Keep existing complete OM installations on their matching short graph.
    const legacy = NpuPacks.legacy(root);
    const shards = legacy ? (short ? SHORT : GENERAL) : (short ? Q8_SHORT : Q8_GENERAL);
    const remote = legacy ? (short ? 'npu_om128/' : 'npu_om/') : (short ? 'q8-v1/128/' : 'q8-v1/404/');
    const extension = legacy ? '.om' : '.q8';
    let done = 0;
    let total = 0;
    try {
      if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
      if (fileIo.accessSync(temp)) fileIo.unlinkSync(temp);
      let need = RESERVE;
      for (let i = 0; i < shards.length; i++) {
        total += shards[i].size;
        if (!sized(dir + '/sv_chunk' + i + extension, shards[i])) need += shards[i].size;
      }
      if (await statfs.getFreeSize(root) < need) throw new Error('space');
      for (let i = 0; i < shards.length; i++) {
        if (NpuPacks.cancelled) return;
        const name = 'sv_chunk' + i + extension;
        const target = dir + '/' + name;
        const shard = shards[i];
        if (!await valid(target, shard)) {
          if (NpuPacks.cancelled) return;
          await NpuPacks.fetch(SOURCE + remote + name, temp, shard, done, total);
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
