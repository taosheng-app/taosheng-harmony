import { Modules, Part } from './modules/Modules';
/** 整理模型、主备顺序及连通性。设备凭据与备份兼容交给 ProviderStorage。 */
import { common } from '@kit.AbilityKit';
import { applyModelOptions, ModelRequest } from './ModelProtocol';
import { ProviderRec, ProvidersFile, ProviderStorage } from './ProviderStorage';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LocalSecrets, LocalSecretsData, ProviderLocal } from './LocalSecrets';

export { ProviderRec } from './ProviderStorage';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export interface TestResult {
  ok: boolean;
  ms: number;
  msg: string;
}

interface TestMsg {
  role: string;
  content: string;
}

interface TestBody extends ModelRequest {
  messages: TestMsg[];
}

interface ProbeChoice {
  message?: TestMsg;
}

interface ProbeResponse {
  choices?: ProbeChoice[];
}

/** 反向代理的 HTML 登录页和 200 内的业务错误都不能当成连接通过。 */
export function acceptsModelResponse(text: string): boolean {
  try {
    const obj = JSON.parse(text) as ProbeResponse;
    const content: string | undefined = obj.choices?.[0]?.message?.content;
    return typeof content === 'string' && content.trim() !== '';
  } catch (e) {
    return false;
  }
}

export class Providers {
  static items: ProviderRec[] = [];
  static primary: string = '';
  static loaded: boolean = false;
  /** #246 对齐原版 LlmFailover.latestSwitch：最近一次自动换备用。 */
  static lastSwitchAt: number = 0;
  static lastSwitchFeature: string = '';
  static lastSwitchModel: string = '';
  static lastSwitchReason: string = '';

  private static path(ctx: common.Context): string {
    return `${ctx.filesDir}/providers.json`;
  }

  static readFailed: boolean = false;

  static load(ctx: common.Context): void {
    if (Providers.loaded) {
      return;
    }
    let obj: ProvidersFile | undefined = undefined;
    try {
      obj = ProviderStorage.read(Providers.path(ctx));
    } catch (e) {
      Providers.readFailed = true;
      log('providers_read_error', 1);
      return;
    }
    Providers.readFailed = false;
    Providers.items = obj ? obj.items : [];
    Providers.primary = obj?.primary ?? '';
    Providers.lastSwitchAt = obj?.lastSwitchAt ?? 0;
    Providers.lastSwitchFeature = obj?.lastSwitchFeature ?? '';
    Providers.lastSwitchModel = obj?.lastSwitchModel ?? '';
    Providers.lastSwitchReason = obj?.lastSwitchReason ?? '';
    Providers.loaded = true;
    if (!obj) {
      Providers.importSecrets(ctx);
    } else if (obj.items.some((r: ProviderRec): boolean => r.apiKey !== '' && !r.keyRef)) {
      // 迁移失败仍能读取旧文件，下一次冷启动重试。
      Providers.save(ctx);
    }
    if (Providers.primary === '' && Providers.ordered().length > 0) {
      Providers.primary = Providers.ordered()[0].id;
    }
    log('providers_loaded', Providers.items.length);
  }

  /** 从本机私有密钥导入初值；只在没有用户配置时执行一次，之后以内置为初值。 */
  private static importSecrets(ctx: common.Context): void {
    try {
      const d: LocalSecretsData = LocalSecrets.load(ctx);
      const list: ProviderRec[] = [];
      const mm: ProviderLocal = d.minimax;
      if (mm.baseUrl !== '' && mm.apiKey !== '') {
        list.push({
          id: 'minimax', name: 'MiniMax', baseUrl: mm.baseUrl,
          apiKey: mm.apiKey,
          model: mm.model !== '' ? mm.model : 'MiniMax-M3.1-Flash',
          enabled: true,
        });
      }
      const ark: ProviderLocal = d.ark;
      if (ark.baseUrl !== '' && ark.apiKey !== '') {
        list.push({
          id: 'ark', name: '火山方舟', baseUrl: ark.baseUrl,
          apiKey: ark.apiKey,
          model: ark.model !== '' ? ark.model : 'ark-code-latest',
          enabled: true,
        });
      }
      Providers.items = list;
      Providers.primary = list.length > 0 ? list[0].id : '';
      if (list.length > 0) {
        Providers.save(ctx);
      }
      log('providers_imported', list.length);
    } catch (e) {
      log('providers_import_error', `${e}`);
    }
  }

