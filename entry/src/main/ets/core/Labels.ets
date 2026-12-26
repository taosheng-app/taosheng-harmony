/**
 * 标注即入库：把某条转写的说话人改成「我/老婆/新名字」时，
 * 同时从对应的分段 WAV 里提声纹模板并入该人库（多模板，越标越准）。
 * 数据：transcripts/<day>.jsonl 原位改写，加 spkManual=true 标记人工标注。
 */
import { fileIo } from '@kit.CoreFileKit';
import { SpeakerEdits } from './SpeakerEdits';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Voiceprint } from './Voiceprint';
import { AtomicFile } from './AtomicFile';
import { SegmentStore } from './SegmentStore';

const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface LabelMarkResult {
  /** 标注是否写入转写行。 */
  ok: boolean;
  /** ok / seg_missing / overlap / short / write_fail / engine_not_ready / none。 */
  reason: string;
  /** 本次真实新增的声纹模板数。 */
  added: number;
  /** 标注后该人的模板总数。 */
  total: number;
  /** 本次匹配到的最高相似度。 */
  top: number;
  /** 点击前这条是否已在 enrolled（之前成功入过模板）。 */
  already: boolean;
  /** 模板未新增是否因为达到单人上限。 */
  cap: boolean;
}

export class Labels {
  /**
   * 一次性把当天的分段目录列成 后缀→路径 的索引。
   * 标注页原来对每一条转写都 listFileSync 一次目录，1297 条就是几百次目录枚举，
   * 这就是「点进标注页卡 1～2 秒」的真实原因。目录只列一次即可。
   */
  static segIndex(ctx: common.Context, day: string): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    const dir: string = `${ctx.filesDir}/segments/${day}`;
    if (!fileIo.accessSync(dir)) {
      return out;
    }
    try {
      const names: string[] = fileIo.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (!n.endsWith('.wav')) {
          continue;
        }
        // 文件名形如 18-30-12-345_1796991236375_622.wav，键用 epoch_idx。
        const base: string = n.substring(0, n.length - 4);
        const cut: number = base.lastIndexOf('_');
        const prev: number = cut > 0 ? base.lastIndexOf('_', cut - 1) : -1;
        if (prev > 0) {
          out.set(base.substring(prev + 1), `${dir}/${n}`);
        }
      }
    } catch (e) {
      log('seg_index_error', `${e}`);
    }
    log('seg_index', `${day}:${out.size}`);
    return out;
  }

  /**
   * 由转写 id + 段起点毫秒，直接算出分段 WAV 路径，不枚举目录。
   * 分段文件名规则是 <HH-MM-SS-mmm>_<epoch>_<idx>.wav，转写 id 是 <day>_<epoch>_<idx>，
   * 段起点的毫秒时间戳就是文件名里的 epoch，所以路径可推导。
   * 标注页一秒内要算上千条，任何一次目录枚举都会被放大成卡顿。
   */
  /**
   * 由转写 id（<day>_<epoch>_<idx>，可带 #分句后缀）找回分段 WAV 路径。
   * 只用于单条兜底；标注页等批量场景必须用 segIndex 一次建表。
   * 注意：旧文件的毫秒可能是两位（历史 pad2 问题），所以路径按 epoch_idx 后缀枚举，
   * 不靠时间戳字符串反推。
   */
  static segPathById(ctx: common.Context, day: string, id: string): string {
    const hash: number = id.indexOf('#');
    const baseId: string = hash >= 0 ? id.substring(0, hash) : id;
    const parts: string[] = baseId.split('_');
    if (parts.length < 3) {
      return '';
    }
    const epoch: string = parts[parts.length - 2];
    const idx: string = parts[parts.length - 1];
    if (!(Number(epoch) > 0)) {
      return '';
    }
    const dir: string = `${ctx.filesDir}/segments/${day}`;
    if (!fileIo.accessSync(dir)) {
      return '';
    }
    const suffix: string = `_${epoch}_${idx}.wav`;
    try {
      const names: string[] = fileIo.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        if (names[i].endsWith(suffix)) {
          return `${dir}/${names[i]}`;
        }
      }
    } catch (e) {
      log('seg_path_error', `${id}:${e}`);
    }
    return '';
  }

  /** 由转写 id（day_startMs_index）找回分段 WAV 路径；找不到返回空串。 */
  static segPath(ctx: common.Context, day: string, id: string): string {
    const hash: number = id.indexOf('#');
    const baseId: string = hash >= 0 ? id.substring(0, hash) : id;
    const parts: string[] = baseId.split('_');
    if (parts.length < 3) {
      return '';
    }
    const dir: string = `${ctx.filesDir}/segments/${day}`;
    if (!fileIo.accessSync(dir)) {
      return '';
    }
    const suffix: string = `_${parts[parts.length - 2]}_${parts[parts.length - 1]}.wav`;
    const names: string[] = fileIo.listFileSync(dir);
    for (let i = 0; i < names.length; i++) {
      if (names[i].endsWith(suffix)) {
        return `${dir}/${names[i]}`;
      }
    }
    return '';
  }

  /** 标注页要求样本可用。原话纠正（allowTextOnly）在原声已清理或不能学习时仍保留人工结论。 */
  static mark(ctx: common.Context, day: string, id: string, name: string,
    clipStart: number = -1, clipEnd: number = -1, force: boolean = false,
    onlyThis: boolean = false, allowTextOnly: boolean = false): LabelMarkResult {
    const result: LabelMarkResult = {
      ok: false, reason: 'write_fail', added: 0, total: 0, top: 0, already: false, cap: false,
    };
    const clipKey: string = force && clipStart >= 0 && clipEnd > clipStart
      ? `${id}@${clipStart.toFixed(2)}-${clipEnd.toFixed(2)}` : id;
    let pcm: Float32Array = new Float32Array(0);
    try {
      const path: string = Labels.dayDir(ctx, day);
      const edits = new SpeakerEdits(AtomicFile.readText(path), id);
      result.reason = 'ok';
      if (name !== '') {
        try {
          result.total = Voiceprint.count(name);
          result.already = Labels.enrolled(ctx, clipKey, name);
          if (result.already) {
            result.top = 1;
          } else if (edits.target.overlap === true) {
            result.reason = 'overlap';
          } else {
            const p: string = Labels.segPath(ctx, day, id);
            if (!p) {
              result.reason = 'seg_missing';
            } else {
              pcm = edits.sample(Voiceprint.readWav(p), clipStart, clipEnd);
              if (!pcm.length) {
                result.reason = 'short';
              }
            }
          }
        } catch (e) {
          result.reason = 'seg_missing';
        }
        if (!allowTextOnly && result.reason !== 'ok') {
          return result;
        }
      }
      AtomicFile.writeText(path, edits.change(name, name !== '', false, onlyThis));
      SegmentStore.dropTranscriptCache(day);
      result.ok = true;
    } catch (e) {
      result.reason = 'write_fail';
      return result;
    }
    // 先写入人工结论，失败时绝不把这一句加入声纹库。
    if (pcm.length > 0 && result.reason === 'ok') {
      try {
        const stat: string = Voiceprint.addTemplate(ctx, name, pcm, true);
        const parts: string[] = stat.split(':');
        result.added = Number(parts[0]) > 0 ? Number(parts[0]) : 0;
        result.total = parts.length > 1 && Number(parts[1]) >= 0 ? Number(parts[1]) : Voiceprint.count(name);
        result.top = parts.length > 2 ? Number(parts[2]) : 0;
        if (result.added > 0) {
          Labels.addEnrolled(ctx, clipKey, name);
        } else {
          result.reason = stat === '0:0:0' ? 'engine_not_ready' : 'no_add';
        }
      } catch (e) {
        result.reason = 'engine_not_ready';
      }
    }
    log('label_mark', `${result.added}:${result.reason}`);
    return result;
  }

  private static enrollPath(ctx: common.Context): string {
    return `${ctx.filesDir}/voiceprint/enrolled.json`;
  }

  private static enrollments(ctx: common.Context): string[] {
    const path: string = Labels.enrollPath(ctx);
    AtomicFile.recover(path);
    if (!fileIo.accessSync(path)) {
      return [];
    }
    const list: string[] = JSON.parse(AtomicFile.readText(path)) as string[];
    if (!Array.isArray(list) || !list.every((s: string) => typeof s === 'string')) {
      throw new Error('invalid_enrollments');
    }
    return list;
  }

  private static enrolled(ctx: common.Context, id: string, name: string): boolean {
    return Labels.enrollments(ctx).includes(`${id}|${name}`);
  }

  private static addEnrolled(ctx: common.Context, id: string, name: string): void {
    try {
      const list = Labels.enrollments(ctx);
      list.push(`${id}|${name}`);
      AtomicFile.writeText(Labels.enrollPath(ctx), JSON.stringify(list));
    } catch (e) {
      log('label_enrolled_error', 1);
    }
  }

  static groupSize(ctx: common.Context, day: string, id: string): number {
    try {
      return new SpeakerEdits(AtomicFile.readText(Labels.dayDir(ctx, day)), id).count();
    } catch (e) {
      return 0;
    }
  }

  /** 人工结论为未知，重判时不再按原组填回姓名。 */
  static clearIdentity(ctx: common.Context, day: string, id: string,
    onlyThis: boolean = false, notMe: boolean = false): boolean {
    try {
      const path = Labels.dayDir(ctx, day);
      const edits = new SpeakerEdits(AtomicFile.readText(path), id);
      AtomicFile.writeText(path, edits.change('', true, notMe, onlyThis));
      SegmentStore.dropTranscriptCache(day);
      return true;
    } catch (e) {
      log('label_clear_error', 1);
      return false;
    }
  }

  /** 今日/指定日的转写条数，用于页面提示。 */
  static dayDir(ctx: common.Context, day: string): string {
    return `${ctx.filesDir}/transcripts/${day}.jsonl`;
  }
}
