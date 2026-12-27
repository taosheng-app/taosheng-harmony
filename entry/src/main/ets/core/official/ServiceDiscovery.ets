import { common } from '@kit.AbilityKit';
import { asText, base64, unbase64, verifyServiceFile } from './OfficialCrypto';
import { ServiceTransport } from './ServiceTransport';
import { DeviceFiles } from './DeviceFiles';
import { parseEndpoint, ServiceEndpoint, ServiceFailure } from './OfficialWire';

const SOURCES: string[] = [
  'https://www.taosheng.app/official-service.json',
  'https://modelscope.cn/models/OpenRecode/TaoSheng-releases/resolve/master/official-service.json'
];

interface SignedSource {
  payload: string;
  signature: string;
}

export class ServiceDiscovery {
  private readonly files: DeviceFiles;
  private readonly ctx: common.Context;
  private current: ServiceEndpoint | undefined = undefined;
  private validUntil: number = 0;
  private pending: Promise<ServiceEndpoint> | undefined = undefined;

  constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.files = new DeviceFiles(ctx);
  }

  async resolve(): Promise<ServiceEndpoint> {
    if (this.current && Date.now() < this.validUntil) return this.current;
    if (this.pending) return this.pending;
    this.pending = this.load();
    try {
      return await this.pending;
    } finally {
      this.pending = undefined;
    }
  }

  private async validate(bytes: Uint8Array, proof: Uint8Array): Promise<ServiceEndpoint> {
    if (bytes.length < 2 || bytes.length > 65536 || !await verifyServiceFile(this.ctx, bytes, proof)) {
      throw new ServiceFailure('CONFIG_INVALID');
    }
    return parseEndpoint(asText(bytes));
  }

  private async load(): Promise<ServiceEndpoint> {
    for (const source of SOURCES) {
      try {
        const file = await ServiceTransport.send(source, {}, undefined, 65536, 8000);
        if (file.status !== 200) continue;
        const signature = await ServiceTransport.send(source + '.sig', {}, undefined, 128, 8000);
        if (signature.status !== 200) continue;
        const endpoint = await this.validate(file.data, signature.data);
        const cache: SignedSource = { payload: base64(file.data), signature: base64(signature.data) };
        try {
          this.files.write('discovery', JSON.stringify(cache));
        } catch (_) {}
        this.current = endpoint;
        this.validUntil = Date.now() + 3600000;
        return endpoint;
      } catch (_) {}
    }
    try {
      const cache = JSON.parse(this.files.read('discovery')) as SignedSource;
      const cached = await this.validate(unbase64(cache.payload), unbase64(cache.signature));
      this.current = cached;
      this.validUntil = Date.now() + 60000;
      return cached;
    } catch (_) {
      throw new ServiceFailure('SERVICE_UNAVAILABLE');
    }
  }
}
