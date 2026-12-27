import { ProviderRec, ProvidersFile } from '../ProviderStorage';
import { Values } from './VolumeSchema';

export interface ProviderTransfer {
  primary: string;
  saved: string;
  keys: Record<string, string>;
}

function portableId(id: string): boolean {
  return typeof id === 'string' && /^[a-zA-Z0-9._-]{1,96}$/.test(id) &&
    id !== 'official' && id !== 'taosheng-official' && id !== '__proto__' && id !== 'constructor';
}

function validUrl(url: string): boolean {
  // 用户配置的 HTTPS 模型服务，拒绝内嵌用户名、口令、查询参数以及片段标识。
  return typeof url === 'string' && /^https:\/\/[a-zA-Z0-9.-]+(?::\d{1,5})?(?:\/[^\s?#\\]*)?$/.test(url);
}

function portable(row: ProviderRec): boolean {
  return row && portableId(row.id) && validUrl(row.baseUrl) &&
    typeof row.model === 'string' && row.model.trim().length > 0 && typeof row.name === 'string';
}

export function transferProviders(doc: ProvidersFile): ProviderTransfer | undefined {
  const saved: Values[] = [];
  const keys: Record<string, string> = {};
  let primary = '';
  for (const row of doc.items) {
    if (!portable(row) || !row.enabled || typeof row.apiKey !== 'string' || !row.apiKey.trim()) continue;
    const name = 'key-' + row.id;
    if (keys[name] !== undefined) throw new Error('Duplicate model provider');
    const item: Record<string, Object> = {
      'id': row.id, 'name': row.name, 'baseUrl': row.baseUrl, 'model': row.model
    };
    if (row.templateId && portableId(row.templateId)) item['templateId'] = row.templateId;
    keys[name] = row.apiKey;
    saved.push(item);
    if (!primary || row.id === doc.primary) primary = row.id;
  }
  if (!primary) return undefined;
  return { saved: JSON.stringify(saved), primary: primary, keys: keys };
}

export function restoreProviders(saved: string, primary: string, secrets: Values): ProviderRec[] {
  if (!saved || !Object.keys(secrets).length) return [];
  const data = JSON.parse(saved) as ProviderRec[];
  if (!Array.isArray(data)) throw new Error('Invalid model list');
  const items: ProviderRec[] = [];
  const seen = new Set<string>();
  for (const row of data) {
    if (!portable(row)) continue;
    const key = secrets['key-' + row.id];
    // 自定义请求头和登录会话依赖原设备的服务插件，不能只迁移其中一个字段。
    if (typeof key !== 'string' || !key.trim() || secrets['headers-' + row.id]) continue;
    if (seen.has(row.id)) throw new Error('Duplicate model provider');
    seen.add(row.id);
    const item: ProviderRec = {
      id: row.id, name: row.name || row.id, baseUrl: row.baseUrl, apiKey: key, model: row.model,
      enabled: true, templateId: row.templateId && portableId(row.templateId) ? row.templateId : undefined
    };
    if (item.id === primary) items.unshift(item);
    else items.push(item);
  }
  return items;
}
