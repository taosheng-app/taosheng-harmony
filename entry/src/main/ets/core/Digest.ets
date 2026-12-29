import { Modules } from './modules/Modules';
import { Access, Feature } from './access/Access';
/**
 * 整理、回顾、问答共用模型适配。每次整理固定自己的模型顺序与原话行号，
 * 同时运行的专题、今天、合并与问问互不改写。请求失败保留既有结果。
 */
import { AtomicFile } from './AtomicFile';
import { http } from '@kit.NetworkKit';
import { applyModelOptions, modelFailure, ModelRequest } from './ModelProtocol';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TranscriptRow } from './SegmentStore';
import { MediaGuard, MediaRange } from './MediaGuard';
import { Attribution, AttrDay } from './Attribution';
import { AppFlags } from './Settings';
import { LocationStore } from './LocationStore';
import { SituationStore } from './SituationStore';
import { PromptPack } from '../i18n/ContentLanguage';
import { Prompts, promptStamp } from './Prompts';
import { LlmBudget } from './LlmBudget';
import { OfficialBatch, OfficialChat, OFFICIAL_MODEL, officialPurpose } from './official/OfficialChat';
import { explain } from './official/OfficialText';
import { UiLanguage } from '../i18n/UiLanguage';
import { Providers, ProviderRec } from './Providers';
import { Usage } from './Usage';
import { Marks, MarkRec, MarkRegion } from './Marks';
import { AnonSpeakers } from './AnonSpeakers';
import { Coalesce } from './Coalesce';
import { DigestRun } from './DigestRun';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

const USER_RULES_MAX: number = 500;

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface DigestEvent {
  /** 原事件标识只用于恢复明确的跨天关联。重新整理产生的新事件不继承。 */
  sourceEventId?: number;
  important?: boolean;
  emotion?: string;
  intensity?: number;
  createdAt?: number;
  model?: string;
  strategy?: string;
  from: number;
  to: number;
  scene: string;
  title: string;
  summary: string;
  points: string[];
  people: string[];
  /** 整理结果里的地点；旧数据没有这个字段，展示时按空处理。 */
  place?: string;
  /**
   * 专题合成的那件事：属于哪一场专题、真实起止（Unix 毫秒）。
   * 普通整理的事件也写 from/to 与起止时间，坐标与「原话列表的行号」「星标记账」完全一致。
   */
  topicId?: number;
  startMs?: number;
  endMs?: number;
  /** 用户手动改过标题/摘要/要点的时间。重做会覆盖，界面要提醒（对齐原版 editedAt）。 */
  editedAt?: number;
  /** 第一次手动编辑前整理出来的原样（对齐原版 EventOriginal），供详情里查看/恢复。 */
  origTitle?: string;
  origSummary?: string;
  origPoints?: string[];
  /** 原话被手改后打的时间点（对齐原版 transcriptEditedAt）：详情显示「原话已改」，可重新整理/关闭标记。 */
  transcriptEditedAt?: number;
  /** 人名改法（旧名→新名，对齐原版 peopleEditsJson）；重做/重新整理会继承，也能同步修正提取项的 who。 */
  peopleEdits?: Record<string, string>;
}

export interface DigestItem {
  category: string;
  kind: string;
  content: string;
  due: string;
  who: string;
  /**
   * 原话出处：模型在 items.line 里给的本批编号，已翻译成当天转写行 id。
   * 老数据没有这个字段——界面用 Origin.locate 按文字兜底，不显示错误出处。
   */
  rowId?: string;
}

/** 判定完成的依据：命中的原话，回填到已完成项上，让人能复查“凭什么算做完了”。 */
export interface DigestDoneHint {
  itemId: number;
  lineId: number;
  text: string;
}

export interface DigestResult {
  promptVer?: PromptVer;
  events: DigestEvent[];
  items: DigestItem[];
  doneIds: number[];
  /** 可选：失败批/老数据没有这张表。 */
  hints?: DigestDoneHint[];
  /** 可选：为什么一条都没整理出来。'broadcast' = 这段时间全是外放声音。 */
  note?: string;
}

export interface DigestTodo {
  id: number;
  category: string;
  content: string;
  who: string;
  due: string;
}

/** 已忽略条目：只给模型 category/content，防止把删过的内容又提取回来。 */
export interface DigestIgnored {
  category: string;
  content: string;
}

interface BatchOutcome {
  ok: boolean;
  events: DigestEvent[];
  items: DigestItem[];
  doneIds: number[];
  failKind: string;
  detail?: string;
  hints?: DigestDoneHint[];
  /** #246 模型返回的 token 用量（缺省按 0，兼容不返回 usage 的服务商）。 */
  promptTokens?: number;
  completionTokens?: number;
  totalTokens?: number;
  /** #261 实际出力的（或失败的）服务商：超时要缩它的预算，不能错缩主模型。 */
  provider?: string;
  providerModel?: string;
}

interface ApiUsage {
  prompt_tokens?: number;
  completion_tokens?: number;
  total_tokens?: number;
}

/** #261 流式回复里的一个增量（OpenAI 口径；火山方舟/MiniMax 的思考在 reasoning_content）。 */
interface StreamDelta {
  content?: string;
  reasoning_content?: string;
}

interface StreamChoice {
  delta?: StreamDelta;
  finish_reason?: string;
}

interface StreamChunk {
  choices?: StreamChoice[];
  /** 火山方舟等会在非末尾 chunk 里发 "usage": null，必须按可空处理。 */
  usage?: ApiUsage | null;
  error?: Object;
}

/** 一次 HTTP 取回复的传输层结果：ok=false 表示连状态码都没拿到（网络/超时/被中断）。 */
interface FetchReply {
  ok: boolean;
  status: number;
  /** SSE 聚合后的正文；非流式时为空，整段在 raw 里。 */
  content: string;
  finish: string;
  usage?: ApiUsage;
  reasoningChars: number;
  /** 非流式正文或错误体；一旦确认是 SSE 就不再保留，省主线程堆。 */
  raw: string;
  sse: boolean;
  /** 流里携带的 error 对象（火山方舟审核拦截等）；空=无。 */
  errorText: string;
  errMsg: string;
}

/**
 * #261 SSE 增量聚合器：对齐原版 LlmReceiveProgress——边收边解析 data: 行，
 * 只累计思考/正文字数和正文片段，不把整段响应堆成一个大字符串再整体 JSON.parse。
 * 思考文本收完即丢（只留字数），避免几万字的 reasoning_content 常驻 JS 堆拖慢 GC。
 */
class SseState {
  decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  pending: string = '';
  sawSse: boolean = false;
  rawParts: string[] = [];
  rawTotal: number = 0;
  contentParts: string[] = [];
  reasoning: number = 0;
  contentLen: number = 0;
  finish: string = '';
  usage: ApiUsage | undefined = undefined;
  errorText: string = '';
  chunks: number = 0;
  /** 收到的字节数（进度日志用）。 */
  bytes: number = 0;

  push(u8: Uint8Array): void {
    this.bytes += u8.byteLength;
    const s: string = this.decoder.decodeToString(u8, { stream: true });
    if (!this.sawSse) {
      this.rawTotal += s.length;
      if (this.rawTotal <= 4000000) {
        this.rawParts.push(s);
      }
    }
    this.pending += s;
    let i: number = this.pending.indexOf('\n');
    while (i >= 0) {
      const line: string = this.pending.substring(0, i);
      this.pending = this.pending.substring(i + 1);
      this.line(line);
      i = this.pending.indexOf('\n');
    }
  }

  /** 流结束：最后一行可能没有换行符。 */
  flush(): void {
    if (this.pending.trim() !== '') {
      this.line(this.pending);
    }
    this.pending = '';
  }

  private line(l: string): void {
    const t: string = l.endsWith('\r') ? l.substring(0, l.length - 1) : l;
    if (!t.startsWith('data:')) {
      return;
    }
    if (!this.sawSse) {
      this.sawSse = true;
      this.rawParts = [];
    }
    const payload: string = t.substring(5).trim();
    if (payload === '' || payload === '[DONE]') {
      return;
    }
    let c: StreamChunk;
    try {
      c = JSON.parse(payload) as StreamChunk;
    } catch (e) {
      return;
    }
    this.chunks++;
    if (c.error !== undefined) {
      this.errorText = JSON.stringify(c.error).substring(0, 200);
      return;
    }
    if (c.usage !== undefined && c.usage !== null) {
      this.usage = c.usage;
    }
    const ch: StreamChoice[] | undefined = c.choices;
    if (ch === undefined || ch.length === 0) {
      return;
    }
    const d: StreamDelta | undefined = ch[0].delta;
    if (d !== undefined) {
      const ct: string = typeof d.content === 'string' ? d.content : '';
      if (ct !== '') {
        this.contentParts.push(ct);
        this.contentLen += ct.length;
      }
      const rc: string = typeof d.reasoning_content === 'string' ? d.reasoning_content : '';
      if (rc !== '') {
        this.reasoning += rc.length;
      }
    }
    const fr: string = ch[0].finish_reason ? ch[0].finish_reason as string : '';
    if (fr !== '') {
      this.finish = fr;
    }
  }

  content(): string {
    return this.contentParts.join('');
  }

  raw(): string {
    return this.rawParts.join('');
  }
}

function usageTokens(u: ApiUsage | undefined | null, key: string): number {
  if (u === undefined || u === null) {
    return 0;
  }
  const v: number = key === 'p' ? Number(u.prompt_tokens) : Number(u.completion_tokens);
  return Number.isFinite(v) && v > 0 ? Math.floor(v) : 0;
}

/** 一批原话的行区间 [start, end)，chars 是这批的估算字数（含编号/时间/说话人开销）。 */
export interface Batch {
  start: number;
  end: number;
  chars: number;
}

