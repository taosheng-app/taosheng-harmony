import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { SegmentStore } from './SegmentStore';
import { Voiceprint } from './Voiceprint';

/** 只保留用户主动录入的最近一份试听，不复制日常录音。缓存与认人向量分开。 */
export class VoiceSampleAudio {
  private static root(ctx: common.Context): string { return ctx.cacheDir + '/voice-samples'; }

  static current(ctx: common.Context, id: number): string {
    const stamp = Voiceprint.latestEnrollment(id);
    if (!Number.isSafeInteger(id) || !stamp) return '';
    const path = `${VoiceSampleAudio.root(ctx)}/${id}_${stamp}.wav`;
    try { return fileIo.accessSync(path) ? path : ''; } catch (_) { return ''; }
  }

  static manage(ctx: common.Context, clear: boolean = false, id: number = -1): number {
    const root = VoiceSampleAudio.root(ctx);
    let size = 0;
    try {
      if (!fileIo.accessSync(root)) return 0;
      for (const name of fileIo.listFileSync(root)) {
        if (!/^\d+_\d+\.wav$/.test(name)) continue;
        const path = root + '/' + name;
        if (clear && (id < 0 || name.startsWith(String(id) + '_'))) {
          try { fileIo.unlinkSync(path); } catch (_) {}
        }
        if (fileIo.accessSync(path)) size += fileIo.statSync(path).size;
      }
    } catch (_) {}
    return size;
  }

  static remember(ctx: common.Context, id: number, data: Float32Array): void {
    const root = VoiceSampleAudio.root(ctx);
    const stamp = Voiceprint.latestEnrollment(id);
    if (!Number.isSafeInteger(id) || id < 0 || !stamp || !data.length) return;
    let tmp = '';
    try {
      if (!fileIo.accessSync(root)) fileIo.mkdirSync(root, true);
      tmp = SegmentStore.writeTempWav(ctx, 'voice-sample-' + id, data.slice(0, 15 * 16000));
      VoiceSampleAudio.manage(ctx, true, id);
      fileIo.renameSync(tmp, `${root}/${id}_${stamp}.wav`);
    } catch (_) {
      if (tmp) { try { fileIo.unlinkSync(tmp); } catch (_) {} }
    }
  }
}
