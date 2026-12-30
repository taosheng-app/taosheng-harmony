import { Modules } from './modules/Modules';
/**
 * 转写路由：按来源把一段录音分发给云端通道或本地离线模型。
 *
 * 来源：
 *  - 'official'：官方转写，单独核对授权与账户用量；
 *  - 'local'：本机 SenseVoice / paraformer 离线识别（LocalAsr，不联网、不计云端用量）；
 *  - 'doubao'：豆包大模型语音识别（DoubaoAsr，火山方舟 wss），没听出字时可按开关用自建补；
 *  - 'custom'：自建 / 阿里百炼（CloudAsr，OpenAI 兼容 multipart 或千问 JSON）。
 * 缺省来源取全局设置 AppFlags.asrSource；重做等单次场景可显式传 source 覆盖。
 */
import { common } from '@kit.AbilityKit';
import { CloudAsr, AsrResult } from './CloudAsr';
import { DoubaoAsr } from './DoubaoAsr';
import { LocalAsr, LocalAsrOptions } from './LocalAsr';
import { AppFlags, Settings } from './Settings';
import { Topic } from './Topic';
import { Runtime } from './Runtime';
import { TIER_SENSE_VOICE } from './ModelTier';

import { OfficialAudio } from './official/OfficialAudio';
import { OfficialAccount } from './official/OfficialAccount';
import { UiLanguage } from '../i18n/UiLanguage';

export const ASR_OFFICIAL: string = 'official';
export const ASR_CUSTOM: string = 'custom';
export const ASR_DOUBAO: string = 'doubao';
export const ASR_LOCAL: string = 'local';

export class AsrRouter {
  /** 留空表示沿用当前设置。未知来源一律拒绝，不能把本机录音误送到自建端点。 */
  static resolve(source?: string): string {
    const value: string = source === undefined || source === '' ? AppFlags.asrSource : source;
    if (Modules.speechSources().includes(value)) return value;
    if ((!source || source === '') && [ASR_OFFICIAL, ASR_CUSTOM, ASR_DOUBAO].includes(value)) return ASR_LOCAL;
    return '';
  }

  static current(): string {
    return AsrRouter.resolve();
  }

  static label(source: string): string {
    const s: string = AsrRouter.resolve(source);
    if (s === '') {
      return '';
    }
    if (s === ASR_OFFICIAL) return UiLanguage.text($r('app.string.ui_oc_asr'));
    if (s === ASR_DOUBAO) {
      return UiLanguage.text($r('app.string.ui_redo_doubao'));
    }
    if (s === ASR_LOCAL) {
      return UiLanguage.text($r('app.string.ui_redo_offline'));
    }
    return AppFlags.asrApi === 'qwen' ? UiLanguage.text($r('app.string.ui_redo_bailian')) : UiLanguage.text($r('app.string.ui_asr_cloud'));
  }

  static isLocal(source?: string): boolean {
    const s: string = AsrRouter.resolve(source);
    return s === ASR_LOCAL;
  }

  static isCloud(source?: string): boolean {
    const s: string = AsrRouter.resolve(source);
    return s === ASR_OFFICIAL || s === ASR_DOUBAO || s === ASR_CUSTOM;
  }

  /** 结果落库时的模型标识：豆包标豆包，本地标离线档位，自建沿用配置模型。 */
  static modelLabel(res: AsrResult): string {
    if (res.source === ASR_OFFICIAL) return res.modelTag || 'TaoSheng';
    if (res.source === ASR_DOUBAO) {
      return '豆包·bigmodel';
    }
    if (res.source === ASR_LOCAL) {
      if (res.modelTag !== undefined && res.modelTag !== '') {
        return res.modelTag;
      }
      return Runtime.tier === TIER_SENSE_VOICE ? '本地·SenseVoice' : '本地·paraformer-small';
    }
    return CloudAsr.model;
  }

