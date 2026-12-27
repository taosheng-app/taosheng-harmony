import { Modules, Part } from './modules/Modules';
import { http } from '@kit.NetworkKit';
import { ProviderRec } from './ProviderStorage';
import { balanceAllowed, BalanceReading, endpoint, modelIds, readBalance } from './ModelOptions';

/** 只根据用户选中的服务请求模型列表或余额。网络异常及响应原文均不写入日志。 */
export class ModelQuery {
  private static async get(address: string, key: string): Promise<string> {
    if (!Modules.has(Part.Models)) throw new Error('feature_unavailable');
    const req: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await req.request(address, {
        method: http.RequestMethod.GET, header: { 'Authorization': 'Bearer ' + key, 'Accept': 'application/json' },
        usingCache: false, maxRedirects: 0, maxLimit: 1024 * 1024,
        expectDataType: http.HttpDataType.STRING, connectTimeout: 10000, readTimeout: 15000,
      });
      return response.responseCode === 200 && typeof response.result === 'string' ? response.result : '';
    } catch (e) {
      return '';
    } finally {
      req.destroy();
    }
  }

  static async models(row: ProviderRec): Promise<string[]> {
    const url: string = endpoint(row.baseUrl);
    if (!url || !row.apiKey) {
      return [];
    }
    return modelIds(await ModelQuery.get(url + '/models', row.apiKey));
  }

  static async balance(row: ProviderRec): Promise<string> {
    const reading: BalanceReading = await ModelQuery.reading(row);
    return ModelQuery.label(reading);
  }

  static label(reading: BalanceReading): string {
    return reading.value === '' || !reading.unit ? reading.value : reading.value + ' ' + reading.unit;
  }

  static async reading(row: ProviderRec): Promise<BalanceReading> {
    const url: string = row.balanceUrl ?? '';
    const path: string = row.balancePath ?? '';
    if (!row.apiKey || !balanceAllowed(row.baseUrl, url, path)) {
      return { value: '', unit: '' };
    }
    return readBalance(await ModelQuery.get(url, row.apiKey), url, path);
  }
}
