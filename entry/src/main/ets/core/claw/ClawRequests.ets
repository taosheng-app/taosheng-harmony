import { UiLanguage } from '../../i18n/UiLanguage';
import { linkDay, nextDay, validDay } from '../link/LinkRules';
import { clawGuide, intentPrompt } from './ClawLanguage';

export interface ClawReply {
  text?: string;
  name?: string;
  body?: Uint8Array;
  disconnect?: boolean;
}

interface Intent {
  action: string;
  from?: string;
  to?: string;
}

interface Pending {
  start: string;
  end: string;
  sent: number;
  created: number;
}

export interface ClawReader {
  classify: (system: string, query: string) => Promise<string>;
  ask: (query: string) => Promise<string>;
  exportDays: (start: string, end: string) => Promise<ClawReply>;
}

export function validWindow(from: string, to: string, today: string): boolean {
  return validDay(from) && validDay(to) && from <= to && to <= today && to <= nextDay(from, 365);
}

/** 一个会话只保留一个待确认操作。确认以实际送出提示的时刻为准。 */
export class ClawRequests {
  private reader: ClawReader;
  private clock: () => number;
  private elapsed: () => number;
  private pending?: Pending;

  constructor(reader: ClawReader, clock: () => number, elapsed: () => number) {
    this.reader = reader;
    this.clock = clock;
    this.elapsed = elapsed;
  }

  cancelPending(): void { this.pending = undefined; }

  delivered(): void {
    if (!this.pending) return;
    this.pending.sent = this.clock();
    this.pending.created = this.elapsed();
  }

  private propose(from: string = '', to: string = ''): ClawReply {
    this.pending = { start: from, end: to, sent: this.clock(), created: this.elapsed() };
    const action = from ? UiLanguage.text($r('app.string.ui_wx_range_preview'), [from, to]) : UiLanguage.text($r('app.string.ui_wx_disconnect'));
    return { text: UiLanguage.text($r('app.string.ui_wx_preview'), [action]) + '\n' + UiLanguage.text($r('app.string.ui_wx_confirm')) };
  }

  async handle(text: string, sent: number): Promise<ClawReply> {
    const past = this.pending;
    this.cancelPending();
    const question = text.trim();
    const key = question.toLowerCase().replace(/’/g, "'");
    const today = linkDay(this.clock());
    if (['帮助', '使用帮助', '菜单', '幫助', '使用幫助', '菜單', 'help', 'menu'].includes(key)) {
      return { text: clawGuide() };
    }
    if (key === '取消' || key === 'cancel') return { text: UiLanguage.text($r('app.string.ui_wx_canceled')) };
    if (['解除绑定', '解除綁定', 'disconnect', 'unpair'].includes(key)) return this.propose();
    if (['最新记忆', '今日记忆', '最新記憶', '今日記憶', "today's memories"].includes(key)) {
      return this.reader.exportDays(today, today);
    }
    if (['昨日记忆', '昨日記憶', "yesterday's memories"].includes(key)) {
      const day = nextDay(today, -1);
      return this.reader.exportDays(day, day);
    }
    if (['确认', '確認', 'confirm'].includes(key)) {
      if (!past || !Number.isSafeInteger(sent) || sent < past.sent || this.clock() < past.sent ||
        this.clock() - past.sent >= 300000 || this.elapsed() < past.created || this.elapsed() - past.created >= 300000) {
        return { text: UiLanguage.text($r('app.string.ui_wx_late')) };
      }
      if (!past.start) return { disconnect: true };
      if (!validWindow(past.start, past.end, today)) return { text: UiLanguage.text($r('app.string.ui_wx_late')) };
      return this.reader.exportDays(past.start, past.end);
    }
    if (/^(?:确认|確認|confirm)\s*\d+$/.test(key)) return { text: UiLanguage.text($r('app.string.ui_wx_no_code')) };
    if (!question || question.length > 2000 || /^\d{6}$/.test(question)) return { text: UiLanguage.text($r('app.string.ui_wx_short')) };
    const raw = await this.reader.classify(intentPrompt(today), question);
    const intent = JSON.parse(raw) as Intent;
    if (intent.action === 'ask') return { text: await this.reader.ask(question) };
    if (intent.action === 'deny') return { text: UiLanguage.text($r('app.string.ui_wx_ro')) };
    if (intent.action === 'export' && intent.from && intent.to && validWindow(intent.from, intent.to, today)) {
      return this.propose(intent.from, intent.to);
    }
    return { text: UiLanguage.text($r('app.string.ui_wx_range')) };
  }
}
