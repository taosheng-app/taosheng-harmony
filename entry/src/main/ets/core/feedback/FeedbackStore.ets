import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { BuildInfo } from '../BuildInfo';
import { DeviceFiles } from '../official/DeviceFiles';
import { OfficialSession } from '../official/OfficialSession';
import { ServiceFailure } from '../official/OfficialWire';
import { utf8 } from '../official/OfficialCrypto';
import { acknowledge, canSend, decodeFeedback, emptyDraft, feedbackDue, FeedbackDraft, FeedbackPull,
  FeedbackReceipt, FeedbackState, hasUnread, mergePull, replyCount, ticketId, validDraft } from './FeedbackData';

interface FeedbackApp {
  version: string;
  model: string;
  platform: string;
}

interface FeedbackPayload {
  clientRequestId: string;
  text: string;
  screenshots?: string[];
  diagnostics?: string;
  source?: string;
  app?: FeedbackApp;
}

interface Removal {
  ok: boolean;
}

function payload(draft: FeedbackDraft): string {
  const data: FeedbackPayload = { clientRequestId: draft.clientRequestId, text: draft.text };
  if (draft.screenshots.length > 0) data.screenshots = draft.screenshots;
  if (draft.diagnostics !== '') {
    if (utf8(draft.diagnostics).length > 65536) throw new ServiceFailure('REQUEST_TOO_LARGE');
    data.diagnostics = draft.diagnostics;
  }
  if (draft.ticket === '') {
    data.source = draft.source;
    data.app = { version: BuildInfo.version(), model: deviceInfo.productModel, platform: 'HarmonyOS' };
  }
  return JSON.stringify(data);
}

export class FeedbackStore {
  private static singleton: FeedbackStore | undefined = undefined;
  private readonly files: DeviceFiles;
  private readonly service: OfficialSession;
  private state: FeedbackState | undefined = undefined;
  private queue: Promise<void> = Promise.resolve();

  constructor(ctx: common.Context) {
    this.files = new DeviceFiles(ctx);
    this.service = OfficialSession.get(ctx);
  }

  static get(ctx: common.Context): FeedbackStore {
    if (!FeedbackStore.singleton) FeedbackStore.singleton = new FeedbackStore(ctx);
    return FeedbackStore.singleton;
  }

  private async serialize<T>(job: () => Promise<T>): Promise<T> {
    const task = this.queue.then(job);
    this.queue = task.then((): void => {}, (): void => {});
    return task;
  }

  view(): FeedbackState {
    if (!this.state) this.state = decodeFeedback(this.files.read('feedback'));
    return this.state;
  }

  private snapshot(): FeedbackState {
    const current = this.view();
    return { since: current.since, checkedAt: current.checkedAt, tickets: current.tickets.slice(),
      drafts: current.drafts.slice() };
  }

  private save(next: FeedbackState): void {
    this.files.write('feedback', JSON.stringify(next));
    this.state = next;
    AppStorage.setOrCreate<boolean>('feedbackUnread', hasUnread(next));
  }

  draft(ticket: string, source: string): FeedbackDraft {
    const found = this.view().drafts.find((d: FeedbackDraft): boolean => d.ticket === ticket);
    return found ? JSON.parse(JSON.stringify(found)) as FeedbackDraft : emptyDraft(ticket, util.generateRandomUUID().toLowerCase(), source);
  }

  remember(draft: FeedbackDraft): void {
    if (!validDraft(draft)) throw new ServiceFailure('INVALID_REQUEST');
    const state = this.snapshot();
    const original = state.drafts.find((row: FeedbackDraft): boolean => row.ticket === draft.ticket);
    if (original?.clientRequestId === draft.clientRequestId) return;
    const blank = draft.text === '' && !draft.screenshots.length && draft.diagnostics === '';
    if (blank && !original) return;
    state.drafts = state.drafts.filter((row: FeedbackDraft): boolean => row.ticket !== draft.ticket);
    if (!blank) state.drafts.push(JSON.parse(JSON.stringify(draft)) as FeedbackDraft);
    this.save(state);
  }

  read(id: string): void {
    const state = this.snapshot();
    const index = state.tickets.findIndex(row => row.id === id);
    if (index < 0) return;
    const old = state.tickets[index];
    const count = replyCount(old);
    if ((old.readCount ?? 0) === count) return;
    state.tickets[index] = { id: old.id, createdAt: old.createdAt, updatedAt: old.updatedAt, status: old.status,
      readCount: count, messages: old.messages };
    this.save(state);
  }

  send(draft: FeedbackDraft): Promise<string> {
    if (!canSend(draft) || !validDraft(draft)) return Promise.reject(new ServiceFailure('INVALID_REQUEST'));
    const copy = JSON.parse(JSON.stringify(draft)) as FeedbackDraft;
    return this.serialize(async (): Promise<string> => {
      // 先落盘再发送。超时重试沿用同一编号，编辑内容后由编辑器换一个编号。
      this.remember(copy);
      const path = copy.ticket === '' ? '/v1/feedback' : '/v1/feedback/' + copy.ticket + '/messages';
      const response = await this.service.request({ path: path, body: payload(copy), allowRegistration: true });
      const state = this.snapshot();
      const id = acknowledge(state, copy, JSON.parse(response) as FeedbackReceipt);
      this.save(state);
      return id;
    });
  }

  remove(id: string): Promise<void> {
    return this.serialize(async (): Promise<void> => {
      if (!ticketId(id)) throw new ServiceFailure('INVALID_REQUEST');
      const text = await this.service.request({ path: '/v1/feedback/' + id + '/delete', body: '{}' });
      if ((JSON.parse(text) as Removal).ok !== true) throw new ServiceFailure('INVALID_REPLY');
      const next = this.snapshot();
      next.tickets = next.tickets.filter(row => row.id !== id);
      next.drafts = next.drafts.filter(row => row.ticket !== id);
      this.save(next);
    });
  }

  refresh(foreground: boolean): Promise<boolean> {
    return this.serialize(async (): Promise<boolean> => {
      if (!this.service.registered()) return false;
      const now = Date.now();
      const previous = this.snapshot();
      if (foreground) {
        AppStorage.setOrCreate<boolean>('feedbackUnread', hasUnread(previous));
        if (!feedbackDue(previous, now)) return false;
        previous.checkedAt = now;
        this.save(previous);
      }
      const body = await this.service.request({ path: '/v1/feedback?since=' + String(previous.since) });
      const current = this.snapshot();
      const pull = JSON.parse(body) as FeedbackPull;
      mergePull(current, pull, now);
      this.save(current);
      return current.tickets.some(ticket => {
        const old = previous.tickets.find(item => item.id === ticket.id);
        const count = replyCount(ticket);
        return count > (ticket.readCount ?? 0) && count > (old ? replyCount(old) : 0);
      });
    });
  }
}
