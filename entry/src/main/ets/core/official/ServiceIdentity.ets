import { common } from '@kit.AbilityKit';
import { DeviceFiles } from './DeviceFiles';
import { DeviceSigner, asText, utf8 } from './OfficialCrypto';
import { ServiceTransport } from './ServiceTransport';
import { IdentityReply, resumeMessage, ServiceEndpoint, ServiceFailure, serviceFailure,
  validChallenge, validDevice } from './OfficialWire';

interface IdentityRecord {
  publicKey: string;
  deviceId: string;
  pending: string;
}

interface Registration {
  publicKey: string;
  challenge: string;
  platform: string;
  bundleName: string;
}

interface ResumeRequest {
  publicKey: string;
  challenge: string;
  pendingChallenge?: string;
  signature: string;
}

export class ServiceIdentity {
  private readonly files: DeviceFiles;
  private pending: Promise<string> | undefined = undefined;
  private current: string = '';

  constructor(ctx: common.Context) {
    this.files = new DeviceFiles(ctx);
  }

  private read(): IdentityRecord | undefined {
    const text = this.files.read('identity');
    if (text === '') return undefined;
    try {
      const saved = JSON.parse(text) as IdentityRecord;
      if (typeof saved.publicKey !== 'string' || !/^[A-Za-z0-9+/]{122}==$/.test(saved.publicKey)) {
        throw new ServiceFailure('IDENTITY_INVALID');
      }
      if (validDevice(saved.deviceId) && saved.pending === '') return saved;
      if (saved.deviceId === '' && validChallenge(saved.pending)) return saved;
    } catch (_) {}
    throw new ServiceFailure('IDENTITY_INVALID');
  }

  registered(): boolean {
    try {
      return validDevice(this.read()?.deviceId ?? '');
    } catch (_) {
      return false;
    }
  }

  async resolve(endpoint: ServiceEndpoint, allowRegistration: boolean): Promise<string> {
    if (this.current !== '') return this.current;
    if (!allowRegistration && !this.registered()) throw new ServiceFailure('REGISTRATION_REQUIRED');
    if (this.pending) return this.pending;
    this.pending = this.load(endpoint, allowRegistration);
    try {
      this.current = await this.pending;
      return this.current;
    } finally {
      this.pending = undefined;
    }
  }

  private async post(endpoint: ServiceEndpoint, path: string, body: string): Promise<IdentityReply> {
    const reply = await ServiceTransport.send(endpoint.api + '/v1/' + path,
      { 'Content-Type': 'application/json' }, utf8(body), 16384);
    const text = asText(reply.data);
    const failure = serviceFailure(reply.status, text, reply.ref);
    if (failure) throw failure;
    return JSON.parse(text) as IdentityReply;
  }

  private async challenge(endpoint: ServiceEndpoint): Promise<string> {
    const reply = await this.post(endpoint, 'challenges', '{}');
    const value = reply.challenge ?? '';
    if (!validChallenge(value)) throw new ServiceFailure('INVALID_REPLY');
    return value;
  }

  private save(key: string, device: string, pending: string): void {
    const record: IdentityRecord = { publicKey: key, deviceId: device, pending: pending };
    this.files.write('identity', JSON.stringify(record));
  }

  private confirm(key: string, reply: IdentityReply): string {
    const id = reply.deviceId ?? '';
    if (!validDevice(id)) throw new ServiceFailure('INVALID_REPLY');
    this.save(key, id, '');
    return id;
  }

  private async load(endpoint: ServiceEndpoint, allowRegistration: boolean): Promise<string> {
    const record = this.read();
    const exists = await DeviceSigner.exists();
    if (record && !exists) throw new ServiceFailure('KEY_UNAVAILABLE');
    if (exists) {
      const key = await DeviceSigner.publicKey();
      if (record && record.publicKey !== key) throw new ServiceFailure('IDENTITY_INVALID');
      if (record && record.deviceId !== '') return record.deviceId;

      // 注册成功但尚未收到回包时，先用同一把密钥找回，不能悄悄开另一个身份。
      const challenge = await this.challenge(endpoint);
      const request: ResumeRequest = {
        publicKey: key, challenge: challenge,
        signature: await DeviceSigner.sign(resumeMessage(challenge, record?.pending ?? ''))
      };
      if (record) request.pendingChallenge = record.pending;
      const resumed = await this.post(endpoint, 'devices/resume', JSON.stringify(request));
      if (resumed.status === 'found') return this.confirm(key, resumed);
      if (resumed.status !== 'not_found' || resumed.deviceId !== undefined) throw new ServiceFailure('INVALID_REPLY');
    }
    if (!allowRegistration) throw new ServiceFailure('REGISTRATION_REQUIRED');

    const challenge = await this.challenge(endpoint);
    if (!exists) await DeviceSigner.generate();
    const key = await DeviceSigner.publicKey();
    this.save(key, '', challenge);
    const registration: Registration = { publicKey: key, challenge: challenge,
      platform: 'harmonyos', bundleName: 'app.resound.hmos' };
    return this.confirm(key, await this.post(endpoint, 'devices/register', JSON.stringify(registration)));
  }
}
