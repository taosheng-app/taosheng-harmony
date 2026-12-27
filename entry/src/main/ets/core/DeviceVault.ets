import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { AtomicFile } from './AtomicFile';

const PART: number = 1000;
const MAX_PARTS: number = 32;

/** 应用配置只引用随机别名。每个加密块不超过系统限制，所有块写入后才交给调用方切换引用。 */
function attrs(id: string, n: number): asset.AssetMap {
  if (!/^[a-f0-9-]{36}$/.test(id) || !Number.isInteger(n) || n < 0 || n >= MAX_PARTS) throw new Error('invalid_ref');
  const map: asset.AssetMap = new Map();
  map.set(asset.Tag.ALIAS, new Uint8Array(AtomicFile.encodeUtf8('taosheng.device.' + id + '.' + n)));
  return map;
}

interface SecretDocument {
  scope: string;
  value: string;
}

export class DeviceVault {
  static put(scope: string, value: string): string {
    if (!scope || !value) throw new Error('missing_secret');
    const doc: SecretDocument = { scope: scope, value: value };
    const bytes = new Uint8Array(AtomicFile.encodeUtf8(JSON.stringify(doc)));
    const count = Math.ceil(bytes.length / PART);
    if (count > MAX_PARTS) throw new Error('oversize');
    const id = util.generateRandomUUID(false).toLowerCase();
    let written: number = 0;
    try {
      for (let i = 0; i < count; i++) {
        const map = attrs(id, i);
        map.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
        map.set(asset.Tag.SECRET, bytes.slice(i * PART, (i + 1) * PART));
        asset.addSync(map);
        written++;
      }
      return id + '.' + count;
    } catch (_) {
      DeviceVault.release(id + '.' + written);
      throw new Error('vault');
    } finally {
      bytes.fill(0);
    }
  }

  static get(scope: string, ref: string): string {
    const parts = ref.split('.');
    const count = Number(parts[1]);
    if (parts.length !== 2 || !Number.isInteger(count) || count < 1 || count > MAX_PARTS) throw new Error('invalid_ref');
    const bytes = new Uint8Array(PART * count);
    let offset: number = 0;
    try {
      for (let i = 0; i < count; i++) {
        const q = attrs(parts[0], i);
        q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
        const result = asset.querySync(q);
        const data = result.length === 1 ? result[0].get(asset.Tag.SECRET) : undefined;
        if (!(data instanceof Uint8Array) || data.length > PART || data.length < 1 ||
          (i + 1 < count && data.length !== PART)) throw new Error('vault');
        bytes.set(data, offset);
        offset += data.length;
      }
      const raw = AtomicFile.decodeUtf8(bytes.buffer.slice(0, offset) as ArrayBuffer);
      const doc = JSON.parse(raw) as SecretDocument;
      if (doc.scope !== scope || typeof doc.value !== 'string' || !doc.value) throw new Error('vault');
      return doc.value;
    } catch (_) {
      throw new Error('vault');
    } finally {
      bytes.fill(0);
    }
  }

  static release(ref: string): void {
    const parts = ref.split('.');
    const count = Number(parts[1]);
    if (parts.length !== 2 || !Number.isInteger(count) || count < 1 || count > MAX_PARTS) return;
    for (let i = 0; i < count; i++) {
      try {
        asset.removeSync(attrs(parts[0], i));
      } catch (_) {}
    }
  }
}
