import { ServiceFailure, validDevice } from '../official/OfficialWire';

export interface FeedbackMessage {
  id: string;
  at: number;
  from: string;
  text: string;
  hasDiagnostics: boolean;
  screenshots: number;
}

export interface FeedbackTicket {
  id: string;
  status: string;
  createdAt: number;
  updatedAt: number;
  messages: FeedbackMessage[];
  readCount?: number;
}

export interface FeedbackDraft {
  ticket: string;
  clientRequestId: string;
  source: string;
  text: string;
  screenshots: string[];
  diagnostics: string;
}

export interface FeedbackState {
  since: number;
  checkedAt: number;
  tickets: FeedbackTicket[];
  drafts: FeedbackDraft[];
}

export interface FeedbackPull {
  serverTime: number;
  tickets: FeedbackTicket[];
}

export interface FeedbackReceipt {
  ticketId?: string;
  messageId?: string;
  createdAt?: number;
  at?: number;
}

export function emptyFeedback(): FeedbackState {
  return { since: 0, checkedAt: 0, tickets: [], drafts: [] };
}

export function emptyDraft(ticket: string, request: string, source: string = 'settings'): FeedbackDraft {
  return { ticket: ticket, clientRequestId: request, source: source, text: '', screenshots: [], diagnostics: '' };
}

export function ticketId(value: string): boolean {
  return typeof value === 'string' && /^FB-[0-9A-HJKMNP-TV-Z]{8}$/.test(value);
}

export function canSend(draft: FeedbackDraft): boolean {
  return (draft.text.trim().length > 0 || draft.screenshots.length > 0) && draft.text.length <= 4000 &&
    draft.screenshots.length <= 3 && validDevice(draft.clientRequestId);
}

export function replyCount(ticket: FeedbackTicket): number {
  return ticket.messages.filter((m: FeedbackMessage): boolean => m.from === 'team').length;
}

export function unread(ticket: FeedbackTicket): boolean {
  return replyCount(ticket) > (ticket.readCount ?? 0);
}

export function hasUnread(state: FeedbackState): boolean {
  return state.tickets.some(unread);
}

export function feedbackDue(state: FeedbackState, now: number): boolean {
  const active = state.tickets.some((row: FeedbackTicket): boolean =>
    row.status !== 'closed' || now - row.updatedAt < 30 * 86400000);
  const elapsed = now - state.checkedAt;
  return state.checkedAt <= 0 || elapsed < 0 || elapsed >= (active ? 600000 : 3600000);
}

function validMessage(m: FeedbackMessage, local: boolean): boolean {
  return typeof m.id === 'string' && ((m.id === '' && local && m.from === 'me') || /^\d+$/.test(m.id)) &&
    Number.isSafeInteger(m.at) && m.at > 0 && (m.from === 'team' || m.from === 'me') &&
    typeof m.text === 'string' && typeof m.hasDiagnostics === 'boolean' &&
    Number.isInteger(m.screenshots) && m.screenshots >= 0 && m.screenshots <= 3;
}

function validTicket(t: FeedbackTicket, local: boolean): boolean {
  return ticketId(t.id) && (t.status === 'open' || t.status === 'closed') &&
    Number.isSafeInteger(t.createdAt) && t.createdAt > 0 && Number.isSafeInteger(t.updatedAt) && t.updatedAt > 0 &&
    Array.isArray(t.messages) && t.messages.length > 0 && t.messages.every((m: FeedbackMessage): boolean => validMessage(m, local)) &&
    (t.readCount === undefined || (Number.isInteger(t.readCount) && t.readCount >= 0));
}

export function validDraft(draft: FeedbackDraft): boolean {
  return (draft.ticket === '' || ticketId(draft.ticket)) && validDevice(draft.clientRequestId) &&
    ['settings', 'crash', 'transcribe', 'digest', 'official', 'recording', 'other'].includes(draft.source) &&
    typeof draft.text === 'string' && draft.text.length <= 4000 && typeof draft.diagnostics === 'string' &&
    draft.diagnostics.length <= 65536 && Array.isArray(draft.screenshots) && draft.screenshots.length <= 3 &&
    draft.screenshots.every((shot: string): boolean => typeof shot === 'string' && shot.length <= 666668 &&
      shot.startsWith('/9j/') && /^[A-Za-z0-9+/]+=*$/.test(shot));
}