  /** 首页显示：当前语音模型短串（来源 + 模型标识）。 */
  static voiceSummary(): string {
    const cur: string = AsrRouter.current();
    if (cur === '') {
      return '';
    }
    if (cur === ASR_OFFICIAL) return UiLanguage.text($r('app.string.ui_oc_asr'));
    if (cur === ASR_DOUBAO) {
      return '豆包·bigmodel';
    }
    if (cur === ASR_LOCAL) {
      return Runtime.tier === TIER_SENSE_VOICE ? '本地·SenseVoice' : '本地·paraformer-small';
    }
    if (AppFlags.asrApi === 'qwen') {
      return `百炼·${CloudAsr.model !== '' ? CloudAsr.model : 'qwen-audio-3.1-asr-flash'}`;
    }
    return CloudAsr.model !== '' ? `自建·${CloudAsr.model}` : '自建服务';
  }

  /** 该来源是否就绪（Key / 配置齐全；本地模型随包，按就绪处理，真正解码失败会返回错误）。 */
  static ready(ctx: common.Context, source?: string): boolean {
    const src: string = AsrRouter.resolve(source);
    if (src === ASR_OFFICIAL) {
      try {
        OfficialAccount.get(ctx).requireAccount();
        return true;
      } catch (_) { return false; }
    }
    if (src === ASR_DOUBAO) {
      return DoubaoAsr.load(ctx);
    }
    if (src === ASR_LOCAL) {
      return true;
    }
    return src === ASR_CUSTOM && CloudAsr.load(ctx);
  }

  /** 当前是否真的区分说话人（总开关开 + 不在课堂模式/临时不分人期间）。 */
  static separateSpeakers(now: number = Date.now()): boolean {
    return AppFlags.separateSpeakers && !Settings.classModeActive(now);
  }

  /**
   * #256：本地来源 + NPU 档（SenseVoice、语言自动）时，App 打开就把转写 worker 拉起来，
   * worker 启动即预加载 7 段 OM（约 3.5–4.5s，在 worker 线程内），首句不再等初始化。
   * 其他来源或 CPU 档不预热：CPU 档模型按 6 分钟空闲释放的语义，首次用到再起。
   */
  static warmLocal(ctx: common.Context): void {
    if (AsrRouter.current() !== ASR_LOCAL) {
      return;
    }
    if (Runtime.tier !== TIER_SENSE_VOICE || AppFlags.localLang !== 'auto') {
      return;
    }
    LocalAsr.ensure(ctx);
  }

  /** 指定录音时刻是否区分说话人：再叠加培训专题期间自动不分人（对齐原版 effectiveSeparateSpeakers）。 */
  static separateAt(ctx: common.Context, at: number, recordingKind?: string): boolean {
    if (recordingKind) {
      // 现场的课堂模式和专题时间段与外部文件无关，培训录音按单人处理。
      return AppFlags.separateSpeakers && recordingKind !== 'training';
    }
    return AppFlags.separateSpeakers && !Settings.classModeActive(at) && !Topic.trainingAt(ctx, at);
  }

  /**
   * 转写一段。不传 source 用全局来源；单次场景可显式指定。
   * 返回契约与 CloudAsr.transcribe 一致（AsrResult）。
   */
  static async transcribe(ctx: common.Context, path: string, source?: string,
    at: number = Date.now(), recordingKind?: string, automatic: boolean = false,
    allowed?: () => boolean, localOptions?: LocalAsrOptions): Promise<AsrResult> {
    const src: string = AsrRouter.resolve(source);
    if (src === ASR_OFFICIAL) {
      return OfficialAudio.request(ctx, path, !automatic && source === ASR_OFFICIAL, at, allowed);
    }
    if (src === ASR_LOCAL) {
      return await LocalAsr.transcribe(ctx, path, localOptions);
    }
    if (src === '') {
      return { ok: false, text: '', segments: [], durationMs: 0, elapsedMs: 0, httpCode: 0, err: 'unsupported_asr_source' };
    }
    const sep: boolean = AsrRouter.separateAt(ctx, at, recordingKind);
    if (src === ASR_DOUBAO) {
      const r: AsrResult = await DoubaoAsr.transcribe(ctx, path);
      // #247 豆包没听出字时用自定义服务补（对齐原版 doubaoFallback 开关）。
      if (r.emptySpeech === true && AppFlags.doubaoFallback && CloudAsr.load(ctx)) {
        const fb: AsrResult = await CloudAsr.transcribe(path, at, sep);
        if (fb.ok) {
          return fb;
        }
      }
      return r;
    }
    return await CloudAsr.transcribe(path, at, sep);
  }
}
