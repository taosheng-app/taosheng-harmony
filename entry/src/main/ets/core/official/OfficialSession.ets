import { Modules, Part } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { BuildInfo } from '../BuildInfo';
import { ServiceIdentity } from './ServiceIdentity';
import { asText, hexDigest, uniqueNonce, utf8 } from './OfficialCrypto';
import { ServiceDiscovery } from './ServiceDiscovery';
import { ServiceTransport } from './ServiceTransport';
import { ServiceEndpoint, ServiceFailure, serviceFailure, servicePath, signatureMessage } from './OfficialWire';

export interface OfficialRequest {
  path: string;
  body?: string;
  data?: Uint8Array;
  contentType?: string;
  timeout?: number;
  allowRegistration?: boolean;
  headers?: Record<string, string>;
  beforeSend?: () => void;
  receive?: (raw: string) => void;
}

/** 用户主动发起的操作才可建立身份。定时刷新只读已存在的身份。 */
export class OfficialSession {
  private static instance: OfficialSession | undefined = undefined;
  private readonly identity: ServiceIdentity;
  private readonly discovery: ServiceDiscovery;
  private offset: number = 0;

  constructor(ctx: common.Context) {
    this.identity = new ServiceIdentity(ctx);
    this.discovery = new ServiceDiscovery(ctx);
  }

  static get(ctx: common.Context): OfficialSession {
    if (!OfficialSession.instance) OfficialSession.instance = new OfficialSession(ctx.getApplicationContext());
    return OfficialSession.instance;
  }

  replaceIdentity(): void {
    this.identity.replace();
  }

  registered(): boolean {
    return this.identity.registered();
  }

  async endpoint(): Promise<ServiceEndpoint> {
    if (!Modules.has(Part.Official)) throw new ServiceFailure('FEATURE_DISABLED');
    return this.resolveEndpoint();
  }

  private async resolveEndpoint(): Promise<ServiceEndpoint> {
    const target = await this.discovery.resolve();
    if (target.minimum && target.minimum > BuildInfo.versionCode()) throw new ServiceFailure('UPDATE_REQUIRED');
    return target;
  }

  async readPublic(path: string): Promise<string> {
    if (!['/v1/catalog', '/v1/processors'].includes(path)) throw new ServiceFailure('INVALID_REQUEST');
    const api = await this.endpoint();
    const response = await ServiceTransport.send(api.api + path,
      { 'Accept-Language': UiLanguage.locale, 'Accept': 'application/json' });
    const raw = asText(response.data);
    const failure = serviceFailure(response.status, raw, response.ref);
    if (failure) throw failure;
    return raw;
  }

  async request(input: OfficialRequest): Promise<string> {
    const path = servicePath(input.path);
    if (!Modules.request(path)) throw new ServiceFailure('FEATURE_DISABLED');
    const allow = input.allowRegistration === true;
    if (!allow && !this.registered()) throw new ServiceFailure('REGISTRATION_REQUIRED');
    const api = await this.resolveEndpoint();
    const id = await this.identity.resolve(api, allow);
    const body = input.data ?? (input.body === undefined ? undefined : utf8(input.body));
    const method = body === undefined ? 'GET' : 'POST';
    const digest = hexDigest(body ?? new Uint8Array(0));
    for (let attempt = 0; attempt < 2; attempt++) {
      const now = Date.now() + this.offset;
      const nonce = uniqueNonce();
      const signed = await this.identity.sign(id, signatureMessage(method, api.prefix + path, now, nonce, digest));
      const headers: Record<string, string> = {
        'X-TS-Device': id, 'X-TS-Time': String(now), 'X-TS-Nonce': nonce, 'X-TS-Signature': signed,
        'Accept-Language': UiLanguage.locale, 'Accept': 'application/json'
      };
      if (body !== undefined) headers['Content-Type'] = input.contentType ?? 'application/json';
      if (input.headers) {
        const keys = Object.keys(input.headers);
        for (const key of keys) {
          if ((key !== 'X-TS-Run' && !/^X-TaoEcho-[a-zA-Z0-9-]+$/.test(key)) || /[\r\n]/.test(input.headers[key])) {
            throw new ServiceFailure('INVALID_REQUEST');
          }
          headers[key] = input.headers[key];
        }
      }
      input.beforeSend?.();
      const reply = await ServiceTransport.send(api.api + path, headers, body, 4 * 1024 * 1024, input.timeout ?? 20000);
      const text = asText(reply.data);
      const error = serviceFailure(reply.status, text, reply.ref);
      if (error?.code !== 'CLOCK_SKEW') input.receive?.(text);
      if (!error) return text;
      if (attempt === 0 && error.code === 'CLOCK_SKEW' && error.serverTime > 0) {
        this.offset = error.serverTime - Date.now();
        continue;
      }
      throw error;
    }
    throw new ServiceFailure('SERVICE_FAILED');
  }
}