interface SecretsFile {
  minimax?: MmSecrets;
  ark?: MmSecrets;
}

interface MmSecrets {
  baseUrl?: string;
  apiKey?: string;
  model?: string;
}

/** 一个可用的整理模型；按数组顺序尝试，前一个失败自动切下一个。 */
export interface DigestProvider {
  official?: boolean;
  explicit?: boolean;
  /** ProviderRec.id；重做/单次整理指定模型时按它定位。 */
  id: string;
  name: string;
  baseUrl: string;
  apiKey: string;
  model: string;
}

/** digest/<day>.json 里附带的提示词版本信息。 */
interface PromptVer {
  stamp: string;
  customized: boolean;
  locale?: string;
}

/** 通用问答的返回：内容 + 实际出结果的那家，产出里要记着是谁写的。 */
export interface AskReply {
  content: string;
  provider: string;
}

/** 带工具的一轮对话里的一条消息（OpenAI 口径：assistant 可以带 tool_calls，tool 带 tool_call_id）。 */
export interface ChatTurn {
  role: string;
  content: string;
  tool_call_id?: string;
  tool_calls?: ChatTurnCall[];
}

/** assistant 消息里的一个工具调用（发回去时必须是这个形状，否则上游不认历史）。 */
export interface ChatTurnCall {
  id: string;
  type: string;
  function: ChatFn;
}

export interface ChatFn {
  name: string;
  arguments: string;
}

/** 模型要求调用的工具（解析后的扁平形状，工具名与参数各一个字段）。 */
export interface ChatToolCall {
  id: string;
  name: string;
  arguments: string;
}

/** 带工具的一次调用结果：正文（可能为空）+ 要调的工具 + 谁出的。 */
export interface ChatReply {
  content: string;
  calls: ChatToolCall[];
  provider: string;
}

/** 上游不认 tools 参数时的专用错误：调用方据此回落到 Prefetch 一支（原版 AskPrefetchRequired 的位置）。 */
export const ASK_TOOLS_UNSUPPORTED: string = 'ASK_TOOLS_UNSUPPORTED';

interface SavedDigest {
  events: DigestEvent[];
  items: DigestItem[];
  promptVer: PromptVer;
}

interface ChatMessage {
  role: string;
  content: string;
}

interface ChatBody extends ModelRequest {
  messages: ChatMessage[];
}

interface ToolBody extends ModelRequest {
  messages: ChatTurn[];
  tools?: Object[];
}

interface RawToolFn {
  name?: string;
  arguments?: string;
}

interface RawToolCall {
  id?: string;
  type?: string;
  function?: RawToolFn;
}

interface RawToolMsg {
  role?: string;
  content?: string;
  tool_calls?: RawToolCall[];
}

interface ToolChoice {
  message?: RawToolMsg;
  finish_reason?: string;
}

interface ToolResp {
  choices?: ToolChoice[];
  error?: string;
  usage?: ApiUsage;
}

/** JSON.parse 的落点：结构与 ToolResp 一致，单独起名避开 ArkTS 的接口重名限制。 */
interface ChatResp2 {
  choices?: ToolChoice[];
  error?: string;
  usage?: ApiUsage;
}

interface ChatChoice {
  message?: ChatMessage;
  finish_reason?: string;
}

interface ChatResp {
  choices?: ChatChoice[];
  error?: string;
  usage?: ApiUsage;
}

interface RawItem {
  category?: string;
  kind?: string;
  content?: string;
  due?: string;
  who?: string;
  /** 直接依据的本批原话编号（提示词里要求每条都必须给）。 */
  line?: number;
}

interface RawEvent {
  from?: number;
  to?: number;
  scene?: string;
  title?: string;
  summary?: string;
  points?: string[];
  people?: string[];
  place?: string;
}

interface RawDigest {
  events?: RawEvent[];
  items?: RawItem[];
  done_hints?: RawDoneHint[];
}

interface RawDoneHint {
  item_id?: number;
  line_id?: number;
}

class DigestSession {
  billing?: OfficialBatch;
  providers: DigestProvider[] = [];
  spent: Set<string> = new Set();
  rowNo: Map<string, number> = new Map();
  deep: boolean = false;

  readonly pack: PromptPack;
  readonly system: string;
  readonly version: PromptVer;

  constructor(providers: DigestProvider[], rows: TranscriptRow[], ctx: common.Context, day: string,
    pack: PromptPack) {
    this.providers = providers;
    this.pack = pack;
    const template: string = Prompts.text(ctx, 'digest', pack);
    this.system = Digest.promptFor(day, template, pack);
    this.version = {
      stamp: promptStamp(template),
      customized: template.trim() !== pack.template('digest').trim(),
      locale: pack.locale,
    };
    this.deep = AppFlags.digestDeepThinking;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id) {
        this.rowNo.set(rows[i].id, i + 1);
      }
    }
  }
}

export class Digest {
  static providers: DigestProvider[] = [];
  static model: string = '';
  static userRules: string = '';
  static loaded: boolean = false;
  /**
   * #261 流式请求在本机/服务商不被支持（参数错误等非网络原因）时置位，本次进程内整理改回一次性请求。
   * 网络超时不算——那是正常的失败路径，仍走拆批/切备用。
   */
  static streamDisabled: boolean = false;
  /** #261 流式接收多久没有任何字节就判定连接死了（思考期间模型会持续吐增量，正常不会静默这么久）。 */
  static readonly STREAM_IDLE_MS: number = 240000;
  /** #261 流式请求的总上限：原版对整理干脆不设读超时（readTimeout=0），这里给足 30 分钟，死连接靠空闲看门狗。 */
  static readonly STREAM_TOTAL_MS: number = 1800000;

  /** 原版 DigestBatches.MAX_LINES：字数先卡住，行数只做兜底，防极端碎句拼出一批上万行。 */
  static readonly MAX_BATCH_LINES: number = 600;

  /** 折半重试的下限：再小就没有拆的意义了（12 行大约一两百字，正常模型几秒就回）。 */
  static readonly MIN_SPLIT_LINES: number = 12;

  /** 首页主卡显示：当前主整理模型，短串；未配置给兜底。 */
  static primarySummary(): string {
    if (Digest.providers.length === 0) {
      return '未配置';
    }
    const p: DigestProvider = Digest.providers[0];
    return `${p.name} · ${p.model}`;
  }

  /** 设置页显示：主模型 → 备用模型，不暴露 Key。 */
  static providerSummary(): string {
    if (Digest.providers.length === 0) {
      return '未配置';
    }
    let s: string = `${Digest.providers[0].name} · ${Digest.providers[0].model}`;
    if (Digest.providers.length > 1) {
      s += ` → ${Digest.providers[1].name} · ${Digest.providers[1].model}（备用）`;
    }
    return s;
  }

  static reloadUserRules(ctx: common.Context): void {
    Digest.userRules = '';
    try {
      const rp: string = `${ctx.filesDir}/digest_rules.txt`;
      if (fileIo.accessSync(rp)) {
        Digest.userRules = AtomicFile.readText(rp).trim().substring(0, USER_RULES_MAX);
      }
    } catch (e) {
      const err = e as BusinessError;
      log('digest_rules_error', `${err.code}`);
    }
  }

