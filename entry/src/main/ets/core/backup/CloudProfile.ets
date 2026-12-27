import { common } from '@kit.AbilityKit';
import { DeviceVault } from '../DeviceVault';
import { DeviceFiles } from '../official/DeviceFiles';
import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { channelUrl, safeFolder } from '../push/ChannelRules';
import { Nutstore } from '../Nutstore';

export const NUTSTORE_DAV = 'https://dav.jianguoyun.com/dav';
export const CLOUD_KINDS: string[] = ['nutstore', 'webdav', 's3'];

export interface ObjectPreset {
  id: string;
  endpoint: string;
  regions: string[];
  pathStyle: boolean;
}

export const OBJECT_PRESETS: ObjectPreset[] = [
  { id: 'oss', endpoint: 'https://oss-{region}.aliyuncs.com',
    regions: ['cn-hangzhou', 'cn-shanghai', 'cn-beijing', 'cn-shenzhen'], pathStyle: false },
  { id: 'cos', endpoint: 'https://cos.{region}.myqcloud.com',
    regions: ['ap-guangzhou', 'ap-shanghai', 'ap-beijing', 'ap-chengdu'], pathStyle: false },
  { id: 'obs', endpoint: 'https://obs.{region}.myhuaweicloud.com',
    regions: ['cn-north-4', 'cn-east-3', 'cn-south-1'], pathStyle: false },
  { id: 'kodo', endpoint: 'https://s3.{region}.qiniucs.com',
    regions: ['cn-east-1', 'cn-east-2', 'cn-north-1', 'cn-south-1', 'ap-southeast-1'], pathStyle: true },
  { id: 'r2', endpoint: 'https://{accountId}.r2.cloudflarestorage.com', regions: ['auto'], pathStyle: true },
  { id: 'aws', endpoint: 'https://s3.{region}.amazonaws.com',
    regions: ['us-east-1', 'us-west-2', 'ap-northeast-1', 'ap-southeast-1', 'eu-central-1'], pathStyle: false },
  { id: 'b2', endpoint: 'https://s3.{region}.backblazeb2.com',
    regions: ['us-west-004', 'us-east-005', 'eu-central-003'], pathStyle: true },
  { id: 'minio', endpoint: 'http://{host}:9000', regions: ['us-east-1'], pathStyle: true },
  { id: 'custom', endpoint: '', regions: [], pathStyle: true }
];

export function endpointFor(preset: ObjectPreset, region: string, extra: string): string {
  return preset.endpoint.replace('{region}', region).replace('{host}', extra || '{host}')
    .replace('{accountId}', extra || '{accountId}');
}

export interface CloudProfile {
  kind: string;
  account: string;
  endpoint: string;
  preset: string;
  region: string;
  bucket: string;
  prefix: string;
  pathStyle: boolean;
}

export function newProfile(kind: string): CloudProfile {
  return { kind: kind, account: '', endpoint: kind === 'nutstore' ? NUTSTORE_DAV : '',
    preset: '', region: '', bucket: '', prefix: '', pathStyle: true };
}

export function cloudKey(p: CloudProfile): string {
  return hexDigest(utf8(JSON.stringify([p.kind, p.account, p.endpoint, p.preset, p.region, p.bucket, p.prefix,
    p.pathStyle ? 'path' : 'virtual'])));
}

