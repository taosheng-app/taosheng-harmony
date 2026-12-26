/** 模型凭据只在首次解锁后可用。磁盘清单原子切换后才回收旧凭据。 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';

export interface ProviderRec {
  id: string;
  name: string;
  baseUrl: string;
  apiKey: string;
  model: string;
  enabled: boolean;
  keyRef?: string;
  templateId?: string;
  balanceUrl?: string;
  balancePath?: string;
}

export interface ProvidersFile {
  primary: string;
  items: ProviderRec[];
  lastSwitchAt: number;
  lastSwitchFeature: string;
  lastSwitchModel: string;
  lastSwitchReason: string;
}

interface BoundKey {
  id: string;
  baseUrl: string;
  apiKey: string;
}

function alias(ref: string): asset.AssetMap {
  if (!/^[a-fA-F0-9-]{36}$/.test(ref)) {
    throw new Error('invalid_key_reference');
  }
  const attrs: asset.AssetMap = new Map();
  attrs.set(asset.Tag.ALIAS, new Uint8Array(AtomicFile.encodeUtf8('provider.' + ref)));
  return attrs;
}

function createKey(rec: ProviderRec): string {
  const ref: string = util.generateRandomUUID(false);
  const attrs: asset.AssetMap = alias(ref);
  const key: BoundKey = { id: rec.id, baseUrl: rec.baseUrl, apiKey: rec.apiKey };
  attrs.set(asset.Tag.SECRET, new Uint8Array(AtomicFile.encodeUtf8(JSON.stringify(key))));
  attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
  asset.addSync(attrs);
  return ref;
}

function readKey(ref: string, rec: ProviderRec): string {
  const attrs: asset.AssetMap = alias(ref);
  attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  const list: asset.AssetMap[] = asset.querySync(attrs);
  const data: asset.Value | undefined = list.length === 1 ? list[0].get(asset.Tag.SECRET) : undefined;
  if (!(data instanceof Uint8Array)) {
    throw new Error('missing_key');
  }
  const raw: ArrayBuffer = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
  const key: BoundKey = JSON.parse(AtomicFile.decodeUtf8(raw)) as BoundKey;
  if (key.id !== rec.id || key.baseUrl !== rec.baseUrl || typeof key.apiKey !== 'string' || !key.apiKey) {
    throw new Error('wrong_key_binding');
  }
  return key.apiKey;
}

function release(ref: string): void {
  try {
    asset.removeSync(alias(ref));
  } catch (e) {
    // 已完成清单切换，不再引用的旧项不得影响新清单可读性。
  }
}

function copyMeta(data: ProvidersFile, items: ProviderRec[]): ProvidersFile {
  return {
    items: items, primary: data.primary ?? '', lastSwitchAt: data.lastSwitchAt ?? 0,
    lastSwitchFeature: data.lastSwitchFeature ?? '', lastSwitchModel: data.lastSwitchModel ?? '',
    lastSwitchReason: data.lastSwitchReason ?? '',
  };
}

export class ProviderStorage {
  static read(path: string): ProvidersFile | undefined {
    AtomicFile.recover(path);
    if (!fileIo.accessSync(path)) {
      if (fileIo.accessSync(path + '.bak')) {
        throw new Error('provider_recovery_pending');
      }
      return undefined;
    }
    const data: ProvidersFile = JSON.parse(AtomicFile.readText(path)) as ProvidersFile;
    if (!Array.isArray(data.items)) {
      throw new Error('invalid_provider_list');
    }
    const seen: Set<string> = new Set();
    for (let row of data.items) {
      if (!row || typeof row.id !== 'string' || !row.id || seen.has(row.id) || typeof row.baseUrl !== 'string' ||
        (row.templateId !== undefined && typeof row.templateId !== 'string') ||
        (row.balanceUrl !== undefined && typeof row.balanceUrl !== 'string') ||
        (row.balancePath !== undefined && typeof row.balancePath !== 'string') ||
        typeof row.name !== 'string' || typeof row.model !== 'string' || typeof row.apiKey !== 'string' ||
        (row.enabled !== undefined && typeof row.enabled !== 'boolean')) {
        throw new Error('invalid_provider_record');
      }
      seen.add(row.id);
      if (row.keyRef !== undefined) {
        row.apiKey = readKey(row.keyRef, row);
      }
      row.enabled = row.enabled !== false;
    }
    return data;
  }

  /** 支持旧版与跨端导入的明文结构。自动迁移和保存都必须先读完整个旧清单。 */
  static write(path: string, next: ProvidersFile): void {
    const old: ProvidersFile | undefined = ProviderStorage.read(path);
    const previous: ProviderRec[] = old ? old.items : [];
    const keep: Set<string> = new Set();
    const created: string[] = [];
    const items: ProviderRec[] = [];
    try {
      for (let row of next.items) {
        const meta: ProviderRec = {
          id: row.id, name: row.name, baseUrl: row.baseUrl, model: row.model, enabled: row.enabled, apiKey: '',
          templateId: row.templateId, balanceUrl: row.balanceUrl, balancePath: row.balancePath,
        };
        if (row.apiKey !== '') {
          const same: ProviderRec | undefined = previous.find((r: ProviderRec): boolean =>
            r.id === row.id && r.baseUrl === row.baseUrl && r.apiKey === row.apiKey);
          let ref: string = same?.keyRef ?? '';
          if (ref === '') {
            ref = createKey(row);
            created.push(ref);
            if (readKey(ref, row) !== row.apiKey) {
              throw new Error('key_not_saved');
            }
          }
          meta.keyRef = ref;
          keep.add(ref);
        }
        items.push(meta);
      }
      AtomicFile.writeText(path, JSON.stringify(copyMeta(next, items)));
    } catch (e) {
      for (let ref of created) {
        release(ref);
      }
      throw new Error('provider_write_failed');
    }
    // 磁盘提交成功后才能发布新引用，避免失败时把未写入的凭据当成当前账号。
    for (let i = 0; i < items.length; i++) {
      next.items[i].keyRef = items[i].keyRef;
    }
    for (let row of previous) {
      if (row.keyRef && !keep.has(row.keyRef)) {
        release(row.keyRef);
      }
    }
  }

  /** 供已有的口令加密备份流程使用。设备内引用不能带到另一台手机。 */
  static stageEncryptedBackup(source: string, destination: string, encrypted: boolean): void {
    if (!encrypted || source === destination) {
      throw new Error('private_provider_file');
    }
    const data: ProvidersFile | undefined = ProviderStorage.read(source);
    if (!data) {
      throw new Error('missing_provider_file');
    }
    for (let row of data.items) {
      row.keyRef = undefined;
    }
    AtomicFile.writeText(destination, JSON.stringify(data));
  }

  static remove(path: string): void {
    const old: ProvidersFile | undefined = ProviderStorage.read(path);
    if (old) {
      fileIo.unlinkSync(path);
      for (let row of old.items) {
        if (row.keyRef) {
          release(row.keyRef);
        }
      }
    }
  }
}