  private static save(ctx: common.Context): boolean {
    if (!Providers.loaded || Providers.readFailed) {
      return false;
    }
    try {
      const obj: ProvidersFile = {
        primary: Providers.primary,
        items: Providers.items,
        lastSwitchAt: Providers.lastSwitchAt,
        lastSwitchFeature: Providers.lastSwitchFeature,
        lastSwitchModel: Providers.lastSwitchModel,
        lastSwitchReason: Providers.lastSwitchReason,
      };
      ProviderStorage.write(Providers.path(ctx), obj);
      log('providers_saved', Providers.items.length);
      return true;
    } catch (e) {
      log('providers_save_error', 1);
      return false;
    }
  }

  /** 主用排第一，其余按原顺序；停用的不参与。整理链路就是按这个顺序试。 */
  static ordered(): ProviderRec[] {
    const out: ProviderRec[] = [];
    const rest: ProviderRec[] = [];
    for (let i = 0; i < Providers.items.length; i++) {
      const r: ProviderRec = Providers.items[i];
      // 四项不全的（正在编辑的新卡）不进链路：拿空地址去请求只会白白多一次失败。
      if (!r.enabled || r.baseUrl === '' || r.apiKey === '' || r.model === '') {
        continue;
      }
      if (r.id === Providers.primary) {
        out.push(r);
      } else {
        rest.push(r);
      }
    }
    for (let i = 0; i < rest.length; i++) {
      out.push(rest[i]);
    }
    return out;
  }

  static byId(id: string): ProviderRec | undefined {
    for (let i = 0; i < Providers.items.length; i++) {
      if (Providers.items[i].id === id) {
        return Providers.items[i];
      }
    }
    return undefined;
  }

  static setPrimary(ctx: common.Context, id: string): boolean {
    const r: ProviderRec | undefined = Providers.byId(id);
    if (!r || !r.enabled || r.apiKey === '') {
      return false;
    }
    const old: string = Providers.primary;
    Providers.primary = id;
    if (!Providers.save(ctx)) {
      Providers.primary = old;
      return false;
    }
    return true;
  }