export function checkedProfile(p: CloudProfile): CloudProfile {
  const profile = newProfile(p.kind);
  profile.endpoint = p.endpoint.trim().replace(/\/+$/, '');
  profile.account = p.account.trim();
  const url = profile.endpoint;
  if (!CLOUD_KINDS.includes(p.kind) || !profile.account || profile.account.length > 320 ||
    /[:\x00-\x1f\x7f]/.test(profile.account) || url.length > 1024 || !channelUrl(url, true) ||
    /[\x00-\x1f\x7f@\\?#]|\{\w+\}/.test(url) || /\/\.{1,2}(?:\/|$)|%(?:2e|2f|5c|0d|0a)/i.test(url) ||
    (p.kind === 'nutstore' && url !== NUTSTORE_DAV)) throw new Error('fields');
  if (p.kind === 'webdav' && p.prefix === 'legacy') profile.prefix = 'legacy';
  if (p.kind === 's3') {
    profile.endpoint = url.toLowerCase();
    profile.prefix = p.prefix.trim().replace(/^\/+|\/+$/g, '');
    profile.bucket = p.bucket.trim();
    profile.region = p.region.trim();
    profile.preset = p.preset;
    profile.pathStyle = p.pathStyle;
    const host = profile.endpoint.split('/')[2].split(':')[0];
    if (!/^https?:\/\/[^/]+$/.test(url) || !/^[a-z0-9-]{1,64}$/.test(profile.region) ||
      !OBJECT_PRESETS.some((it: ObjectPreset): boolean => it.id === p.preset) ||
      !/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/.test(profile.bucket) || profile.bucket.includes('..') ||
      (profile.prefix && (profile.prefix.length > 96 || !safeFolder(profile.prefix))) ||
      /[\s/]/.test(profile.account) || typeof profile.pathStyle !== 'boolean' ||
      (!profile.pathStyle && (host === profile.bucket || host.startsWith(profile.bucket + '.') ||
        !url.startsWith('https://') || /^[0-9.]+$/.test(host) || host === '[')) ||
      ((p.preset === 'obs' || host.endsWith('.myhuaweicloud.com')) && !url.startsWith('https://'))) {
      throw new Error('fields');
    }
  }
  return profile;
}

export interface CloudLogin {
  profile: CloudProfile;
  secret: string;
}

interface Store {
  active: string;
  refs: Record<string, string>;
}

/** Per-backend vault entries. A new backup destination never rewrites diary or push credentials. */
export class CloudProfiles {
  private readonly files: DeviceFiles;
  private readonly ctx: common.Context;

  constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.files = new DeviceFiles(ctx);
  }

  private read(): Store {
    const raw = this.files.read('backup-cloud');
    if (!raw) return { active: '', refs: {} };
    const store = JSON.parse(raw) as Store;
    if (!store.refs || !CLOUD_KINDS.includes(store.active) || !store.refs[store.active]) throw new Error('vault');
    return store;
  }

  private resolve(store: Store, kind: string): CloudLogin | undefined {
    const name = kind || store.active;
    if (name && !CLOUD_KINDS.includes(name)) return undefined;
    const ref = store.refs[name];
    if (ref) {
      const row = JSON.parse(DeviceVault.get('backup:' + name, ref)) as CloudLogin;
      if (!row.secret || row.profile.kind !== name) throw new Error('vault');
      return { profile: checkedProfile(row.profile), secret: row.secret };
    }
    if (name === 's3' || !Nutstore.load(this.ctx)) return undefined;
    // Prior builds shared the WebDAV account with diary sync. Keep the actual configured root.
    const url = Nutstore.base.replace(/\/+$/, '') + Nutstore.backupRoot.replace(/\/+$/, '');
    const legacy = url === NUTSTORE_DAV + '/Resound-Backup' ? 'nutstore' : 'webdav';
    if (name && name !== legacy) return undefined;
    const profile = newProfile(legacy);
    profile.endpoint = url.replace(/\/Resound-Backup$/, '');
    if (profile.endpoint === url) profile.prefix = 'legacy';
    profile.account = Nutstore.account;
    return { profile: checkedProfile(profile), secret: Nutstore.password };
  }

  login(): CloudLogin | undefined {
    return this.resolve(this.read(), '');
  }

  profile(kind: string = ''): CloudProfile | undefined {
    try {
      return this.resolve(this.read(), kind)?.profile;
    } catch (_) {
      return undefined;
    }
  }

  save(input: CloudProfile, secret: string): boolean {
    const store = this.read();
    const profile = checkedProfile(input);
    const kind = profile.kind;
    const old = this.profile();
    if (kind === 'nutstore' && !profile.account.includes('@')) throw new Error('fields');
    if (!secret) {
      const previous = this.resolve(store, kind);
      if (!previous || cloudKey(previous.profile) !== cloudKey(profile)) throw new Error('secret');
      secret = previous.secret;
    }
    if (!secret.trim() || secret.length > 4096 || /[\r\n]/.test(secret)) throw new Error('secret');
    const row: CloudLogin = { profile: profile, secret: secret };
    const before = store.refs[kind] || '';
    const encoded = JSON.stringify(row);
    const ref = DeviceVault.put('backup:' + kind, encoded);
    try {
      if (DeviceVault.get('backup:' + kind, ref) !== encoded) throw new Error('vault');
      store.active = kind;
      store.refs[kind] = ref;
      this.files.write('backup-cloud', JSON.stringify(store));
    } catch (_) {
      DeviceVault.release(ref);
      throw new Error('vault');
    }
    if (before) DeviceVault.release(before);
    return !old || cloudKey(old) !== cloudKey(profile);
  }
}