  static saveUserRules(ctx: common.Context, text: string): boolean {
    try {
      const rp: string = `${ctx.filesDir}/digest_rules.txt`;
      const f: fileIo.File = fileIo.openSync(rp,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(f.fd, text.trim().substring(0, USER_RULES_MAX));
      fileIo.closeSync(f);
      Digest.reloadUserRules(ctx);
      log('digest_rules_saved', Digest.userRules.length);
      return true;
    } catch (e) {
      const err = e as BusinessError;
      log('digest_rules_save_error', `${err.code}`);
      return false;
    }
  }

  /** 把 Providers 的当前顺序映射成整理链路用的列表；主用第一，其余按顺序兜底。 */
  private static candidates(ctx: common.Context, prefer: string = '', purpose: string = 'digest'): DigestProvider[] {
    if (OfficialChat.handles(ctx, purpose, prefer)) {
      if (!Modules.purpose(purpose === 'ask' ? 'ask' : 'digest')) return [];
      return [{ id: OFFICIAL_MODEL, official: true, explicit: prefer === OFFICIAL_MODEL,
        name: UiLanguage.text($r('app.string.ui_of_title')), baseUrl: '', apiKey: '', model: 'TaoSheng' }];
    }
    if (!Access.canUse(Feature.CustomModel)) return [];
    Providers.load(ctx);
    const list: ProviderRec[] = Providers.ordered();
    const ps: DigestProvider[] = [];
    // 指定了优先模型：把它提到第一位，其余按主备顺序保留；失败仍兜底其余。
    const pinned: ProviderRec[] = [];
    const rest: ProviderRec[] = [];
    for (let i = 0; i < list.length; i++) {
      if (prefer !== '' && list[i].id === prefer) {
        pinned.push(list[i]);
      } else {
        rest.push(list[i]);
      }
    }
    if (prefer && pinned.length === 0) {
      throw new Error('所选整理模型已停用或移除，请重新选择');
    }
    let ordered: ProviderRec[] = pinned.concat(rest);
    // #246 对齐原版 LlmFailover：关闭后只用当前主用（或本次指定的模型），不自动换备用。
    if (!AppFlags.digestFailover && ordered.length > 1) {
      ordered = [ordered[0]];
    }
    for (let i = 0; i < ordered.length; i++) {
      ps.push({
        id: ordered[i].id, name: ordered[i].name, baseUrl: ordered[i].baseUrl,
        apiKey: ordered[i].apiKey, model: ordered[i].model,
      });
    }
    return ps;
  }

  private static syncProviders(ctx: common.Context): void {
    const ps: DigestProvider[] = Digest.candidates(ctx);
    Digest.providers = ps;
    Digest.model = ps.length > 0 ? ps[0].model : '';
    Digest.loaded = ps.length > 0;
  }

  /** 用户在设置里改了 provider：立刻重建列表，不必重启 App。 */
  static refreshProviders(ctx: common.Context): void {
    Digest.loaded = false;
    Digest.load(ctx);
  }

  static load(ctx: common.Context): boolean {
    if (Digest.loaded) {
      return true;
    }
    try {
      // Provider 由 Providers 统一管：用户在设置里改过就用用户的，没改过用随包密钥。
      Digest.syncProviders(ctx);
      let names: string = '';
      for (let i = 0; i < Digest.providers.length; i++) {
        names += `${i === 0 ? '' : ','}${Digest.providers[i].name}:${Digest.providers[i].model}`;
      }
      log('digest_providers', names);
      Digest.userRules = '';
      Digest.reloadUserRules(ctx);
      log('digest_cfg_loaded', Digest.loaded ? 1 : 0);
      return Digest.loaded;
    } catch (e) {
      const err = e as BusinessError;
      log('digest_cfg_error', `${err.code}`);
      return false;
    }
  }

  /** 把提示词里的占位符换成真实日期，并按原版追加语音输入规则和用户补充规则。 */
  static promptFor(day: string, template: string, pack: PromptPack): string {
    let p: string = PromptPack.fill(template, { 'APP_NAME': pack.text('app_name'), 'CALENDAR': calendarBlock(day) });
    if (Digest.userRules !== '') {
      const arr: string[] = Digest.userRules.split('\n');
      let rules: string = '';
      for (let i = 0; i < arr.length; i++) {
        const t: string = arr[i].trim();
        if (t !== '') {
          rules += `- ${t}\n`;
        }
      }
      if (rules !== '') {
        const section: string = `${pack.text('rules_header')}\n${pack.text('rules_detail')}\n${rules}\n`;
        const at: number = p.indexOf(pack.text('digest_section'));
        p = at >= 0 ? p.substring(0, at) + section + p.substring(at) : `${p}\n\n${section}`;
      }
    }
    p += '\n\n' + pack.template('speech').trim();
    p += '\n\n' + pack.template('media').trim();
    if (AppFlags.includeSituation) {
      p += '\n\n' + pack.template('situation').trim();
    }
    return p;
  }

  /** 合并几件事的系统提示词（对齐原版 MergePrompt.system）：merge.md + 日历 + 语音输入规则。 */
  static mergePromptFor(ctx: common.Context, day: string, pack: PromptPack = new PromptPack(ctx)): string {
    const template: string = Prompts.text(ctx, 'merge', pack);
    return PromptPack.fill(template, { 'APP_NAME': pack.text('app_name'), 'CALENDAR': calendarBlock(day) }) +
      '\n\n' + pack.template('speech').trim();
  }

  /**
   * 按字数切批（原版 DigestBatches 的同口径实现）。
   *
   * 行数不是负荷。同样 150 行，寒暄是两三千字，讲解/独白能到一两万字；
   * 按行切会让某些批远超模型单次吞吐，出现“少数批超时、整次整理全废”。
   * 这里按 字数 = 正文 + 30（编号/时间/说话人开销）累计，超过预算就切。
   *
   * 切点挑在“这批后三成里停顿最长的地方”（≥5 秒才挪），少把一场对话从中间劈开——
   * 劈开的两段各自整理，衔接处的事件、待办会重复或断裂。
   */
  static planBatches(feed: TranscriptRow[], maxChars: number): Batch[] {
    const out: Batch[] = [];
    if (feed.length === 0) {
      return out;
    }
    const top: number = Math.max(2000, maxChars);
    let start: number = 0;
    let chars: number = 0;
    for (let i = 0; i < feed.length; i++) {
      const size: number = Digest.rowChars(feed[i]);
      const lines: number = i - start;
      if (lines > 0 && (chars + size > top || lines >= Digest.MAX_BATCH_LINES)) {
        let cut: number = i;
        if (lines >= 10) {
          const from: number = start + Math.floor(lines * 7 / 10);
          let best: number = from;
          let bestGap: number = -1;
          for (let k = from; k < i; k++) {
            const gap: number = feed[k].startMs - feed[k - 1].startMs;
            if (gap > bestGap) {
              bestGap = gap;
              best = k;
            }
          }
          if (bestGap >= 5000) {
            cut = best;
          }
        }
        let keep: number = 0;
        for (let k = start; k < cut; k++) {
          keep += Digest.rowChars(feed[k]);
        }
        out.push({ start: start, end: cut, chars: keep });
        start = cut;
        chars = 0;
        for (let k = cut; k < i; k++) {
          chars += Digest.rowChars(feed[k]);
        }
      }
      chars += size;
    }
    if (start < feed.length) {
      out.push({ start: start, end: feed.length, chars: chars });
    }
    return out;
  }

  /** 单行对模型输入的负担：正文长度 + 编号/时间/说话人前缀的余量。 */
  private static rowChars(r: TranscriptRow): number {
    const t: string = r.text ? r.text : '';
    return t.length + 30;
  }

  static async run(ctx: common.Context, rows: TranscriptRow[], day: string,
    todos: DigestTodo[], ignored: DigestIgnored[], marksOverride?: MarkRec[],
    persist?: boolean, preferProviderId?: string, tracked?: boolean, dayRows?: TranscriptRow[],
    pack: PromptPack = new PromptPack(ctx)): Promise<DigestResult> {
    Digest.loaded = false;
    Digest.load(ctx);
    const empty: DigestResult = { events: [], items: [], doneIds: [] };
    if ((!Digest.loaded && !preferProviderId) || rows.length === 0) {
      return empty;
    }
    const session = new DigestSession(Digest.candidates(ctx, preferProviderId ?? ''), dayRows ?? rows, ctx, day, pack);
    if (session.providers[0]?.official) session.billing = new OfficialBatch(ctx);
    let success = false;
    try {
      const result = await Digest.compose(session, ctx, rows, day, todos, ignored, marksOverride, persist, tracked, dayRows);
      success = true;
      return result;
    } finally {
      session.billing?.finish(success);
    }
  }

  private static async compose(session: DigestSession, ctx: common.Context, rows: TranscriptRow[], day: string,
    todos: DigestTodo[], ignored: DigestIgnored[], marksOverride?: MarkRec[], persist?: boolean,
    tracked?: boolean, dayRows?: TranscriptRow[]): Promise<DigestResult> {
    // A 层归属：只把“屋里人说的”喂给整理。
    // 原来是“整段媒体一律跳过”，电视开着聊天时会把真人的话一起丢掉；
    // 现在改成逐句判定——媒体段里的注册人/对话链救回来，单一音源连播整段不要。
    // 文件录音由用户明确选择。手机当时的外放、位置和在用应用与它无关。
    const fileOnly = rows.every((row: TranscriptRow): boolean => !!row.importId);
    const attr: AttrDay | undefined = fileOnly ? undefined : Attribution.admit(rows);
    const feed: TranscriptRow[] = attr ? attr.filed : rows;
    const media: MediaRange[] = attr ? attr.ranges : [];
    if (feed.length === 0) {
      log('digest_admit_empty', `${rows.length}:all-broadcast`);
      return { events: [], items: [], doneIds: [], note: 'broadcast' };
    }
    const allEvents: DigestEvent[] = [];
    const allItems: DigestItem[] = [];
    const allDone: number[] = [];
    const allHints: DigestDoneHint[] = [];
    const seen: string[] = [];
    // 批大小不再写死行数：按模型实测能吃下的字数切，慢模型自动变小批。
    const deep: boolean = session.deep;
    const primary: DigestProvider = session.providers[0];
    const budget: number = LlmBudget.chars(ctx, primary.name, primary.model, deep);
    const plan: Batch[] = Digest.planBatches(feed, budget);
    if (tracked === true) {
      DigestRun.setPlan(feed.length, plan.length);
    }
    DigestRun.serving(session.providers[0].name, '');
    log('digest_plan', `${feed.length}行/${plan.length}批/${budget}字`);
    for (let bi = 0; bi < plan.length; bi++) {
      const b0: Batch = plan[bi];
      const start: number = b0.start;
      const end: number = b0.end;
      log('digest_batch', `${bi + 1}/${plan.length} ${start + 1}-${end} ${b0.chars}字`);
      if (tracked === true) {
        DigestRun.beginBatch(bi + 1);
      }
      if (session.billing) {
        session.billing.total = plan.length;
        session.billing.part = bi + 1;
      }
      const b: BatchOutcome = await Digest.runRange(session, ctx, feed, day, start, end, todos, ignored, media, marksOverride);
      if (!b.ok) {
        if (b.failKind === 'net') {
          // 超时＝这批对「实际出力的那家」太重，缩它的预算（#261：以前错缩主模型，备用永远学不会小批）。
          const slowName: string = b.provider !== undefined && b.provider !== '' ? b.provider : primary.name;
          const slowModel: string = b.providerModel !== undefined && b.providerModel !== '' ? b.providerModel : primary.model;
          LlmBudget.slower(ctx, slowName, slowModel, deep);
        }
        const why: string = b.detail ?? (b.failKind === 'quota' ? '额度不足或请求过于频繁，请检查服务商状态'
          : (b.failKind === 'net' ? '网络连接失败或响应超时'
            : (b.failKind === 'resize' ? '本批原话过长' : '模型未返回完整的整理结果')));
        const done: string = bi > 0 ? `前 ${bi} 批已算完` : '尚未产出';
        throw new Error(`整理失败：第 ${bi + 1}/${plan.length} 批（${start + 1}-${end} 行），${why}；${done}，已保留原整理`);
      }
      // #261 成功记在实际出力的那家头上（原版 batchBudget.succeeded(usedPreset)），备用模型也能慢慢把批放大。
      const okName: string = b.provider !== undefined && b.provider !== '' ? b.provider : primary.name;
      const okModel: string = b.providerModel !== undefined && b.providerModel !== '' ? b.providerModel : primary.model;
      LlmBudget.succeeded(ctx, okName, okModel, deep);
      if (tracked === true) {
        DigestRun.batchDone(end - start);
      }
      for (let i = 0; i < b.events.length; i++) {
        allEvents.push(b.events[i]);
      }
      for (let i = 0; i < b.items.length; i++) {
        const it: DigestItem = b.items[i];
        const key: string = `${it.category}|${it.content}`;
        if (!seen.includes(key)) {
          seen.push(key);
          allItems.push(it);
        }
      }
      for (let i = 0; i < b.doneIds.length; i++) {
        if (!allDone.includes(b.doneIds[i])) {
          allDone.push(b.doneIds[i]);
        }
      }
      const bh: DigestDoneHint[] = b.hints ? b.hints as DigestDoneHint[] : [];
      for (let i = 0; i < bh.length; i++) {
        let dup: boolean = false;
        for (let k = 0; k < allHints.length; k++) {
          if (allHints[k].itemId === bh[i].itemId) {
            dup = true;
            break;
          }
        }
        if (!dup) {
          let text: string = bh[i].text;
          if (text === '' && bh[i].lineId >= 1 && bh[i].lineId <= rows.length) {
            text = (rows[bh[i].lineId - 1].text ? rows[bh[i].lineId - 1].text : '').trim();
            if (text.length > 120) {
              text = text.substring(0, 120);
            }
          }
          allHints.push({ itemId: bh[i].itemId, lineId: bh[i].lineId, text: text });
        }
      }
    }
    // 对齐原版 DigestCoalesce：相邻、短间隔、同场合的碎片事件兜底合成一件。
    const settled = Coalesce.coalesce(allEvents, allItems);
    if (!fileOnly) {
      Digest.reconcilePlaces(ctx, day, settled.events, dayRows ?? rows);
    }
    const out: DigestResult = {
      events: settled.events, items: settled.items, doneIds: allDone, hints: allHints, promptVer: session.version,
    };
    // 专题整理只是借这套分块链路算一次，产出要由专题自己合并进当天，不能直接覆盖整天整理结果
    if (persist !== false) {
      Digest.save(ctx, day, out);
    }
    return out;
  }

  /**
   * 整理结果地点兜底核验：当天足迹可用时，事件区间没有任何停留点（大部分时间在路上/定位空档），
   * 且原话里没有明确提到模型给出的地名，就清掉该 place，避免模型把上一站地名顺延到后一件事件。
   */
  private static reconcilePlaces(ctx: common.Context, day: string, events: DigestEvent[], rows: TranscriptRow[]): void {
    if (!LocationStore.footprintReady(ctx, day)) {
      return;
    }
    for (let i = 0; i < events.length; i++) {
      const e: DigestEvent = events[i];
      const rawPlace: string = e.place ? e.place.trim() : '';
      if (rawPlace === '') {
        continue;
      }
      let sMs: number = e.startMs !== undefined ? e.startMs : 0;
      let eMs: number = e.endMs !== undefined ? e.endMs : 0;
      if (sMs <= 0 && e.from >= 1 && e.from <= rows.length) {
        sMs = rows[e.from - 1].startMs;
      }
      if (eMs <= sMs && e.to >= 1 && e.to <= rows.length) {
        const r: TranscriptRow = rows[e.to - 1];
        eMs = r.startMs + (r.durMs > 0 ? r.durMs : 1000);
      }
      if (sMs <= 0 || eMs <= sMs) {
        continue;
      }
      const actual: string = LocationStore.placeDuring(ctx, sMs, eMs);
      if (actual !== '') {
        continue;
      }
      let text: string = '';
      for (let k = 0; k < rows.length; k++) {
        const r: TranscriptRow = rows[k];
        const re: number = r.startMs + (r.durMs > 0 ? r.durMs : 0);
        if (re > sMs && r.startMs < eMs) {
          text += r.text ? r.text : '';
        }
      }
      let core: string = rawPlace;
      if (core.startsWith('在')) {
        core = core.substring(1);
      }
      if (core === '' || text.indexOf(core) >= 0) {
        continue;
      }
      log('digest_place_drop', `${e.from}-${e.to}:no-stay`);
      e.place = '';
    }
  }

  /** 单批失败就折半重试：格式坏、或者超时，都说明“这一批对这个模型太重/太长”。 */
  private static async runRange(session: DigestSession, ctx: common.Context, rows: TranscriptRow[], day: string,
    start: number, end: number, todos: DigestTodo[], ignored: DigestIgnored[],
    media: MediaRange[], marksOverride?: MarkRec[]): Promise<BatchOutcome> {
    const b: BatchOutcome = await Digest.runBatch(session, ctx, rows, day, start, end, todos, ignored, media, marksOverride);
    if (b.ok || session.billing) {
      return b;
    }
    // 拆到 12 行还超时，就不是批次大小的问题了（模型或网络真的不通），继续拆只会多打几次空请求。
    // #261 'resize'：备用模型的批预算比主模型小，这批对它太重，按同样方式折半再喂。
    const splittable: boolean = (b.failKind === 'format' || b.failKind === 'net' || b.failKind === 'resize') &&
      end - start > Digest.MIN_SPLIT_LINES;
    if (!splittable) {
      return b;
    }
    const mid: number = start + Math.floor((end - start) / 2);
    log('digest_split', `${start + 1}-${end}(${b.failKind})->${start + 1}-${mid}/${mid + 1}-${end}`);
    const left: BatchOutcome = await Digest.runRange(session, ctx, rows, day, start, mid, todos, ignored, media, marksOverride);
    if (!left.ok) {
      return left;
    }
    const right: BatchOutcome = await Digest.runRange(session, ctx, rows, day, mid, end, todos, ignored, media, marksOverride);
    if (!right.ok) {
      return right;
    }
    const merged: BatchOutcome = { ok: true, events: [], items: [], doneIds: [], failKind: '', hints: [] };
    for (let i = 0; i < left.events.length; i++) {
      merged.events.push(left.events[i]);
    }
    for (let i = 0; i < right.events.length; i++) {
      merged.events.push(right.events[i]);
    }
    for (let i = 0; i < left.items.length; i++) {
      merged.items.push(left.items[i]);
    }
    for (let i = 0; i < right.items.length; i++) {
      merged.items.push(right.items[i]);
    }
    for (let i = 0; i < left.doneIds.length; i++) {
      merged.doneIds.push(left.doneIds[i]);
    }
    for (let i = 0; i < right.doneIds.length; i++) {
      merged.doneIds.push(right.doneIds[i]);
    }
    const ml: DigestDoneHint[] = left.hints ? left.hints as DigestDoneHint[] : [];
    const mr: DigestDoneHint[] = right.hints ? right.hints as DigestDoneHint[] : [];
    for (let i = 0; i < ml.length; i++) {
      merged.hints!.push(ml[i]);
    }
    for (let i = 0; i < mr.length; i++) {
      merged.hints!.push(mr[i]);
    }
    return merged;
  }

  /** 连续录音段标识：同一段里只加一次情境行；段变化或地点变化时再加。 */
  private static rowGroup(r: TranscriptRow): string {
    const s: string = r.segments ? r.segments.trim() : '';
    if (s === '') {
      return r.id;
    }
    const p: string[] = s.split(',');
    return p[0].trim();
  }

  /** 把转写行拼成模型输入；地点/情境只在段变化时插一行，行号保持连续。 */
  private static buildTranscript(ctx: common.Context, rows: TranscriptRow[],
    start: number, end: number, media: MediaRange[] = []): string {
    let transcript: string = '';
    let lastGroup: string = '';
    let lastSituation: string = '';
    let inMedia: boolean = false;
    let mediaFrom: number = 0;
    for (let i = start; i < end; i++) {
      const r: TranscriptRow = rows[i];
      // 归属层已经把“机器声”挡在外面了；能走到这里的都是屋里人说的话。
      // 但其中有些句子是在电视/外放还开着的时候说的，给模型一句环境说明，
      // 免得它把背景里的节目内容当成现场发生的事。
      const bg: boolean = !r.importId && Attribution.inBackground(r, media);
      if (bg && !inMedia) {
        inMedia = true;
        mediaFrom = r.startMs;
        transcript += `（${clockSec(mediaFrom)} 起电视/外放在放，以下是这一时间段屋内麦克风收进来的原话，可能混有背景节目台词）\n`;
      } else if (!bg && inMedia) {
        inMedia = false;
      }
      const nm: string = r.spkName ? r.spkName : (r.speaker > 0 ? `说话人${r.speaker}` : '某人');
      const txt: string = r.text ? r.text.replace(/\n/g, ' ') : '';
      const group: string = Digest.rowGroup(r);
      let situation: string = '';
      if (!r.importId && AppFlags.includeSituation) {
        const endMs: number = r.startMs + (r.durMs > 0 ? r.durMs : 1000);
        const place: string = LocationStore.placeDuring(ctx, r.startMs, endMs);
        const parts: string[] = [];
        if (place !== '') {
          parts.push(`当时在：${place}`);
        }
        const env: string[] = SituationStore.envDuring(ctx, r.startMs, endMs);
        if (env.length > 0) {
          parts.push(`周围：${env.join('、')}`);
        }
        const apps: string[] = SituationStore.appDuring(ctx, r.startMs, endMs);
        if (apps.length > 0) {
          parts.push(`在用：${apps.join('、')}`);
        }
        const play: string[] = SituationStore.playbackDuring(ctx, r.startMs, endMs);
        if (play.length > 0) {
          parts.push(`外放：${play.join('、')}`);
        }
        if (parts.length > 0) {
          situation = `【${parts.join('｜')}】`;
        }
      }
      if (AppFlags.includeSituation && (i === start || group !== lastGroup || situation !== lastSituation) &&
        situation !== '') {
        transcript += `${situation}\n`;
        log('digest_situation', i - start + 1);
      }
      lastGroup = group;
      lastSituation = situation;
      transcript += `[${i - start + 1}] ${clockSec(r.startMs)} ${nm}：${txt}\n`;
    }
    return transcript;
  }

  /** 交付自检：用合成转写验证地点情境行不会打乱编号，且同一段不重复插。 */
  static debugSituation(ctx: common.Context, day: string): string {
    const p: string[] = day.split('-');
    const y: number = Number(p[0]);
    const m: number = Number(p[1]) - 1;
    const d: number = Number(p[2]);
    const at = (h: number, min: number): number => new Date(y, m, d, h, min, 0).getTime();
    const rows: TranscriptRow[] = [];
    const mk = (i: number, h: number, min: number, seg: string, text: string): void => {
      rows.push({
        id: `selftest_${i}`, day: day, startMs: at(h, min), durMs: 4000,
        text: text, speaker: 1, spkName: '我', spkScore: 0, at: at(h, min),
        model: 'selftest', segments: seg,
      });
    };
    mk(0, 8, 5, 's1', '在家吃早饭');
    mk(1, 8, 7, 's1', '等会儿出门');
    mk(2, 9, 40, 's2', '到公司了');
    mk(3, 9, 42, 's2', '先看邮件');
    mk(4, 11, 30, 's3', '中午在这家餐厅吃');
    const body: string = Digest.buildTranscript(ctx, rows, 0, rows.length);
    const out: string = body.replace(/\n/g, ' | ');
    log('digest_selftest', out);
    return out;
  }

  private static async runBatch(session: DigestSession, ctx: common.Context, rows: TranscriptRow[], day: string,
    start: number, end: number, todos: DigestTodo[], ignored: DigestIgnored[],
    media: MediaRange[], marksOverride?: MarkRec[]): Promise<BatchOutcome> {
    const fail: BatchOutcome = { ok: false, events: [], items: [], doneIds: [], failKind: 'format' };
    const transcript: string = Digest.buildTranscript(ctx, rows, start, end, media);
    let user: string = `${dayLine(day)}\n`;
    // 用户手动打的点：只把与本批时间相交的标记交给模型，行号用本批编号（对齐原版 MarkPrompt）。
    // 专题整理时传进来的是这一场的 ★ 打点（source=Topic），不落全局 marks 表。
    const marks: MarkRec[] = marksOverride !== undefined ? marksOverride :
      Marks.load(ctx).filter((m: MarkRec) => m.source !== 'Topic');
    const regions: MarkRegion[] = Marks.regionsFor(marks, rows, start, end);
    const markBlock: string = Marks.promptBlock(regions);
    if (markBlock !== '') {
      user += `${markBlock}\n\n`;
      log('digest_marks', `${start + 1}-${end}:${regions.length}`);
    }
    if (todos.length > 0 || ignored.length > 0) {
      const unfinished: DigestTodo[] = [];
      for (let i = 0; i < todos.length; i++) {
        unfinished.push(todos[i]);
      }
      const hidden: DigestIgnored[] = [];
      for (let i = 0; i < ignored.length; i++) {
        hidden.push({ category: ignored[i].category, content: ignored[i].content });
      }
      const context: string = JSON.stringify({ unfinished_items: unfinished, ignored_items: hidden });
      user += `${session.pack.text('todo_context')}\n${context}\n\n${session.pack.text('transcript')}\n`;
    }
    user += transcript;
    const system: string = session.system;
    if (session.providers.length === 0) {
      return fail;
    }
    let lastKind: string = 'format';
    for (let pi = 0; pi < session.providers.length; pi++) {
      const provider: DigestProvider = session.providers[pi];
      if (session.spent.has(provider.id)) {
        // 本次整理里它已经回 429 了，额度不会在这几分钟内恢复，不必再撞。
        log('digest_skip_spent', provider.name);
        lastKind = 'quota';
        continue;
      }
      const deep: boolean = session.deep;
      if (pi > 0) {
        // #261 对齐原版 DigestRunner.batches：备用模型必须能接下这一批，接不下就先拆（ResizeBatch），
        // 不能拿主模型的预算去喂慢得多的备用，否则一撞就是整段超时白等。
        const pb: number = LlmBudget.chars(ctx, provider.name, provider.model, deep);
        if (user.length > pb && end - start > Digest.MIN_SPLIT_LINES) {
          log('digest_resize', `${provider.name}:${user.length}>${pb}:${start + 1}-${end}`);
          lastKind = 'resize';
          const rz: BatchOutcome = { ok: false, events: [], items: [], doneIds: [], failKind: 'resize',
            provider: provider.name, providerModel: provider.model };
          return rz;
        }
        const primaryId: string = session.providers[0].id;
        // 首页主卡行宽只有八九个字：备用是谁由模型胶囊和进度行显示，这里只说“为什么”。
        DigestRun.serving(provider.name, session.spent.has(primaryId) ?
          '主模型额度用完' : '主模型没出结果');
      } else {
        DigestRun.serving(provider.name, '');
      }
      const body: ChatBody = {
        model: provider.model,
        messages: [
          { role: 'system', content: system },
          { role: 'user', content: user },
        ],
        temperature: 0.2,
        max_tokens: 12000,
        stream: !Digest.streamDisabled,
      };
      if (!provider.official) applyModelOptions(provider.baseUrl, body, deep, true);
      const out: BatchOutcome = await Digest.callProvider(session, ctx, provider, body, rows, start, end);
      if (out.ok) {
        if (pi > 0) {
          Providers.noteSwitch(ctx, '整理', provider.name, lastKind);
          log('digest_fallback_ok', provider.name);
        }
        return out;
      }
      lastKind = out.failKind;
      log('digest_provider_fail', `${provider.name}:${out.failKind}`);
      if (out.failKind === 'quota' && !session.spent.has(provider.id)) {
        session.spent.add(provider.id);
      }
      if (pi + 1 < session.providers.length) {
        log('digest_fallback', `${provider.name}->${session.providers[pi + 1].name}:${out.failKind}`);
      } else {
        return out;
      }
    }
    fail.failKind = lastKind;
    return fail;
  }

  /**
   * 通用一次问答：回顾、合并这类“要模型说人话”的场景共用，主模型失败自动切备用。
   * 不做 JSON 校验，调用方自己解析；全部失败抛 Error。
   */
  static async ask(ctx: common.Context, system: string, user: string,
    purpose: string = '问问', preferProviderId: string = ''): Promise<AskReply> {
    const feature = officialPurpose(purpose);
    const providers: DigestProvider[] = Digest.candidates(ctx, preferProviderId, feature);
    if (providers[0]?.official) {
      const result = await OfficialChat.text(ctx, feature, system, user, providers[0].explicit);
      return { content: result.content, provider: result.provider };
    }
    if (!providers.length) {
      throw new Error('整理模型未配置');
    }
    let last: string = '';
    for (let pi = 0; pi < providers.length; pi++) {
      const provider: DigestProvider = providers[pi];
      const body: ChatBody = {
        model: provider.model,
        messages: [
          { role: 'system', content: system },
          { role: 'user', content: user },
        ],
        temperature: 0.2,
        // 回顾要覆盖一天 15~40 件事，4000 会被截断后退回备用，白等一轮；给足 8000。
        max_tokens: 8000,
      };
      applyModelOptions(provider.baseUrl, body);
      const req = http.createHttp();
      const t0: number = Date.now();
      try {
        const resp = await req.request(`${provider.baseUrl}/chat/completions`, {
          method: http.RequestMethod.POST,
          header: {
            'Authorization': `Bearer ${provider.apiKey}`,
            'Content-Type': 'application/json',
          },
          extraData: JSON.stringify(body),
          maxRedirects: 0,
          connectTimeout: 30000,
          readTimeout: 180000,
          expectDataType: http.HttpDataType.STRING,
        });
        const raw: string = typeof resp.result === 'string' ? resp.result as string : '';
        log('ask_http', `${provider.name}:${resp.responseCode}:${Date.now() - t0}ms`);
        if (resp.responseCode !== 200) {
          last = modelFailure(resp.responseCode);
          log('ask_retry', `${provider.name}:http${resp.responseCode}`);
          continue;
        }
        const cr: ChatResp = JSON.parse(raw) as ChatResp;
        const fin: string = cr.choices && cr.choices.length > 0 && cr.choices[0].finish_reason
          ? cr.choices[0].finish_reason as string : '';
        const msg: ChatMessage | undefined = cr.choices && cr.choices.length > 0
          ? cr.choices[0].message : undefined;
        const content: string = msg && typeof msg.content === 'string' ? msg.content as string : '';
        if (content.trim() === '' || fin === 'length') {
          last = fin === 'length' ? '返回被截断' : '模型返回空内容';
          log('ask_retry', `${provider.name}:${fin === 'length' ? 'length' : 'empty'}:${content.length}`);
          continue;
        }
        log('ask_ok', `${provider.name}:${content.length}`);
        const pt: number = usageTokens(cr.usage, 'p');
        const ct: number = usageTokens(cr.usage, 'c');
        Usage.record(ctx, {
          at: t0, provider: provider.name, ok: true, ms: Date.now() - t0,
          chars: system.length + user.length, events: 0, items: 0, failKind: '',
          purpose: purpose, promptTokens: pt, completionTokens: ct,
        });
        if (pi > 0) {
          Providers.noteSwitch(ctx, purpose, provider.name, last);
        }
        return { content: content, provider: provider.name };
      } catch (e) {
        const err = e as BusinessError;
        last = `网络或请求失败（${err.code}）`;
        log('ask_error', `${provider.name}:${err.code}`);
      } finally {
        req.destroy();
      }
    }
    throw new Error(last !== '' ? last : '模型没有返回结果');
  }

  /**
   * 带工具的一轮问答（对齐原版 ask/core/AskEngineCore 里 `model.call(messages, tools, …)` 那一层）：
   * 一次请求 = 一整段对话历史 + 工具 schema；回来可能是正文、也可能是一串 tool_calls。
   *
   * 与 `ask()` 的差别只在「多发一个 tools、多收一个 tool_calls」；provider 轮换、错误处理和
   * 读超时都沿用 `ask()` 的同一套口径，免得两处行为不一致。
   *
   * 上游回 400/404/422 且我们又发了 tools 时，说明这家不认函数调用：
   * 抛 `ASK_TOOLS_UNSUPPORTED`，让调用方回落到 Prefetch 一支（原版 AskPrefetchRequired 的位置）。
   */
  static async chat(ctx: common.Context, turns: ChatTurn[], tools: string): Promise<ChatReply> {
    const providers: DigestProvider[] = Digest.candidates(ctx, '', 'ask');
    if (!providers.length) {
      throw new Error('整理模型未配置');
    }
    const schema: Object[] = tools !== '' ? JSON.parse(tools) as Object[] : [];
    if (providers[0].official) {
      const result = await OfficialChat.reply(ctx, 'ask', turns, false, schema);
      const converted: ChatToolCall[] = [];
      for (const tool of result.calls) {
        converted.push({ id: tool.id, name: tool.name, arguments: tool.arguments });
      }
      return { content: result.content, calls: converted, provider: result.provider };
    }
    let last: string = '';
    for (let pi = 0; pi < providers.length; pi++) {
      const provider: DigestProvider = providers[pi];
      const body: ToolBody = {
        model: provider.model,
        messages: turns,
        temperature: 0.2,
        max_tokens: 6000,
      };
      if (schema.length > 0) {
        body.tools = schema;
      }
      applyModelOptions(provider.baseUrl, body);
      const req = http.createHttp();
      const t0: number = Date.now();
      try {
        const resp = await req.request(`${provider.baseUrl}/chat/completions`, {
          method: http.RequestMethod.POST,
          header: {
            'Authorization': `Bearer ${provider.apiKey}`,
            'Content-Type': 'application/json',
          },
          extraData: JSON.stringify(body),
          maxRedirects: 0,
          connectTimeout: 30000,
          // 带工具时模型要先想再调，比纯作答慢；给 180 秒（与 ask 一致）。
          readTimeout: 180000,
          expectDataType: http.HttpDataType.STRING,
        });
        const raw: string = typeof resp.result === 'string' ? resp.result as string : '';
        log('chat_http', `${provider.name}:${resp.responseCode}:${Date.now() - t0}ms:${schema.length > 0 ? 1 : 0}`);
        if (resp.responseCode !== 200) {
          if (schema.length > 0 && (resp.responseCode === 400 || resp.responseCode === 404 ||
            resp.responseCode === 422)) {
            log('chat_tools_unsupported', `${provider.name}:${resp.responseCode}`);
            throw new Error(ASK_TOOLS_UNSUPPORTED);
          }
          last = modelFailure(resp.responseCode);
          log('chat_retry', `${provider.name}:http${resp.responseCode}`);
          continue;
        }
        const cr: ChatResp2 = JSON.parse(raw) as ChatResp2;
        const choice: ToolChoice | undefined = cr.choices && cr.choices.length > 0 ? cr.choices[0] : undefined;
        const msg: RawToolMsg | undefined = choice !== undefined ? choice.message : undefined;
        if (msg === undefined) {
          last = '模型返回空内容';
          continue;
        }
        const content: string = typeof msg.content === 'string' ? msg.content as string : '';
        const calls: ChatToolCall[] = [];
        const rawCalls: RawToolCall[] = msg.tool_calls ? msg.tool_calls : [];
        for (let i = 0; i < rawCalls.length; i++) {
          const rc: RawToolCall = rawCalls[i];
          const fn: RawToolFn | undefined = rc.function;
          if (fn === undefined || fn.name === undefined) {
            continue;
          }
          calls.push({
            id: rc.id !== undefined && rc.id !== '' ? rc.id : `call_${i}_${Date.now()}`,
            name: fn.name,
            arguments: fn.arguments !== undefined ? fn.arguments : '{}',
          });
        }
        if (calls.length === 0 && content.trim() === '') {
          last = '模型返回空内容';
          log('chat_retry', `${provider.name}:empty`);
          continue;
        }
        log('chat_ok', `${provider.name}:${content.length}:${calls.length}`);
        const pt: number = usageTokens(cr.usage, 'p');
        const ct: number = usageTokens(cr.usage, 'c');
        Usage.record(ctx, {
          at: t0, provider: provider.name, ok: true, ms: Date.now() - t0,
          chars: 0, events: 0, items: 0, failKind: '',
          purpose: '问问', promptTokens: pt, completionTokens: ct,
        });
        if (pi > 0) {
          Providers.noteSwitch(ctx, '问问', provider.name, last);
        }
        return { content: content, calls: calls, provider: provider.name };
      } catch (e) {
        if (`${e}`.indexOf(ASK_TOOLS_UNSUPPORTED) >= 0) {
          throw e as Error;
        }
        const err = e as BusinessError;
        last = `网络或请求失败（${err.code}）`;
        log('chat_error', `${provider.name}:${err.code}`);
      } finally {
        req.destroy();
      }
    }
    throw new Error(last !== '' ? last : '模型没有返回结果');
  }

  /** 单次调用某个 provider；HTTP/网络/格式失败都返回 failKind，由 runBatch 决定是否切备用。 */
  /**
   * 一次调用外面套一层用量记账：成功/失败、耗时、喂进去的字数都要落盘，
   * 设置页的“本月用量”和排障都读这份记录。记账失败不影响整理。
   */
  private static async callProvider(session: DigestSession, ctx: common.Context, provider: DigestProvider,
    body: ChatBody, feed: TranscriptRow[], start: number, end: number): Promise<BatchOutcome> {
    const t0: number = Date.now();
    let chars: number = 0;
    if (body.messages.length > 1 && typeof body.messages[1].content === 'string') {
      chars = (body.messages[1].content as string).length;
    }
    const out: BatchOutcome = await Digest.callProviderRaw(session, ctx, provider, body, feed, start, end);
    if (provider.official) return out;
    Usage.record(ctx, {
      at: t0, provider: provider.name, ok: out.ok, ms: Date.now() - t0, chars: chars,
      events: out.events.length, items: out.items.length, failKind: out.failKind,
      purpose: '整理', promptTokens: out.promptTokens ?? 0, completionTokens: out.completionTokens ?? 0,
    });
    return out;
  }

  private static async callProviderRaw(session: DigestSession, ctx: common.Context, provider: DigestProvider,
    body: ChatBody, feed: TranscriptRow[], start: number, end: number): Promise<BatchOutcome> {
    const fail: BatchOutcome = { ok: false, events: [], items: [], doneIds: [], failKind: 'format',
      provider: provider.name, providerModel: provider.model };
    try {
      const t0: number = Date.now();
      const tag: string = `${start + 1}-${end}`;
      let fr: FetchReply;
      if (provider.official) {
        const raw = await OfficialChat.complete(ctx, 'digest', body.messages, provider.explicit === true, [], session.billing);
        fr = { ok: true, status: 200, raw: raw, content: '', finish: '', sse: false, errorText: '', errMsg: '', reasoningChars: 0 };
      } else {
        fr = await Digest.fetchReply(provider, body, tag);
      }
      const ms: number = Date.now() - t0;
      if (!fr.ok) {
        log('digest_net_error', `${tag}:${provider.name}:${fr.errMsg}`);
        return { ok: false, events: [], items: [], doneIds: [], failKind: 'net',
          provider: provider.name, providerModel: provider.model };
      }
      log('digest_http', `${tag}:${provider.name}:${fr.status}:${ms}ms:${fr.sse ? 'sse' : 'plain'}:${fr.reasoningChars}r`);
      if (fr.status !== 200) {
        const errBody: string = fr.raw;
        log('digest_error_body', `${provider.name}:chars=${errBody.length}`);
        const quota: boolean = fr.status === 429 || fr.status === 402 || errBody.includes('用量上限') ||
          errBody.includes('rate_limit_error');
        return { ok: false, events: [], items: [], doneIds: [], failKind: quota ? 'quota' : 'http',
          provider: provider.name, providerModel: provider.model, detail: modelFailure(fr.status) };
      }
      let content: string = fr.content;
      let finish: string = fr.finish;
      let usage: ApiUsage | undefined | null = fr.usage;
      if (fr.sse) {
        if (fr.errorText !== '') {
          log('digest_error_body', `sse:${fr.errorText.length}`);
          return { ok: false, events: [], items: [], doneIds: [], failKind: 'http',
            provider: provider.name, providerModel: provider.model };
        }
      } else {
        // 服务商没按流式回（整段 JSON）：沿用原来的整段解析。
        const raw: string = fr.raw;
        let cr: ChatResp;
        try {
          cr = JSON.parse(raw) as ChatResp;
        } catch (pe) {
          log('digest_parse_error', `${tag}:${provider.name}:invalid_json`);
          return fail;
        }
        if (!cr.choices || cr.choices.length === 0 || !cr.choices[0].message) {
          log('digest_no_choice', provider.name);
          return fail;
        }
        const msg: ChatMessage = cr.choices[0].message;
        finish = cr.choices[0].finish_reason ? cr.choices[0].finish_reason as string : '';
        content = typeof msg.content === 'string' ? msg.content as string : '';
        usage = cr.usage;
      }
      log('digest_finish', `${tag}:${provider.name}:${finish}`);
      if (content === '') {
        log('digest_empty_content', `${provider.name}:sse=${fr.sse ? 1 : 0}:chars=${fr.raw.length}`);
        return fail;
      }
      if (finish === 'length') {
        log('digest_truncated', `${tag}:${provider.name}:${content.length}`);
        return fail;
      }
      content = Digest.stripFence(content);
      log('digest_content_len', `${provider.name}:${content.length}`);
      let rd: RawDigest;
      try {
        rd = JSON.parse(content) as RawDigest;
      } catch (pe) {
        log('digest_parse_error', `${start + 1}-${end}:${provider.name}:invalid_json`);
        return fail;
      }
      // 模型只能引用本批的行，越界编号不能指到下一批的录音。
      if (!rd || !Array.isArray(rd.events) || !Array.isArray(rd.items)) {
        return fail;
      }
      const batchRows: TranscriptRow[] = feed.slice(start, end);
      let out: DigestResult;
      try {
        out = Digest.normalize(session, rd, batchRows, 0);
      } catch (e) {
        return fail;
      }
      // 出处遵守率：模型漏给 line 时这条只能靠文字兜底定位，命中率会掉。用日志盯住提示词有没有被遵守。
      let withLine: number = 0;
      const rawItems: RawItem[] = rd.items ? rd.items : [];
      for (let i = 0; i < rawItems.length; i++) {
        const n: number = Number(rawItems[i].line);
        if (!Number.isNaN(n) && n >= 1) {
          withLine++;
        }
      }
      log('digest_item_line', `${withLine}/${rawItems.length}`);
      const doneIds: number[] = [];
      const hints: DigestDoneHint[] = [];
      if (rd.done_hints) {
        for (let i = 0; i < rd.done_hints.length; i++) {
          const n: number = Number(rd.done_hints[i].item_id);
          if (!Number.isNaN(n) && n > 0 && !doneIds.includes(n)) {
            doneIds.push(n);
            // line_id 是 buildTranscript 里本批的 [n]；原话就在这里按 feed+start 取回，
            // 不能等到 run() 再拿全量 rows 按编号取（分批时编号是批内的，会串行）。
            const ln: number = Number(rd.done_hints[i].line_id);
            const rowId: string = Digest.lineRowId(batchRows, 0, ln);
            let text: string = '';
            if (rowId !== '') {
              const at: number = start + ln - 1;
              if (at >= 0 && at < feed.length) {
                text = (feed[at].text ? feed[at].text : '').trim();
                if (text.length > 120) {
                  text = text.substring(0, 120);
                }
              }
            }
            hints.push({ itemId: n, lineId: session.rowNo.get(rowId) ?? 0, text: text });
          }
        }
      }
      log('digest_done_hint_parse', `${doneIds.length}:${hints.length}`);
      const pt: number = usageTokens(usage, 'p');
      const ct: number = usageTokens(usage, 'c');
      return { ok: true, events: out.events, items: out.items, doneIds: doneIds,
        failKind: '', hints: hints,
        promptTokens: pt, completionTokens: ct, totalTokens: pt + ct,
        provider: provider.name, providerModel: provider.model };
    } catch (e) {
      if (provider.official) throw new Error(explain(e as Error));
      const err = e as BusinessError;
      log('digest_net_error', `${start + 1}-${end}:${provider.name}:${err.code}`);
      return { ok: false, events: [], items: [], doneIds: [], failKind: 'net',
        provider: provider.name, providerModel: provider.model };
    }
  }

  /**
   * #261 取回一次模型回复（传输层）。默认流式（对齐原版 NetLlmClient + LlmReceiveProgress）：
   *  - 思考/正文增量边到边解析，DigestRun 上的字数给首页看“模型思考中 · 已收到 N 字”，
   *    不再像以前那样整段等几分钟、界面只剩一个秒数在跳；
   *  - 总超时放到 30 分钟，真正防死连接的是“连续 4 分钟没有任何字节”的空闲看门狗
   *    （原版 JSON 请求 readTimeout=0，靠流式本身保活）；
   *  - 服务商不支持流式（参数错误类）时本进程内退回一次性请求，不影响整理结果。
   */
  private static async fetchReply(provider: DigestProvider, body: ChatBody, tag: string): Promise<FetchReply> {
    if (Digest.streamDisabled || body.stream !== true) {
      return Digest.fetchPlain(provider, body);
    }
    const url: string = `${provider.baseUrl}/chat/completions`;
    const req = http.createHttp();
    const st: SseState = new SseState();
    const t0: number = Date.now();
    let status: number = -1;
    let ended: boolean = false;
    let settled: boolean = false;
    let lastBytes: number = t0;
    let idleMs: number = Digest.STREAM_IDLE_MS;
    let resolveFn: (r: FetchReply) => void = (r: FetchReply): void => {
    };
    const done: Promise<FetchReply> = new Promise<FetchReply>((resolve: (r: FetchReply) => void) => {
      resolveFn = resolve;
    });
    let watch: number = -1;
    const stop = (): void => {
      if (watch >= 0) {
        clearInterval(watch);
        watch = -1;
      }
    };
    const settle = (): void => {
      if (settled || status < 0 || !ended) {
        return;
      }
      settled = true;
      stop();
      if (status === 200) {
        resolveFn({ ok: true, status: status, content: st.content(), finish: st.finish, usage: st.usage,
          reasoningChars: st.reasoning, raw: st.sawSse ? '' : st.raw(), sse: st.sawSse,
          errorText: st.errorText, errMsg: '' });
      } else {
        resolveFn({ ok: true, status: status, content: '', finish: '', usage: undefined, reasoningChars: 0,
          raw: st.raw(), sse: false, errorText: '', errMsg: '' });
      }
    };
    const abort = (msg: string): void => {
      if (settled) {
        return;
      }
      settled = true;
      stop();
      resolveFn({ ok: false, status: -1, content: '', finish: '', usage: undefined, reasoningChars: 0,
        raw: '', sse: false, errorText: '', errMsg: msg });
    };
    req.on('headersReceive', (h: Object) => {
      // 不是 text/event-stream 就说明这家没真流式：整段会憋到最后一口气给，不能按空闲判死。
      const hdr: Record<string, Object> = h as Record<string, Object>;
      const keys: string[] = Object.keys(hdr);
      let ct: string = '';
      for (let i: number = 0; i < keys.length; i++) {
        if (keys[i].toLowerCase() === 'content-type') {
          ct = `${hdr[keys[i]]}`.toLowerCase();
        }
      }
      log('digest_stream_headers', `${tag}:${ct.substring(0, 40)}`);
      if (ct.indexOf('event-stream') < 0) {
        idleMs = Digest.STREAM_TOTAL_MS + 1;
      }
    });
    req.on('dataReceive', (d: ArrayBuffer) => {
      lastBytes = Date.now();
      try {
        st.push(new Uint8Array(d));
      } catch (e) {
        log('digest_stream_push_error', `${(e as BusinessError).message}`);
      }
      DigestRun.receiving(st.reasoning, st.contentLen);
    });
    req.on('dataEnd', () => {
      ended = true;
      st.flush();
      DigestRun.receiving(st.reasoning, st.contentLen);
      settle();
    });
    let ticks: number = 0;
    watch = setInterval(() => {
      ticks++;
      // 每 10 秒落一条进度，真机排查时不用解锁看首页也能知道流在不在动。
      if (!settled && ticks % 2 === 0) {
        log('digest_stream_progress', `${tag}:${st.bytes}b:${st.reasoning}r:${st.contentLen}c:${Date.now() - t0}ms`);
      }
      if (!settled && Date.now() - lastBytes > idleMs) {
        log('digest_stream_idle', `${tag}:${Date.now() - lastBytes}ms`);
        try {
          req.destroy();
        } catch (e) {
          log('digest_stream_destroy_error', `${e}`);
        }
        abort('idle');
      }
    }, 5000);
    req.requestInStream(url, {
      method: http.RequestMethod.POST,
      header: {
        'Authorization': `Bearer ${provider.apiKey}`,
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
      },
      extraData: JSON.stringify(body),
      maxRedirects: 0,
      connectTimeout: 30000,
      readTimeout: Digest.STREAM_TOTAL_MS,
    }).then((code: number) => {
      status = code;
      settle();
    }, (e: BusinessError) => {
      log('digest_stream_error', `${tag}:${e.code}`);
      // 参数/协议类错误（401 参数错、2300001 协议不支持）= 这台机子或这家不支持流式，本进程退回一次性请求。
      if (e.code === 401 || e.code === 2300001) {
        Digest.streamDisabled = true;
      }
      abort(`${e.code}`);
    });
    const r: FetchReply = await done;
    try {
      req.destroy();
    } catch (e) {
      log('digest_stream_destroy_error', `${e}`);
    }
    if (!r.ok && Digest.streamDisabled) {
      log('digest_stream_fallback_plain', tag);
      return Digest.fetchPlain(provider, body);
    }
    return r;
  }

  /** 一次性请求（流式不可用时）：口径与 #261 之前一致，开思考给 10 分钟读超时。 */
  private static async fetchPlain(provider: DigestProvider, body: ChatBody): Promise<FetchReply> {
    // 流式不可用时沿用同一请求的模型参数，不能吞掉 enable_thinking 或 max_completion_tokens。
    const plain: ChatBody = JSON.parse(JSON.stringify(body)) as ChatBody;
    plain.stream = undefined;
    plain.tool_stream = undefined;
    const req = http.createHttp();
    try {
      const resp = await req.request(`${provider.baseUrl}/chat/completions`, {
        method: http.RequestMethod.POST,
        header: {
          'Authorization': `Bearer ${provider.apiKey}`,
          'Content-Type': 'application/json',
        },
        extraData: JSON.stringify(plain),
        maxRedirects: 0,
        connectTimeout: 30000,
        readTimeout: (body.max_tokens ?? body.max_completion_tokens ?? 0) >= 32768 ? 600000 : 240000,
        expectDataType: http.HttpDataType.STRING,
      });
      const raw: string = typeof resp.result === 'string' ? resp.result as string : '';
      return { ok: true, status: resp.responseCode, content: '', finish: '', usage: undefined, reasoningChars: 0,
        raw: raw, sse: false, errorText: '', errMsg: '' };
    } catch (e) {
      const err = e as BusinessError;
      return { ok: false, status: -1, content: '', finish: '', usage: undefined, reasoningChars: 0,
        raw: '', sse: false, errorText: '', errMsg: `${err.code}` };
    } finally {
      req.destroy();
    }
  }

  private static stripFence(s: string): string {
    let t: string = s.trim();
    if (t.startsWith('```')) {
      const i: number = t.indexOf('\n');
      if (i > 0) {
        t = t.substring(i + 1);
      }
      if (t.endsWith('```')) {
        t = t.substring(0, t.length - 3);
      }
    }
    return t.trim();
  }

  /**
   * 把模型返回的原始结构转成内部结构。
   * [feed] 是这一批实际喂进去的行，[start] 是本批第一行在 feed 里的下标：
   * 模型给的 items.line / done_hints.line_id 都是「本批编号（从 1 开始）」，
   * 必须在这里翻译成当天转写行 id，否则落盘后没有任何办法再找回那句原话。
   */
  private static normalize(session: DigestSession, rd: RawDigest, feed: TranscriptRow[], start: number): DigestResult {
    const out: DigestResult = { events: [], items: [], doneIds: [] };
    if (rd.events) {
      for (let i = 0; i < rd.events.length; i++) {
        const e: RawEvent = rd.events[i];
        // 本批编号 → 当天行号（与 items.line 同一套翻译），再取这段原话的真实起止。
        const nf: number = Digest.dayRowNo(session, feed, start, e.from);
        const ntRaw: number = Digest.dayRowNo(session, feed, start, e.to);
        const nt: number = ntRaw > nf ? ntRaw : nf;
        if (nf === 0 || ntRaw < nf) {
          throw new Error('invalid_event_range');
        }
        const atF: number = start + Number(e.from) - 1;
        const atT: number = ntRaw > 0 ? start + Number(e.to) - 1 : atF;
        const lastAt: number = atT >= atF && atT < feed.length ? atT : atF;
        let sMs: number = 0;
        let eMs: number = 0;
        if (atF >= 0 && atF < feed.length) {
          sMs = feed[atF].startMs;
        }
        if (lastAt >= 0 && lastAt < feed.length) {
          const r: TranscriptRow = feed[lastAt];
          eMs = r.startMs + (r.durMs > 0 ? r.durMs : 1000);
        }
        const item: DigestEvent = {
          from: nf,
          to: nt,
          scene: e.scene ? e.scene : '其他',
          title: e.title ? e.title : '',
          summary: e.summary ? e.summary : '',
          points: e.points ? e.points : [],
          people: e.people ? e.people : [],
          place: e.place && `${e.place}` !== 'null' ? `${e.place}`.trim() : '',
          startMs: sMs,
          endMs: eMs,
        };
        out.events.push(item);
      }
    }
    if (rd.items) {
      for (let i = 0; i < rd.items.length; i++) {
        const it: RawItem = rd.items[i];
        const item: DigestItem = {
          category: it.category ? it.category : '关键信息',
          kind: it.kind ? it.kind : '',
          content: it.content ? it.content : '',
          due: it.due ? it.due : '',
          who: it.who ? it.who : '',
          rowId: Digest.lineRowId(feed, start, it.line),
        };
        if (item.content !== '') {
          out.items.push(item);
        }
      }
    }
    return out;
  }

  /** 本批编号 → 当天行号（1 起）；越界或找不到返回 0（不猜）。 */
  private static dayRowNo(session: DigestSession, feed: TranscriptRow[], start: number, line?: number): number {
    const id: string = Digest.lineRowId(feed, start, line);
    if (id === '') {
      return 0;
    }
    const v: number | undefined = session.rowNo.get(id);
    return v !== undefined ? v : 0;
  }

  /** 本批编号 → 行 id；越界或没给返回空串（不猜）。 */
  private static lineRowId(feed: TranscriptRow[], start: number, line?: number): string {
    if (line === undefined) {
      return '';
    }
    const n: number = Number(line);
    if (!Number.isInteger(n) || n < 1) {
      return '';
    }
    const at: number = start + n - 1;
    if (at < 0 || at >= feed.length) {
      return '';
    }
    const r: TranscriptRow = feed[at];
    return r.id ? r.id : '';
  }

  static save(ctx: common.Context, day: string, out: DigestResult): void {
    const dir: string = `${ctx.filesDir}/digest`;
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
    const path: string = `${dir}/${day}.json`;
    // 专题合成出来的那条事件属于专题自己，普通整理重算当天不能把它删掉
    // （专题的纪要与当天整理是两条独立产出，谁后跑都不该吃掉对方）。
    // 对齐原版 AnonSpeakers：产出正文里残留的「说话人N」标签程序化改写，不照抄进文档。
    for (let i = 0; i < out.events.length; i++) {
      const e: DigestEvent = out.events[i];
      e.title = AnonSpeakers.clean(e.title);
      e.summary = AnonSpeakers.clean(e.summary);
      e.points = AnonSpeakers.cleanList(e.points);
    }
    let ver: PromptVer | undefined = out.promptVer;
    const events: DigestEvent[] = out.events.slice(0, out.events.length);
    AtomicFile.recover(path);
    if (fileIo.accessSync(path) || fileIo.accessSync(path + '.bak')) {
      const old = JSON.parse(AtomicFile.readText(path)) as SavedDigest;
      if (!Array.isArray(old.events) || (old.items !== undefined && !Array.isArray(old.items))) {
        throw new Error('原整理数据不完整，已停止保存');
      }
      // 仅编辑旧事件或待办时，沿用该日实际使用的模板版本。
      ver = ver ?? old.promptVer;
      const kept: Set<number> = new Set();
      for (let current of events) {
        if (current.topicId) {
          kept.add(current.topicId);
        }
      }
      for (let prev of old.events) {
        if (prev.topicId && !kept.has(prev.topicId)) {
          events.push(prev);
          kept.add(prev.topicId);
        }
      }
    }
    if (!ver) {
      ver = { stamp: '', customized: false };
    }
    const saved: SavedDigest = { events: events, items: out.items, promptVer: ver };
    AtomicFile.writeText(path, JSON.stringify(saved));
    log('digest_saved', `${out.events.length}e/${out.items.length}i/${out.doneIds.length}d`);
  }
}

function clockSec(ms: number): string {
  const d: Date = new Date(ms);
  const h: number = d.getHours();
  const m: number = d.getMinutes();
  const s: number = d.getSeconds();
  return `${h < 10 ? '0' : ''}${h}:${m < 10 ? '0' : ''}${m}:${s < 10 ? '0' : ''}${s}`;
}

const WEEK: string[] = ['日', '一', '二', '三', '四', '五', '六'];

function dateOfDay(day: string): Date {
  const d: Date = new Date(`${day}T12:00:00`);
  if (Number.isNaN(d.getTime())) {
    return new Date();
  }
  return d;
}

function dayLine(day: string): string {
  const d: Date = dateOfDay(day);
  const y: number = d.getFullYear();
  const mo: number = d.getMonth() + 1;
  const da: number = d.getDate();
  return `本批录音日期：${y}-${mo < 10 ? '0' : ''}${mo}-${da < 10 ? '0' : ''}${da}（星期${WEEK[d.getDay()]}）。所有相对日期（明天/周五等）按这一天换算。`;
}

function relLabel(k: number): string {
  if (k === 0) {
    return '今天';
  }
  if (k === 1) {
    return '明天';
  }
  if (k === 2) {
    return '后天';
  }
  if (k === -1) {
    return '昨天';
  }
  if (k === -2) {
    return '前天';
  }
  return '';
}

function weekLabel(diff: number): string {
  if (diff === 0) {
    return '本周';
  }
  if (diff === 1) {
    return '下周';
  }
  if (diff === 2) {
    return '下下周';
  }
  if (diff === -1) {
    return '上周';
  }
  return '';
}

/** 原版窗口：前 7 天到后 14 天，带周几和“本周/下周/昨天”等说法。 */
function calendarBlock(day: string): string {
  const base: Date = dateOfDay(day);
  const mondayOffset: number = (base.getDay() + 6) % 7;
  const monday: Date = new Date(base.getTime() - mondayOffset * 86400000);
  let s: string = '';
  for (let k = -7; k <= 14; k++) {
    const d: Date = new Date(base.getTime() + k * 86400000);
    const y: number = d.getFullYear();
    const mo: number = d.getMonth() + 1;
    const da: number = d.getDate();
    const w: string = WEEK[d.getDay()];
    const diff: number = Math.floor((d.getTime() - monday.getTime()) / (7 * 86400000));
    const wk: string = weekLabel(diff);
    const rel: string = relLabel(k);
    let tail: string = '';
    if (wk !== '') {
      tail += `${wk}周${w}`;
    }
    if (rel !== '') {
      tail += `${tail !== '' ? '，' : ''}${rel}`;
    }
    s += `${y}-${mo < 10 ? '0' : ''}${mo}-${da < 10 ? '0' : ''}${da} 周${w}${tail !== '' ? `（${tail}）` : ''}\n`;
  }
  return s;
}