  /**
   * #246 对齐原版「上移」：只调整备用之间的顺序，当前主用不参与。
   * idle: 已保存可用列表（主用在第一，其余按 items 顺序）。
   */
  static moveUp(ctx: common.Context, id: string): boolean {
    const list: ProviderRec[] = Providers.ordered();
    let pos: number = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        pos = i;
        break;
      }
    }
    if (pos <= 1) {
      return false;
    }
    const curId: string = list[pos].id;
    const prevId: string = list[pos - 1].id;
    let ic: number = -1;
    let ip: number = -1;
    for (let i = 0; i < Providers.items.length; i++) {
      if (Providers.items[i].id === curId) {
        ic = i;
      } else if (Providers.items[i].id === prevId) {
        ip = i;
      }
    }
    if (ic < 0 || ip < 0) {
      return false;
    }
    const tmp: ProviderRec = Providers.items[ic];
    Providers.items[ic] = Providers.items[ip];
    Providers.items[ip] = tmp;
    if (!Providers.save(ctx)) {
      Providers.items[ip] = Providers.items[ic];
      Providers.items[ic] = tmp;
      return false;
    }
    log('providers_move_up', `${curId}->${pos - 1}`);
    return true;
  }

  /** 记录最近一次自动换备用，供设置页显示警告行。 */
  static noteSwitch(ctx: common.Context, feature: string, model: string, rawReason: string): void {
    Providers.lastSwitchAt = Date.now();
    Providers.lastSwitchFeature = feature;
    Providers.lastSwitchModel = model;
    Providers.lastSwitchReason = Providers.reasonText(rawReason);
    Providers.save(ctx);
    log('llm_failover_switch', `${feature}:${model}:${Providers.lastSwitchReason}`);
  }

  static reasonText(raw: string): string {
    const s: string = raw.toLowerCase();
    if (s.includes('429') || s.includes('余额') || s.includes('quota') || s.includes('额度')) {
      return '余额不足或额度用完';
    }
    if (s.includes('401') || s.includes('403') || s.includes('key') || s.includes('密钥')) {
      return '密钥失效';
    }
    if (s.includes('timeout') || s.includes('超时') || s.includes('2300028')) {
      return '网络超时';
    }
    if (s.includes('解析') || s.includes('json') || s.includes('格式')) {
      return '返回格式异常';
    }
    return '调用出错';
  }

  /** 原版最新切换提示：HH:mm 功能由 实际模型 生成（原因），超过 24 小时不再显示。 */
  static lastSwitchText(): string {
    if (Providers.lastSwitchAt <= 0) {
      return '';
    }
    if (Date.now() - Providers.lastSwitchAt > 86400000) {
      return '';
    }
    const d: Date = new Date(Providers.lastSwitchAt);
    const hm: string = `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
    return `${hm} ${Providers.lastSwitchFeature}由 ${Providers.lastSwitchModel} 生成（${Providers.lastSwitchReason}）`;
  }

  static toggle(ctx: common.Context, id: string, on: boolean): boolean {
    const r: ProviderRec | undefined = Providers.byId(id);
    if (r === undefined) {
      return false;
    }
    const onCount: number = Providers.ordered().length;
    if (!on && r.enabled && onCount <= 1) {
      // 全关掉等于把整理功能关掉，不让手滑。
      return false;
    }
    const enabled: boolean = r.enabled;
    const primary: string = Providers.primary;
    r.enabled = on;
    if (!on && Providers.primary === id) {
      const rest: ProviderRec[] = Providers.ordered();
      Providers.primary = rest.length > 0 ? rest[0].id : '';
    }
    if (!Providers.save(ctx)) {
      r.enabled = enabled;
      Providers.primary = primary;
      return false;
    }
    return true;
  }

  /** 新增或更新一条；baseUrl 允许不带 /v1（调用方拼 /chat/completions，这里统一去掉尾部斜杠）。 */
  static upsert(ctx: common.Context, rec: ProviderRec): boolean {
    Providers.load(ctx);
    if (Providers.readFailed || !rec.id) {
      return false;
    }
    const clean: ProviderRec = {
      id: rec.id, name: rec.name.trim(), baseUrl: rec.baseUrl.trim(),
      apiKey: rec.apiKey.trim(), model: rec.model.trim(), enabled: rec.enabled,
      templateId: rec.templateId, balanceUrl: rec.balanceUrl?.trim(), balancePath: rec.balancePath?.trim(),
    };
    if (clean.name === '' || clean.baseUrl === '' || clean.apiKey === '' || clean.model === '') {
      return false;
    }
    while (clean.baseUrl.endsWith('/')) {
      clean.baseUrl = clean.baseUrl.substring(0, clean.baseUrl.length - 1);
    }
    if (!clean.baseUrl.startsWith('http://') && !clean.baseUrl.startsWith('https://')) {
      return false;
    }
    const old: ProviderRec[] = Providers.items.slice();
    const primary: string = Providers.primary;
    let hit: boolean = false;
    for (let i = 0; i < Providers.items.length; i++) {
      if (Providers.items[i].id === clean.id) {
        Providers.items[i] = clean;
        hit = true;
        break;
      }
    }
    if (!hit) {
      Providers.items.push(clean);
    }
    if (primary === '' || !Providers.ordered().some((r: ProviderRec): boolean => r.id === primary)) {
      Providers.primary = Providers.ordered()[0]?.id ?? '';
    }
    if (!Providers.save(ctx)) {
      Providers.items = old;
      Providers.primary = primary;
      return false;
    }
    return true;
  }

  static addCustom(ctx: common.Context): ProviderRec {
    // 名称留空：预填“自定义模型”会让用户输入拼在后面变成“自定义模型火山方舟”。
    const rec: ProviderRec = {
      id: `custom_${Date.now()}`,
      name: '',
      baseUrl: '',
      apiKey: '',
      model: '',
      enabled: true,
    };
    return rec;
  }

  static remove(ctx: common.Context, id: string): boolean {
    const next: ProviderRec[] = [];
    for (let i = 0; i < Providers.items.length; i++) {
      if (Providers.items[i].id !== id) {
        next.push(Providers.items[i]);
      }
    }
    if (next.length === Providers.items.length) {
      return false;
    }
    const old: ProviderRec[] = Providers.items;
    const primary: string = Providers.primary;
    Providers.items = next;
    if (primary === id) {
      Providers.primary = Providers.ordered()[0]?.id ?? '';
    }
    if (!Providers.save(ctx)) {
      Providers.items = old;
      Providers.primary = primary;
      return false;
    }
    return true;
  }

  /** 仅用户主动恢复默认时执行。 */
  static reset(ctx: common.Context): boolean {
    try {
      ProviderStorage.remove(Providers.path(ctx));
    } catch (e) {
      log('providers_reset_error', 1);
      return false;
    }
    Providers.loaded = false;
    Providers.load(ctx);
    return !Providers.readFailed;
  }

  static mask(key: string): string {
    if (key.length <= 8) {
      return '********';
    }
    return `${key.substring(0, 4)}****${key.substring(key.length - 4)}`;
  }

  /**
   * 连通性测试：发一句最短的对话请求，看这个 baseUrl/key/model 到底能不能用。
   * 比“余额查询”有用——余额查不了（各家计费接口不公开/需企业权限），
   * 能不能通、多久通、报什么错，才是排障真正要看的东西。
   */
  static async test(rec: ProviderRec): Promise<TestResult> {
    if (!Modules.has(Part.Models)) return { ok: false, ms: 0, msg: 'feature_unavailable' };
    const req: http.HttpRequest = http.createHttp();
    const t0: number = Date.now();
    try {
      const msg: TestMsg = { role: 'user', content: '只回复两个字：可用' };
      const payload: TestBody = {
        model: rec.model,
        messages: [msg],
        max_tokens: 128,
        temperature: 0,
      };
      applyModelOptions(rec.baseUrl, payload);
      const body: string = JSON.stringify(payload);
      const resp: http.HttpResponse = await req.request(`${rec.baseUrl}/chat/completions`, {
        method: http.RequestMethod.POST,
        header: {
          'Authorization': `Bearer ${rec.apiKey}`,
          'Content-Type': 'application/json',
        },
        extraData: body,
        maxRedirects: 0,
        connectTimeout: 15000,
        readTimeout: 45000,
        expectDataType: http.HttpDataType.STRING,
      });
      const ms: number = Date.now() - t0;
      const code: number = resp.responseCode;
      if (code >= 200 && code < 300) {
        if (typeof resp.result !== 'string' || !acceptsModelResponse(resp.result as string)) {
          return { ok: false, ms: ms, msg: '服务没有返回有效文字，请核对接口地址和模型名' };
        }
        log('provider_test_ok', ms);
        return { ok: true, ms: ms, msg: `可用 · ${ms}ms` };
      }
      let hint: string = `HTTP ${code}`;
      if (code === 401 || code === 403) {
        hint = `Key 无效或无权限（${code}）`;
      } else if (code === 404) {
        hint = `地址或模型名不对（404）`;
      } else if (code === 429) {
        hint = `额度/速率用尽（429）`;
      }
      log('provider_test_fail', `${code}:${ms}`);
      return { ok: false, ms: ms, msg: hint };
    } catch (e) {
      const ms: number = Date.now() - t0;
      // BusinessError 直接模板化会变成 [object Object]，错误码和文案要分开取。
      const err = e as BusinessError;
      const code: number = err.code ? err.code : 0;
      const raw: string = err.message ? err.message : `${e}`;
      const low: string = raw.toLowerCase();
      log('provider_test_error', `${code}:${ms}:chars=${raw.length}`);
      let hint: string = `连不上（${ms}ms）`;
      if (code === 2300006 || code === 2300007 || low.includes('resolve') ||
        low.includes('couldn\'t resolve')) {
        hint = '域名解析失败，检查接口地址';
      } else if (low.includes('timeout') || low.includes('timed out') || code === 2300028) {
        hint = `超时（${ms}ms）`;
      }
      return { ok: false, ms: ms, msg: hint };
    } finally {
      req.destroy();
    }
  }

  static summary(): string {
    const list: ProviderRec[] = Providers.ordered();
    if (list.length === 0) {
      return '未配置整理模型';
    }
    let s: string = `${list[0].name} · ${list[0].model}`;
    for (let i = 1; i < list.length; i++) {
      s += ` → ${list[i].name} · ${list[i].model}`;
    }
    return s;
  }
}
