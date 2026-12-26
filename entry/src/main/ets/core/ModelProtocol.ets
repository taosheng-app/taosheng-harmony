/** 与 Android NetOptions 一致，按接口域名和模型判断参数，改显示名不改变协议。 */
interface Thinking {
  type: string;
  clear_thinking?: boolean;
}

interface JsonResponse {
  type: string;
}

export interface ModelRequest {
  model: string;
  temperature?: number;
  top_p?: number;
  max_tokens?: number;
  max_completion_tokens?: number;
  reasoning_effort?: string;
  reasoning_split?: boolean;
  thinking?: Thinking;
  enable_thinking?: boolean;
  tool_stream?: boolean;
  response_format?: JsonResponse;
  stream?: boolean;
}

export function modelFailure(code: number): string {
  if (code === 401 || code === 403) {
    return `密钥无效或没有模型权限（HTTP ${code}）`;
  }
  if (code === 402 || code === 429) {
    return `额度不足或请求过于频繁（HTTP ${code}）`;
  }
  if (code === 404) {
    return '接口地址或模型名不正确（HTTP 404）';
  }
  if (code >= 500) {
    return `模型服务暂时不可用（HTTP ${code}）`;
  }
  return `模型服务请求失败（HTTP ${code}）`;
}

export function modelHost(baseUrl: string): string {
  const match: RegExpMatchArray | null = baseUrl.trim().toLowerCase().match(/^https?:\/\/([a-z0-9.-]+)(?::\d+)?(?:\/|$)/);
  return match ? match[1] : '';
}

function completionLimit(body: ModelRequest, n: number): void {
  body.max_tokens = undefined;
  body.max_completion_tokens = n;
}

function hybridGlm(model: string): boolean {
  const match: RegExpMatchArray | null = model.match(/(?:^|\/)glm-(\d+)(?:\.(\d+))?/);
  return match !== null && (Number(match[1]) > 4 || (Number(match[1]) === 4 && Number(match[2]) >= 5));
}

export function applyModelOptions(baseUrl: string, body: ModelRequest, deep: boolean = false,
  structured: boolean = false): void {
  const host: string = modelHost(baseUrl);
  const model: string = body.model.toLowerCase();
  const silicon: boolean = host === 'api.siliconflow.cn';
  const flash: boolean = model === 'deepseek-flash' || model.startsWith('deepseek-v4') ||
    (model.includes('deepseek') && model.includes('v4') && model.includes('flash'));
  const glm: boolean = hybridGlm(model);
  const smallProbe: boolean = (body.max_tokens ?? 0) <= 256;
  const thinking: Thinking = { type: deep ? 'enabled' : 'disabled' };
  if (!silicon && flash || host === 'ark.cn-beijing.volces.com') {
    body.thinking = thinking;
    if (structured && !deep && flash) {
      body.response_format = { type: 'json_object' };
    }
  } else if (silicon && (glm || model === 'qwen/qwen3.5-35b-a3b' || model === 'deepseek-ai/deepseek-v4.1-flash')) {
    body.enable_thinking = deep;
  } else if (host === 'api.moonshot.cn' && model.startsWith('kimi-k3')) {
    body.temperature = undefined;
    body.reasoning_effort = 'low';
    completionLimit(body, smallProbe ? 512 : 16384);
  } else if (host === 'api.openai.com' && /^(gpt-5\.4|gpt-5\.6|gpt-6)/.test(model)) {
    body.temperature = undefined;
    body.reasoning_effort = 'none';
    completionLimit(body, smallProbe ? 128 : (body.stream ? 1800 : 12000));
  } else if (host === 'open.bigmodel.cn' && model.startsWith('glm-5.3')) {
    body.temperature = 1;
    body.top_p = 0.95;
    body.thinking = { type: 'enabled', clear_thinking: false };
    if (!deep) {
      body.reasoning_effort = 'low';
    }
    if (body.stream) {
      body.tool_stream = true;
    }
    body.max_tokens = smallProbe ? 512 : 32768;
  } else if (glm) {
    if (deep) {
      thinking.clear_thinking = false;
    }
    body.thinking = thinking;
  } else if (host === 'api.minimax.cn' && model.startsWith('minimax-m3')) {
    body.temperature = undefined;
    body.reasoning_split = true;
    completionLimit(body, smallProbe ? 512 : 16384);
    if (model.startsWith('minimax-m3.1')) {
      body.reasoning_effort = 'low';
    } else {
      body.thinking = { type: 'disabled' };
    }
  } else if ((host.endsWith('.maas.aliyuncs.com') || host === 'dashscope.aliyuncs.com') &&
    (model === 'qwen-flash' || model === 'qwen-plus')) {
    body.enable_thinking = deep;
  } else if ((host === 'api.stepfun.com' && model === 'step-3.5-flash-2603') ||
    (host === 'tokenhub.tencentmaas.com' && (model === 'hy3' || model === 'hy4-preview'))) {
    body.reasoning_effort = 'low';
    body.max_tokens = smallProbe ? 512 : 16384;
  }
  if (deep && (body.thinking?.type === 'enabled' || body.enable_thinking === true)) {
    body.max_tokens = 32768;
  }
}
