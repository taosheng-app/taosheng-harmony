import { common } from '@kit.AbilityKit';
import { Digest } from './Digest';
import { Prompts } from './Prompts';

export interface NightTotals {
  nights: number;
  avgSleepMs: number;
  snoreMs: number;
  cough: number;
  talk: number;
  awake: number;
}

interface Paragraph { text?: string; }

/** 白名单构造模型输入，禁止传递夜间音频、原话、日期及设备信息。 */
export function nightStats(row: NightTotals): string {
  const stats: Record<string, number> = {
    'nights': row.nights, 'averageSleepMinutes': Math.round(row.avgSleepMs / 60000),
    'possibleSnoringMinutes': Math.round(row.snoreMs / 60000),
    'possibleCoughCount': row.cough, 'voiceCount': row.talk, 'wakingCount': row.awake
  };
  for (const key of Object.keys(stats)) {
    if (!Number.isSafeInteger(stats[key]) || stats[key] < 0) throw new Error('invalid_stats');
  }
  return JSON.stringify(stats);
}

export function summaryText(raw: string, stats: string): string {
  const parsed = JSON.parse(raw.trim().replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '')) as Paragraph;
  if (typeof parsed?.text !== 'string') return '';
  const text = parsed.text.trim();
  if (!text || text.length > 500 || /[\r\n<>]|https?:\/\/|www\.|!\[|\]\(/i.test(text)) return '';
  if (/确诊|確診|患有|诊断为|診斷為|睡眠评分|睡眠評分|\\b(diagnos(?:e|is|ed)|sleep score)\\b/i.test(text)) return '';
  const numbers: string[] = stats.match(/\d+/g) ?? [];
  for (const num of text.match(/\d+(?:\.\d+)?/g) ?? []) if (!numbers.includes(num)) return '';
  return text;
}

export async function nightSummary(ctx: common.Context, row: NightTotals): Promise<string> {
  try {
    const stats = nightStats(row);
    const reply = await Digest.ask(ctx, Prompts.text(ctx, 'night_week'), stats, '回顾');
    return summaryText(reply.content, stats);
  } catch (_) { return ''; }
}
