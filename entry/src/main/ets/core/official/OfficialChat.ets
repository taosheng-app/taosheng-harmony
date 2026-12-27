import { common } from '@kit.AbilityKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { OfficialAccount } from './OfficialAccount';
import { LedgerRun, OfficialMeter } from './OfficialMeter';
import { ServiceFailure } from './OfficialWire';
import { WorkJournal, WorkTicket, newWorkId } from './WorkJournal';
import { hexDigest, utf8 } from './OfficialCrypto';
import { explain } from './OfficialText';

export const OFFICIAL_MODEL: string = 'service:taosheng';

interface Format {
  type: string;
}

interface CompletionBody {
  purpose: string;
  requestId: string;
  taskId?: string;
  run: LedgerRun;
  splitPurposes: boolean;
  stream: boolean;
  messages: Object[];
  tools?: Object[];
  response_format?: Format;
}

interface TextMessage {
  role: string;
  content: string;
}

interface ToolFunction {
  name: string;
  arguments?: string;
}

interface Tool {
  id: string;
  function: ToolFunction;
}

interface Message {
  content?: string;
  tool_calls?: Tool[];
}

interface Choice {
  finish_reason?: string;
  message?: Message;
}

interface Completion {
  choices: Choice[];
}

export interface ModelCall {
  id: string;
  name: string;
  arguments: string;
}

export interface OfficialReply {
  content: string;
  calls: ModelCall[];
  provider: string;
}

/** 一次整理的所有批次都完成后再清理编号，避免后半段中断导致前半段重新计费。 */
export class OfficialBatch {
  private tickets: WorkTicket[] = [];
  private journal: WorkJournal;
  private account: OfficialAccount;
  private version: number;
  private owner: string;
  readonly id: string = newWorkId();
  part: number = 1;
  total: number = 1;

  constructor(ctx: common.Context) {
    const meter = OfficialMeter.get(ctx);
    this.journal = meter.journal;
    this.account = meter.account;
    this.version = this.account.version;
    this.owner = this.account.wallet.supportId;
  }

  check(): void {
    if (this.version !== this.account.version || this.account.wallet.supportId !== this.owner) {
      throw new ServiceFailure('CONSENT_REQUIRED');
    }
  }

  keep(item: WorkTicket): void { this.tickets.push(item); }

  finish(confirmed: boolean): void {
    for (const item of this.tickets) this.journal.end(item, confirmed);
    this.tickets = [];
  }
}

export function officialPurpose(label: string): string {
  switch (label) {
    case '问问': return 'ask';
    case '手动待办': return 'todo';
    case '回顾': return 'review';
    case '专题': return 'topic';
    case '寻物': return 'things';
    case '技能': return 'skill';
    case '草稿': return 'draft';
    default: return 'digest';
  }
}

export function readCompletion(raw: string, tools: boolean): OfficialReply {
  const parsed = JSON.parse(raw) as Completion;
  const c = parsed?.choices?.[0];
  const m = c?.message;
  if (!m || c.finish_reason === 'length') throw new ServiceFailure('TEXT_INVALID');
  const content = typeof m.content === 'string' ? m.content : '';
  const calls: ModelCall[] = [];
  if (m.tool_calls) {
    if (!tools || !Array.isArray(m.tool_calls)) throw new ServiceFailure('TEXT_INVALID');
    for (const item of m.tool_calls) {
      const f = item?.function;
      if (!f || !item.id || typeof item.id !== 'string' || !f.name || typeof f.name !== 'string' ||
        (f.arguments !== undefined && typeof f.arguments !== 'string')) throw new ServiceFailure('TEXT_INVALID');
      calls.push({ id: item.id, name: f.name, arguments: f.arguments ?? '{}' });
    }
  }
  if (!content.trim() && !calls.length) throw new ServiceFailure('TEXT_INVALID');
  return { content: content, calls: calls, provider: UiLanguage.text($r('app.string.ui_of_title')) };
}

export class OfficialChat {
  static handles(ctx: common.Context, purpose: string, prefer: string = ''): boolean {
    if (prefer) return prefer === OFFICIAL_MODEL;
    const account = OfficialAccount.get(ctx);
    return account.selected(purpose) || account.paused(purpose);
  }

  static async complete(ctx: common.Context, purpose: string, messages: Object[], explicit: boolean,
    tools: Object[] = [], batch?: OfficialBatch): Promise<string> {
    const meter = OfficialMeter.get(ctx);
    const permit = await meter.authorize(purpose, explicit);
    batch?.check();
    const digest = hexDigest(utf8(JSON.stringify([messages, tools, !!batch])));
    const item = meter.journal.begin(permit.owner, purpose, digest);
    let finished = false;
    let retained = false;
    try {
      const id = batch ? newWorkId() : item.id;
      const run: LedgerRun = { id: batch?.id ?? item.id, action: explicit ? 'redo' : 'manual' };
      const body: CompletionBody = { purpose: purpose, splitPurposes: true, requestId: id,
        run: run, stream: false, messages: messages };
      if (batch) {
        body.taskId = item.id;
        body.response_format = { type: 'json_object' };
        if (batch.total > 1) {
          run.stage = 'part';
          run.part = batch.part;
          run.total = batch.total;
        }
      }
      if (tools.length) body.tools = tools;
      const raw = await meter.send(permit, id, { path: '/v1/chat/completions', body: JSON.stringify(body),
        timeout: 300000 }, () => { batch?.check(); });
      if (batch) {
        batch.keep(item);
        retained = true;
      }
      finished = true;
      return raw;
    } catch (e) {
      const err = e as ServiceFailure;
      if (!item.resumed && [400,401,402,403,413,422,429].includes(err.status)) finished = true;
      if (item.resumed && !batch && err.code === 'INVALID_REQUEST') throw new ServiceFailure('TEXT_UNCERTAIN');
      if (tools.length && err.code === 'INVALID_REQUEST' && err.status === 400) {
        throw new ServiceFailure('ASK_TOOLS_UNSUPPORTED');
      }
      if (err.code === 'NETWORK') throw new ServiceFailure('TEXT_UNCERTAIN');
      throw err;
    } finally {
      if (!retained) meter.journal.end(item, finished);
    }
  }

  static async reply(ctx: common.Context, purpose: string, messages: Object[], explicit: boolean = false,
    tools: Object[] = []): Promise<OfficialReply> {
    try {
      const raw = await OfficialChat.complete(ctx, purpose, messages, explicit, tools);
      return readCompletion(raw, tools.length > 0);
    } catch (e) {
      if ((e as ServiceFailure).code === 'ASK_TOOLS_UNSUPPORTED') throw new Error('ASK_TOOLS_UNSUPPORTED');
      throw new Error(explain(e as Error));
    }
  }

  static async text(ctx: common.Context, purpose: string, system: string, user: string,
    explicit: boolean = false): Promise<OfficialReply> {
    const messages: TextMessage[] = [{ role: 'system', content: system }, { role: 'user', content: user }];
    return OfficialChat.reply(ctx, purpose, messages, explicit);
  }
}
