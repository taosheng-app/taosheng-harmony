import { http } from '@kit.NetworkKit';
import { RawReply, ServiceFailure } from './OfficialWire';

/** 不跟随重定向。调用方在验签通过的入口上逐次签名，不转发到其他站点。 */
export class ServiceTransport {
  static async send(url: string, headers: Record<string, string>, data?: Uint8Array,
    limit: number = 4 * 1024 * 1024, timeout: number = 20000): Promise<RawReply> {
    if (!url.startsWith('https://')) throw new ServiceFailure('CONFIG_INVALID');
    const task = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: data === undefined ? http.RequestMethod.GET : http.RequestMethod.POST,
        header: headers, usingCache: false, maxRedirects: 0, maxLimit: Math.max(limit, 1024),
        expectDataType: http.HttpDataType.ARRAY_BUFFER, connectTimeout: 8000, readTimeout: timeout
      };
      if (data !== undefined) {
        options.extraData = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
      }
      const result = await task.request(url, options);
      if (!(result.result instanceof ArrayBuffer) || result.result.byteLength > limit) {
        throw new ServiceFailure('INVALID_REPLY', result.responseCode);
      }
      const replyHeaders = result.header as Record<string, string>;
      return { status: result.responseCode, data: new Uint8Array(result.result),
        ref: replyHeaders['x-ts-ref'] ?? replyHeaders['X-TS-Ref'] ?? '' };
    } catch (e) {
      if (e instanceof ServiceFailure) throw e;
      throw new ServiceFailure('NETWORK');
    } finally {
      task.destroy();
    }
  }
}