export function decodeFeedback(text: string): FeedbackState {
  if (text === '') return emptyFeedback();
  try {
    const state = JSON.parse(text) as FeedbackState;
    if (Number.isSafeInteger(state.since) && state.since >= 0 && Number.isSafeInteger(state.checkedAt) &&
      state.checkedAt >= 0 && Array.isArray(state.drafts) && state.drafts.every(validDraft) &&
      Array.isArray(state.tickets) && state.tickets.every((t: FeedbackTicket): boolean => validTicket(t, true))) {
      return state;
    }
  } catch (_) {}
  throw new ServiceFailure('LOCAL_STATE_INVALID');
}

function mergeTicket(state: FeedbackState, next: FeedbackTicket, initial: boolean): void {
  const old = state.tickets.find((t: FeedbackTicket): boolean => t.id === next.id);
  const messages = new Map<string, FeedbackMessage>();
  if (old) {
    for (const m of old.messages) {
      if (m.id === '' && next.messages.some((row: FeedbackMessage): boolean => row.from === 'me' &&
        (row.at === m.at || row.text === m.text))) continue;
      messages.set(m.id, m);
    }
  }
  for (const m of next.messages) messages.set(m.id, m);
  next.messages = Array.from(messages.values()).sort((a: FeedbackMessage, b: FeedbackMessage): number =>
    a.at - b.at || Number(a.id) - Number(b.id));
  next.readCount = old?.readCount ?? (initial ? replyCount(next) : 0);
  state.tickets = state.tickets.filter((t: FeedbackTicket): boolean => t.id !== next.id);
  state.tickets.push(next);
}

function order(state: FeedbackState): void {
  state.tickets.sort((a: FeedbackTicket, b: FeedbackTicket): number => b.updatedAt - a.updatedAt);
}

export function mergePull(state: FeedbackState, pull: FeedbackPull, now: number): void {
  if (!Number.isSafeInteger(pull.serverTime) || pull.serverTime < state.since || !Array.isArray(pull.tickets) ||
    !pull.tickets.every((t: FeedbackTicket): boolean => validTicket(t, false))) {
    throw new ServiceFailure('INVALID_REPLY');
  }
  const first = state.since === 0 && state.tickets.length === 0;
  for (const t of pull.tickets) mergeTicket(state, t, first && now - t.updatedAt > 7 * 86400000);
  state.since = pull.serverTime;
  state.checkedAt = now;
  order(state);
}

export function acknowledge(state: FeedbackState, draft: FeedbackDraft, receipt: FeedbackReceipt): string {
  const create = draft.ticket === '';
  const id = create ? (receipt.ticketId ?? '') : draft.ticket;
  const at = (create ? receipt.createdAt : receipt.at) ?? 0;
  const messageId = create ? '' : (receipt.messageId ?? '');
  if (!ticketId(id) || !Number.isSafeInteger(at) || at <= 0 ||
    (!create && (typeof messageId !== 'string' || !/^\d+$/.test(messageId)))) {
    throw new ServiceFailure('INVALID_REPLY');
  }
  const old = state.tickets.find((row: FeedbackTicket): boolean => row.id === id);
  const message: FeedbackMessage = { id: messageId, at: at, from: 'me', text: draft.text,
    hasDiagnostics: draft.diagnostics !== '', screenshots: draft.screenshots.length };
  if (!old || (!create && !old.messages.some((item: FeedbackMessage): boolean => item.id === messageId))) {
    const ticket: FeedbackTicket = { id: id, createdAt: old?.createdAt ?? at, updatedAt: Math.max(at, old?.updatedAt ?? 0),
      status: 'open', messages: [message] };
    mergeTicket(state, ticket, false);
    order(state);
  }
  state.drafts = state.drafts.filter((d: FeedbackDraft): boolean => d.clientRequestId !== draft.clientRequestId);
  return id;
}
