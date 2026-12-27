/** 与涛声跨端协议一致，签名包含原始查询串和实际发送的请求体摘要。 */
export interface RawReply {
  status: number;
  data: Uint8Array;
  ref: string;
}

export interface ServiceNotice {
  id: string;
  text: string;
  title?: string;
  level?: string;
  effectiveAt?: number;
  endsAt?: number;
  audience?: string;
}

export interface ServiceEndpoint {
  switches?: Record<string, boolean>;
  minimum?: number;
  notices?: ServiceNotice[];
  api: string;
  prefix: string;
}

export interface ServiceError {
  code?: string;
  serverTime?: number;
}

export interface Envelope {
  error?: ServiceError;
  serverTime?: number;
}

export interface IdentityReply extends Envelope {
  deviceId?: string;
  status?: string;
  challenge?: string;
}

export class ServiceFailure extends Error {
  code: string;
  status: number;
  ref: string;
  serverTime: number;

  constructor(code: string, status: number = 0, ref: string = '', serverTime: number = 0) {
    super(code);
    this.code = code;
    this.status = status;
    this.ref = /^E-[A-Z0-9]{8,16}$/.test(ref) ? ref : '';
    this.serverTime = serverTime;
  }
}

interface DiscoveryDocument {
  api: string;
  minVersionCode?: number;
  notices?: ServiceNotice[];
  switches?: Record<string, boolean>;
}

export function parseEndpoint(payload: string): ServiceEndpoint {
  const doc = JSON.parse(payload) as DiscoveryDocument;
  if (typeof doc.api !== 'string' || doc.api.length > 500 ||
    !/^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?(?:\/[A-Za-z0-9_-]+)*\/?$/.test(doc.api)) {
    throw new ServiceFailure('CONFIG_INVALID');
  }
  const api = doc.api.replace(/\/$/, '');
  const offset = api.indexOf('/', 8);
  if (doc.minVersionCode !== undefined && (!Number.isSafeInteger(doc.minVersionCode) || doc.minVersionCode < 0)) {
    throw new ServiceFailure('CONFIG_INVALID');
  }
  return { api: api, prefix: offset < 0 ? '' : api.substring(offset),
    switches: doc.switches, minimum: doc.minVersionCode, notices: doc.notices };
}

export function servicePath(path: string): string {
  if (!/^\/v1\/[A-Za-z0-9_-]+(?:\/[A-Za-z0-9_-]+)*(?:\?[A-Za-z0-9_=&%.-]+)?$/.test(path) || path.length > 1024) {
    throw new ServiceFailure('INVALID_REQUEST');
  }
  return path;
}

export function signatureMessage(method: string, target: string, time: number, nonce: string, hash: string): string {
  return [method, target, String(time), nonce, hash].join('\n');
}

export function resumeMessage(challenge: string, pending: string): string {
  return ['app.resound:official:resume:v1', challenge, pending].join('\n');
}

export function serviceFailure(status: number, body: string, ref: string): ServiceFailure | undefined {
  let parsed: Envelope | undefined = undefined;
  try {
    parsed = JSON.parse(body) as Envelope;
  } catch (_) {}
  if (status >= 200 && status < 300 && !parsed?.error) return undefined;
  const error = parsed?.error;
  const time = parsed?.serverTime ?? error?.serverTime ?? 0;
  const code = typeof error?.code === 'string' && /^[A-Z_0-9]{1,64}$/.test(error.code) ? error.code : 'SERVICE_FAILED';
  return new ServiceFailure(code, status, ref, Number.isSafeInteger(time) && time > 0 ? time : 0);
}

export function validDevice(id: string): boolean {
  return typeof id === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(id);
}

export function validChallenge(challenge: string): boolean {
  return typeof challenge === 'string' && /^[A-Za-z0-9+/]{43}=$/.test(challenge);
}
