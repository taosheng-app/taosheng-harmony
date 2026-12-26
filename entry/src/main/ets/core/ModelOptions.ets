import { MODEL_CATALOG, ModelTemplate, templateUrl } from './ModelCatalog';
import { ProviderRec } from './ProviderStorage';

/** 编辑器只持有本次新输入的密钥。旧值只供同一个服务地址使用。 */
export function endpoint(value: string): string {
  const url: string = value.trim().replace(/\/+$/, '');
  if (!/^https?:\/\/(?:[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*|\[[0-9a-fA-F:]+\])(?::[0-9]{1,5})?(?:\/[a-zA-Z0-9._~%+:-]+)*$/.test(url)) {
    return '';
  }
  return url;
}

export function editCredential(row: ProviderRec | undefined, baseUrl: string, typed: string): string {
  const url: string = endpoint(baseUrl);
  if (!url || /[\r\n]/.test(typed.trim())) {
    return '';
  }
  if (typed.trim()) {
    return typed.trim();
  }
  return row && endpoint(row.baseUrl) === url ? row.apiKey : '';
}

export function lookupTemplate(row: ProviderRec): ModelTemplate | undefined {
  const url: string = endpoint(row.baseUrl);
  if (!url) {
    return undefined;
  }
  return MODEL_CATALOG.find((preset: ModelTemplate): boolean => {
    const workspace: string = url.substring(8).split('.')[0];
    return templateUrl(preset, workspace) === url && (!row.templateId || preset.id === row.templateId);
  });
}

/** 余额接口仅允许同源 HTTPS，禁止以地址前缀判断。不给重定向目的地发送密钥。 */
export function balanceAllowed(baseUrl: string, target: string, path: string): boolean {
  const origin: string = endpoint(baseUrl).split('/')[2] ?? '';
  const url: string = endpoint(target);
  return origin !== '' && baseUrl.startsWith('https://') && url.startsWith('https://') &&
    url.split('/')[2].toLowerCase() === origin.toLowerCase() && path.length <= 160 &&
    /^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+){0,11}$/.test(path) &&
    !path.split('.').some((key: string) => ['__proto__', 'constructor', 'prototype'].includes(key));
}

interface ModelItem {
  id?: string;
}

interface ModelPayload {
  data?: ModelItem[];
}

export function modelIds(body: string): string[] {
  try {
    const payload: ModelPayload = JSON.parse(body) as ModelPayload;
    const result: Set<string> = new Set<string>();
    if (Array.isArray(payload.data)) {
      for (let item of payload.data) {
        if (item && typeof item.id === 'string' && /^[A-Za-z0-9_./:+@-]{1,160}$/.test(item.id)) {
          result.add(item.id);
        }
        if (result.size >= 512) {
          break;
        }
      }
    }
    return Array.from(result);
  } catch (e) {
    return [];
  }
}

interface Wallet {
  currency?: string;
}

interface WalletResponse {
  balance_infos?: Wallet[];
}

export interface BalanceReading {
  value: string;
  unit: string;
}

export function readBalance(body: string, url: string, path: string): BalanceReading {
  if (url === 'https://api.deepseek.com/user/balance' && path === 'balance_infos.0.total_balance') {
    try {
      const wallets = (JSON.parse(body) as WalletResponse).balance_infos;
      if (Array.isArray(wallets)) {
        const i: number = Math.max(0, wallets.findIndex((r: Wallet) => !!r && r.currency === 'CNY'));
        const unit: string = wallets[i]?.currency ?? '';
        if (/^[A-Z]{3}$/.test(unit)) {
          return { value: balanceField(body, `balance_infos.${i}.total_balance`), unit: unit };
        }
      }
    } catch (e) {
      return { value: '', unit: '' };
    }
  }
  return { value: balanceField(body, path), unit: '' };
}

/** 只有指定字段的有限数值才能显示。未知或缺失不能误报为零。 */
export function balanceField(body: string, path: string): string {
  try {
    let value: Object = JSON.parse(body) as Object;
    for (let key of path.split('.')) {
      if (!value || typeof value !== 'object' || !Object.keys(value).includes(key)) {
        return '';
      }
      value = (value as Record<string, Object>)[key];
    }
    if (typeof value !== 'number' && typeof value !== 'string') {
      return '';
    }
    const s: string = String(value).trim();
    return /^-?[0-9]{1,18}(\.[0-9]{1,12})?$/.test(s) && Number.isFinite(Number(s)) ? s : '';
  } catch (e) {
    return '';
  }
}
