import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { asText, utf8 } from '../official/OfficialCrypto';

export interface Outgoing {
  url: string;
  method: string;
  headers: Record<string, string>;
  body?: Uint8Array;
}

export interface HttpReply {
  status: number;
  text: string;
  etag: string;
  bytes: Uint8Array;
}

export function bytesHex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) out += bytes[i].toString(16).padStart(2, '0');
  return out;
}

export function mac256(key: Uint8Array, message: string): Uint8Array {
  const secret = cryptoFramework.createSymKeyGenerator('HMAC').convertKeySync({ data: key });
  try {
    const mac = cryptoFramework.createMac('SHA256');
    mac.initSync(secret);
    if (message !== '') mac.updateSync({ data: utf8(message) });
    return mac.doFinalSync().data;
  } finally {
    secret.clearMem();
  }
}

export function post(url: string, text: string, type: string = 'application/json; charset=utf-8'): Outgoing {
  return { method: 'POST', url: url, body: utf8(text), headers: { 'Content-Type': type } };
}

export function httpResult(status: number): string {
  if (status === 401 || status === 403) return 'auth';
  if (status === 404) return 'missing';
  if (status === 409 || status === 412) return 'conflict';
  if (status === 413) return 'size';
  if (status === 429) return 'limited';
  if (status >= 500) return 'unavailable';
  return 'rejected';
}

/** 无重定向、无缓存。异常只保留分类，不把凭据、网址和返回正文写入本地日志。 */
export class PushHttp {
  static async send(req: Outgoing, accept: number[] = [], responseBody: boolean = true,
    binary: boolean = false): Promise<HttpReply> {
    const task = http.createHttp();
    try {
      let method = http.RequestMethod.POST;
      if (req.method === 'GET') method = http.RequestMethod.GET;
      if (req.method === 'HEAD') method = http.RequestMethod.HEAD;
      if (req.method === 'PUT') method = http.RequestMethod.PUT;
      if (req.method === 'PATCH') method = http.RequestMethod.PATCH;
      const options: http.HttpRequestOptions = {
        method: method, header: req.headers, maxRedirects: 0, usingCache: false, connectTimeout: 10000,
        readTimeout: 30000, maxLimit: (binary ? 32 : 4) * 1024 * 1024, expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      if (req.method === 'MKCOL') options.customMethod = req.method;
      else if (method !== req.method) throw new Error('rejected');
      const body = req.body;
      if (body) options.extraData = body.buffer.slice(body.byteOffset, body.byteOffset + body.byteLength) as ArrayBuffer;
      const response = await task.request(req.url, options);
      const status = response.responseCode;
      const headers = response.header as Record<string, string>;
      if ((status < 200 || status >= 300) && !accept.includes(status)) throw new Error(httpResult(status));
      const bytes = response.result instanceof ArrayBuffer ? new Uint8Array(response.result) : new Uint8Array(0);
      const text = !binary && responseBody && bytes.length > 0 ? asText(bytes) : '';
      return { status: status, text: text, etag: headers['etag'] ?? headers['ETag'] ?? '', bytes: bytes };
    } catch (e) {
      const code = (e as Error).message;
      if (['auth', 'missing', 'conflict', 'size', 'limited', 'unavailable', 'rejected'].includes(code)) {
        throw new Error(code);
      }
      throw new Error('network');
    } finally {
      task.destroy();
    }
  }
}
