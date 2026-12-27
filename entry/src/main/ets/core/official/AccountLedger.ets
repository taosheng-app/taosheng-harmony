import { ServiceFailure } from './OfficialWire';
import { OfficialSession } from './OfficialSession';
import { purposeGroup } from './ServiceInfo';
import { validAmount } from './Wallet';

export interface LedgerItem {
  title: string;
  kind?: string;
  category?: string;
  name?: string;
  runId?: string;
  deltaMillicredits: number;
  times?: Record<string, number>;
  sources?: Record<string, number>;
  unfinished?: number;
  at?: number;
  lastAt?: number;
}

export interface LedgerDay {
  date: string;
  usedMillicredits: number;
  credits: LedgerItem[];
  usage: LedgerItem[];
}

export interface LedgerPage {
  next?: string;
  days: LedgerDay[];
}

export interface Usage {
  date: string;
  digest: number;
  ask: number;
  asr: number;
  total: number;
}

interface RawUsage {
  date: string;
  byFeature: Record<string, number>;
}

interface UsageReport {
  days: RawUsage[];
}

function day(value: string): boolean {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value);
}

function validItem(item: LedgerItem): boolean {
  return !!item && typeof item.title === 'string' && Number.isSafeInteger(item.deltaMillicredits) &&
    validAmount(item.at ?? item.lastAt ?? 0) && validAmount(item.unfinished ?? 0);
}

export function parseLedger(raw: string, prior: string = ''): LedgerPage {
  const page = JSON.parse(raw) as LedgerPage;
  if (!page || !Array.isArray(page.days) || page.days.length > 31) throw new ServiceFailure('INVALID_REPLY');
  let last = prior;
  for (const row of page.days) {
    if (!row || !day(row.date) || (last && row.date >= last) || !validAmount(row.usedMillicredits) ||
      !Array.isArray(row.usage) || !row.usage.every(validItem) || !Array.isArray(row.credits) ||
      !row.credits.every(validItem)) throw new ServiceFailure('INVALID_REPLY');
    last = row.date;
  }
  if (page.next && (!day(page.next) || page.next !== last || !page.days.length)) {
    throw new ServiceFailure('INVALID_REPLY');
  }
  return page;
}

export function parseUsage(raw: string): Usage[] {
  const report = JSON.parse(raw) as UsageReport;
  if (!report || !Array.isArray(report.days) || report.days.length > 31) throw new ServiceFailure('INVALID_REPLY');
  const list: Usage[] = [];
  for (const row of report.days) {
    if (!row || !day(row.date) || !row.byFeature) throw new ServiceFailure('INVALID_REPLY');
    const totals: Usage = { date: row.date, digest: 0, asr: 0, ask: 0, total: 0 };
    for (const feature of Object.keys(row.byFeature)) {
      const n = row.byFeature[feature];
      if (!validAmount(n)) throw new ServiceFailure('INVALID_REPLY');
      const group = purposeGroup(feature);
      if (group === 'asr') totals.asr += n;
      if (group === 'digest') totals.digest += n;
      if (group === 'ask') totals.ask += n;
      totals.total += n;
    }
    list.push(totals);
  }
  return list.sort((a: Usage, b: Usage): number => b.date.localeCompare(a.date));
}

interface WalletEntry {
  id: string;
  kind: string;
  at: number;
  feature?: string;
  deltaMillicredits: number;
}

interface RecentEntries {
  entries: WalletEntry[];
}

export function localMidnight(now: number): number {
  const date = new Date(now);
  return date.setHours(0, 0, 0, 0);
}

export class AccountLedger {
  private readonly api: OfficialSession;

  constructor(api: OfficialSession) {
    this.api = api;
  }

  async page(next: string = ''): Promise<LedgerPage> {
    if (next && !day(next)) throw new ServiceFailure('INVALID_REQUEST');
    const path = '/v1/ledger?limit=14' + (next ? '&before=' + next : '');
    return parseLedger(await this.api.request({ path: path }), next);
  }

  /** 按设备本地日界计算。多来源拆分的流水用完整游标续页。 */
  async asrSpent(start: number, stopAbove: number): Promise<number> {
    let before = '';
    let spent = 0;
    let lastAt = Number.MAX_SAFE_INTEGER;
    const end = new Date(start);
    end.setDate(end.getDate() + 1);
    const seen = new Set<string>();
    while (true) {
      const raw = await this.api.request({ path: '/v1/wallet?limit=100' + (before ? '&before=' + before : '') });
      const rows = (JSON.parse(raw) as RecentEntries).entries;
      if (!Array.isArray(rows) || rows.length > 100) throw new ServiceFailure('INVALID_REPLY');
      for (const entry of rows) {
        if (!entry || !validAmount(entry.at) || !Number.isSafeInteger(entry.deltaMillicredits) ||
          entry.at > lastAt || !/^[1-9]\d*(?:\.[12])?$/.test(entry.id) || seen.has(entry.id)) {
          throw new ServiceFailure('INVALID_REPLY');
        }
        lastAt = entry.at;
        if (lastAt < start) return spent;
        seen.add(entry.id);
        if (lastAt < end.getTime() && entry.feature === 'asr' && entry.kind === 'chat' && entry.deltaMillicredits < 0) {
          spent -= entry.deltaMillicredits;
          if (spent > stopAbove) return spent;
        }
      }
      if (rows.length < 100) return spent;
      before = rows[rows.length - 1].id;
    }
  }

  async usage(): Promise<Usage[]> {
    return parseUsage(await this.api.request({ path: '/v1/usage/daily?days=7' }));
  }
}
