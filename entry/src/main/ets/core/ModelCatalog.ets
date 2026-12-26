/** 对应 Android app/src/main/assets/llm-providers.json。只提供用户自选的公开服务模板。 */
export interface ModelTemplate {
  id: string;
  name: string;
  baseUrl: string;
  models: string[];
  keyUrl: string;
  balanceUrl?: string;
  balancePath?: string;
}

export const MODEL_CATALOG: ModelTemplate[] = [
  {
    id: 'deepseek', name: 'DeepSeek', baseUrl: 'https://api.deepseek.com',
    models: ['deepseek-flash', 'deepseek-v4-pro'],
    keyUrl: 'https://platform.deepseek.com/api_keys',
    balanceUrl: 'https://api.deepseek.com/user/balance', balancePath: 'balance_infos.0.total_balance',
  },
  {
    id: 'siliconflow', name: '硅基流动 SiliconFlow', baseUrl: 'https://api.siliconflow.cn/v1',
    models: ['Qwen/Qwen3.5-35B-A3B', 'deepseek-ai/DeepSeek-V4.1-Flash'],
    keyUrl: 'https://cloud.siliconflow.cn/account/ak',
  },
  {
    id: 'kimi', name: '月之暗面 Kimi', baseUrl: 'https://api.moonshot.cn/v1',
    models: ['kimi-k3.1-pro', 'kimi-k3.1-pro-highspeed'],
    keyUrl: 'https://platform.kimi.com/console/api-keys',
    balanceUrl: 'https://api.moonshot.cn/v1/users/me/balance', balancePath: 'data.available_balance',
  },
  {
    id: 'bigmodel', name: '智谱 GLM', baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    models: ['glm-5.3-flash', 'glm-5.3-flashx'],
    keyUrl: 'https://bigmodel.cn/usercenter/proj-mgmt/apikeys',
  },
  {
    id: 'dashscope', name: '阿里云百炼（通义千问）', baseUrl: 'https://{WorkspaceId}.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
    models: ['qwen-flash', 'qwen-plus'],
    keyUrl: 'https://bailian.console.aliyun.com/model/settings/api-key',
  },
  {
    id: 'ark', name: '火山方舟（豆包）', baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    models: ['doubao-seed-2-1-lite-260915', 'doubao-seed-2-0-mini-260428'],
    keyUrl: 'https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey',
  },
  {
    id: 'minimax', name: 'MiniMax', baseUrl: 'https://api.minimax.cn/v1',
    models: ['MiniMax-M3.1-Flash', 'MiniMax-M3'],
    keyUrl: 'https://platform.minimax.cn/user-center/basic-information/interface-key',
  },
  {
    id: 'qianfan', name: '百度千帆', baseUrl: 'https://qianfan.baidubce.com/v2',
    models: ['deepseek-v4.1-flash-1017', 'ernie-5.1'],
    keyUrl: 'https://console.bce.baidu.com/iam/#/iam/apikey/list',
  },
  {
    id: 'hunyuan', name: '腾讯混元（TokenHub）', baseUrl: 'https://tokenhub.tencentmaas.com/v1',
    models: ['hy3', 'hy4-preview'],
    keyUrl: 'https://console.cloud.tencent.com/tokenhub',
  },
  {
    id: 'stepfun', name: '阶跃星辰', baseUrl: 'https://api.stepfun.com/v1',
    models: ['step-3.5-flash-2603', 'step-3.7-flash'],
    keyUrl: 'https://platform.stepfun.com/interface-key',
  },
  {
    id: 'openrouter', name: 'OpenRouter', baseUrl: 'https://openrouter.ai/api/v1',
    models: ['deepseek/deepseek-v4.1-flash', 'qwen/qwen3.5-35b-a3b'],
    keyUrl: 'https://openrouter.ai/settings/keys',
  },
  {
    id: 'openai', name: 'OpenAI', baseUrl: 'https://api.openai.com/v1',
    models: ['gpt-5.4-mini', 'gpt-5.6-terra'],
    keyUrl: 'https://platform.openai.com/api-keys',
  },
  {
    id: 'opencode-go', name: 'OpenCode Go', baseUrl: 'https://opencode.ai/inference/go/openai/v1',
    models: ['deepseek-v4.1-flash', 'mimo-v2.6-flash'],
    keyUrl: 'https://opencode.ai/auth',
  },
];

export function templateUrl(template: ModelTemplate, workspace: string): string {
  if (!template.baseUrl.includes('{WorkspaceId}')) {
    return template.baseUrl;
  }
  const id: string = workspace.trim().toLowerCase();
  if (!/^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$/.test(id)) {
    return '';
  }
  return template.baseUrl.replace('{WorkspaceId}', id);
}
