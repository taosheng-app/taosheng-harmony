/** 用固定样音验证所选通道。自检不读用户录音、不走备用服务、不随请求发送热词。 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { AsrRouter, ASR_CUSTOM, ASR_DOUBAO, ASR_LOCAL } from './AsrRouter';
import { AsrResult, CloudAsr } from './CloudAsr';
import { DoubaoAsr } from './DoubaoAsr';
import { LocalAsr } from './LocalAsr';

export const ASR_SAMPLE: string = 'asr-test.wav';

export interface AsrCheckResult {
  ok: boolean;
  message: string;
  capability: string;
}

function failure(message: string): AsrCheckResult {
  return { ok: false, message: message, capability: '' };
}

export function describeAsrCheck(res: AsrResult, local: boolean): AsrCheckResult {
  const http: string = res.httpCode > 0 ? `（HTTP ${res.httpCode}）` : '';
  if (!res.ok) {
    // 不把服务器原文、设备文件路径或密钥显示在状态行。
    let detail: string = '请检查网络、服务地址和模型设置';
    if (local) {
      detail = res.err.indexOf('超时') >= 0 ? '本地识别超时，请稍后重试' : '本地模型未就绪，请检查安装包或切换模型';
    } else if (res.httpCode === 401 || res.httpCode === 403) {
      detail = '请检查密钥和模型使用权限';
    } else if (res.httpCode === 429) {
      detail = '服务暂时限制请求，请稍后再试';
    } else if (res.httpCode >= 500) {
      detail = '服务暂时不可用，请稍后再试';
    }
    return failure(`测试没通过${http}，${detail}`);
  }
  const text: string = res.text.trim();
  if (text === '') {
    return failure(`测试没通过${http}，没有识别出样音中的文字`);
  }
  let cap: string = res.segments.length > 0 ? '带逐句时间' : '只出文字';
  for (const segment of res.segments) {
    if (segment.speaker > 0) {
      cap = '带说话人标记';
      break;
    }
  }
  if (local) {
    cap = res.localBackend ? `本地离线 · ${res.localBackend}` : '本地离线';
  }
  const preview: string = text.length > 24 ? `${text.substring(0, 24)}…` : text;
  return { ok: true, message: `测试通过（${cap}），识别出“${preview}”`, capability: cap };
}

export async function checkAsr(ctx: common.Context, source: string): Promise<AsrCheckResult> {
  if (source !== ASR_LOCAL && source !== ASR_DOUBAO && source !== ASR_CUSTOM) {
    return failure('请选择转写服务');
  }
  if (!AsrRouter.ready(ctx, source)) {
    return failure(source === ASR_DOUBAO ? '先保存 API Key 再测试' : '先保存服务地址、模型和 API Key 再测试');
  }
  const tmp: string = `${ctx.cacheDir}/asr_test_${Date.now()}.wav`;
  let bytes: Uint8Array;
  try {
    bytes = ctx.resourceManager.getRawFileContentSync(ASR_SAMPLE);
  } catch (_) {
    return failure('安装包缺少测试音频，请安装完整版后重试');
  }
  try {
    AtomicFile.writeBytes(tmp, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
  } catch (_) {
    return failure('无法准备测试音频，请检查存储空间');
  }
  try {
    let result: AsrResult;
    if (source === ASR_LOCAL) {
      result = await LocalAsr.transcribe(ctx, tmp, { selfTest: true });
    } else if (source === ASR_DOUBAO) {
      result = await DoubaoAsr.transcribe(ctx, tmp, false);
    } else {
      result = await CloudAsr.transcribe(tmp, Date.now(), AsrRouter.separateSpeakers(), false);
    }
    return describeAsrCheck(result, source === ASR_LOCAL);
  } catch (_) {
    return failure('转写测试中断，请稍后重试');
  } finally {
    try {
      fileIo.unlinkSync(tmp);
    } catch (_) {
      // 临时文件只有公开合成样音，缓存可由系统回收。
    }
  }
}
