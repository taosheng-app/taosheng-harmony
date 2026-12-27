import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { MemoryStore } from '../MemoryStore';
import { AgentEntry } from './LinkVault';
import { LinkIndex } from './LinkPacks';
import { LinkDay, LinkSelection, Opening, MINUTE_MS, defaultRange, defaultShares, validDay } from './LinkRules';

export interface AgentWeek {
  from: string;
  to: string;
  stage: string;
  fraction: number;
}

export interface AgentProgress {
  weeks: AgentWeek[];
  transcriptsLeft: number;
  paused: boolean;
  more: boolean;
  at: number;
}

export interface AgentView {
  id: string;
  name: string;
  pairedAt: number;
  syncedUntil: number;
  lastReadAt: number;
  progress?: AgentProgress;
}

export interface PairOffer {
  id: string;
  expiresAt: number;
}

export interface LinkState {
  access: string;
  maxLinks: number;
  active: boolean;
  ready: boolean;
  online: boolean;
  selection: LinkSelection;
  agents: AgentView[];
  pending?: PairOffer;
  opening?: Opening;
  request?: AgentView;
  remaining: number;
  problem: string;
}

export function emptyLinkState(): LinkState {
  return { access: 'unknown', maxLinks: 5, active: false, ready: false, online: false, agents: [],
    selection: { range: defaultRange(), requested: defaultShares(), available: defaultShares() },
    remaining: 0, problem: '' };
}

export function publishProgress(row: AgentEntry, index: LinkIndex, pack: string,
  fraction: number, done: boolean, now: number): AgentProgress | undefined {
  const ids = new Set<string>(row.completed);
  if (done && pack) ids.add(pack);
  const weeks: AgentWeek[] = [];
  const keep: string[] = [];
  let left = 0;
  for (const info of index.packs) {
    const sent = ids.has(info.id);
    if (sent) keep.push(info.id);
    if (!sent && info.kind === 'transcript') left++;
    if (info.kind !== 'digest') continue;
    const sending = pack === info.id && !done;
    weeks.push({ from: info.from, to: info.to, stage: sent ? 'done' : (sending ? 'sending' : 'waiting'),
      fraction: sent ? 1 : (sending ? fraction : 0) });
  }
  if (done) {
    row.lastReadAt = now;
    row.wantAt = 0;
    if (!index.more) row.completed = keep;
    else if (pack && !row.completed.includes(pack)) row.completed.push(pack);
  }
  if (!index.more && keep.length === index.packs.length) {
    if (done) row.syncedUntil = index.coveredUntil;
    return undefined;
  }
  return { weeks: weeks, transcriptsLeft: left, more: index.more, paused: false, at: now };
}

export function listAgents(state: LinkState, rows: AgentEntry[], progress: Map<string, AgentProgress>, now: number): void {
  let newest = 0;
  for (const row of rows) {
    if (!row.pairedAt) continue;
    const ongoing = state.opening && (!state.opening.link || state.opening.link === row.id);
    const latest = progress.get(row.id);
    const view: AgentView = { id: row.id, name: row.name, pairedAt: row.pairedAt,
      syncedUntil: row.syncedUntil, lastReadAt: row.lastReadAt };
    if (latest && (ongoing || !row.syncedUntil)) {
      view.progress = { weeks: latest.weeks, transcriptsLeft: latest.transcriptsLeft, more: latest.more,
        at: latest.at, paused: !ongoing || !state.online || now - latest.at >= 40000 };
    }
    state.agents.push(view);
    if (!ongoing && !state.pending && row.wantAt > newest && now >= row.wantAt &&
      now - row.wantAt < 10 * MINUTE_MS && now >= row.dismissedUntil) {
      state.request = view;
      newest = row.wantAt;
    }
  }
}

function fileBytes(path: string): number {
  try { return fileIo.statSync(path).size; } catch (_) { return 0; }
}

/** 估算只查看文件大小，不读取转写内容，不为预览生成压缩包。 */
export async function linkSizes(ctx: common.Context, active: () => boolean): Promise<LinkDay[]> {
  const days = MemoryStore.allDays(ctx);
  const out: LinkDay[] = [];
  for (let n = 0; n < days.length; n++) {
    if (!active()) return [];
    if (n % 16 === 0) await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 1); });
    const day = days[n];
    if (!validDay(day)) continue;
    const digest = fileBytes(ctx.filesDir + '/digest/' + day + '.json') + fileBytes(ctx.filesDir + '/diary/' + day + '.json');
    const transcript = fileBytes(ctx.filesDir + '/transcripts/' + day + '.jsonl');
    out.push({ day: day, digest: digest, transcript: transcript });
  }
  return out;
}
