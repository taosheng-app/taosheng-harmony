import { Modules, Part } from '../modules/Modules';
import { http } from '@kit.NetworkKit';
import { LinkEvents, LinkFailure, LinkReceiver, LinkTicket, RemoteLink, linkList } from './LinkWire';
import { LinkPayload } from './LinkPacks';
import { Opening, validLink, validJob } from './LinkRules';
import { hexDigest, utf8 } from '../official/OfficialCrypto';

interface OpenBody {
  until: number;
  links: string | string[];
}

interface UploadReply {
  received: number;
}

export class LinkTransfer {
  cancelled: boolean = false;
  abort?: () => void;

  cancel(): void {
    this.cancelled = true;
    this.abort?.();
    this.abort = undefined;
  }

  check(): void {
    if (this.cancelled) throw new Error('link_changed');
  }
}

function headers(t: LinkTicket): Record<string, string> {
  if (!t.ticket || t.access !== 'member' || Date.now() >= t.expiresAt) throw new LinkFailure(401);
  return { 'Authorization': 'Bearer ' + t.ticket, 'Cache-Control': 'no-store' };
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => { setTimeout(resolve, ms); });
}

/** 控制消息、事件流和文件片段使用同一张短期通行证。关闭时可以直接中断正在上传的片段。 */
export class LinkRelay {
  private async request(t: LinkTicket, path: string, method: http.RequestMethod, body?: string | ArrayBuffer,
    job?: LinkTransfer, offset: number = 0, total: number = 0): Promise<string> {
    if (!Modules.has(Part.Agent)) throw new LinkFailure(403);
    job?.check();
    const h = headers(t);
    if (body !== undefined) h['Content-Type'] = total ? 'application/octet-stream' : 'application/json';
    if (total) {
      h['X-Link-Total'] = String(total);
      h['X-Link-Offset'] = String(offset);
    }
    const req = http.createHttp();
    if (job) job.abort = () => { req.destroy(); };
    try {
      const options: http.HttpRequestOptions = { method: method, header: h, maxRedirects: 0,
        usingCache: false, connectTimeout: 8000, readTimeout: 8000, maxLimit: 256 * 1024,
        expectDataType: http.HttpDataType.STRING };
      if (body !== undefined) options.extraData = body;
      const r = await req.request(t.relay + path, options);
      if (r.responseCode < 200 || r.responseCode >= 300) throw new LinkFailure(r.responseCode);
      if (typeof r.result !== 'string') throw new Error('link_invalid');
      return r.result;
    } catch (e) {
      job?.check();
      if (e instanceof LinkFailure) throw e;
      throw new Error('link_network');
    } finally {
      if (job) job.abort = undefined;
      if (!job?.cancelled) req.destroy();
    }
  }

  async links(t: LinkTicket): Promise<RemoteLink[]> {
    return linkList(await this.request(t, '/links', http.RequestMethod.GET));
  }

  async register(t: LinkTicket, id: string, code: string): Promise<void> {
    if (!validLink(id) || !/^[0-9a-f]{32}$/.test(code)) throw new Error('link_invalid');
    const data = JSON.stringify({ id: id, pairHash: hexDigest(utf8(code)) });
    try {
      await this.request(t, '/links', http.RequestMethod.POST, data);
    } catch (e) {
      if (e instanceof LinkFailure) throw e;
      if (!(await this.links(t)).some((r: RemoteLink): boolean => r.id === id)) {
        await this.request(t, '/links', http.RequestMethod.POST, data);
      }
    }
  }

  async remove(t: LinkTicket, id: string): Promise<void> {
    if (!validLink(id)) throw new Error('link_invalid');
    await this.request(t, '/links/' + id, http.RequestMethod.DELETE);
  }

  async announce(t: LinkTicket, gate?: Opening): Promise<void> {
    if (!gate) {
      await this.request(t, '/close', http.RequestMethod.POST, '{}');
      return;
    }
    if (gate.link && !validLink(gate.link)) throw new Error('link_invalid');
    const data: OpenBody = { until: gate.until, links: gate.link ? [gate.link] : 'all' };
    await this.request(t, '/open', http.RequestMethod.POST, JSON.stringify(data));
  }

  async fail(t: LinkTicket, job: string, reason: string): Promise<void> {
    if (!validJob(job)) return;
    const data: Record<string, string> = { 'code': reason === 'gone' ? 'gone' : 'preparing' };
    if (reason !== 'gone') data['reason'] = ['storage', 'slow', 'changed', 'pack', 'reset'].includes(reason) ? reason : 'pack';
    await this.request(t, '/jobs/' + job + '/fail', http.RequestMethod.POST, JSON.stringify(data));
  }

  async upload(t: LinkTicket, job: string, content: LinkPayload, offset: number, transfer: LinkTransfer,
    progress: (sent: number, size: number) => void): Promise<void> {
    const total = content.size;
    if (!validJob(job) || !Number.isSafeInteger(offset) || offset < 0 || offset >= total ||
      !Number.isSafeInteger(total) || total > 32 * 1024 * 1024) throw new Error('link_range');
    let size = 65536;
    let failures = 0;
    let sent = offset;
    let attempted = sent;
    while (sent < total) {
      transfer.check();
      progress(sent, total);
      const length = Math.min(total - sent, size);
      attempted = Math.max(attempted, sent + length);
      const bytes = content.read(sent, length);
      transfer.check();
      const start = Date.now();
      let raw: string = '';
      try {
        raw = await this.request(t, '/jobs/' + job, http.RequestMethod.POST, bytes, transfer, sent, total);
      } catch (e) {
        transfer.check();
        if (e instanceof LinkFailure) {
          if (e.status !== 429 || ++failures > 20) throw e;
          await delay(400);
        } else {
          if (++failures > 3) throw new Error('link_network');
          size = Math.max(16384, Math.floor(length / 2));
          if (failures % 2 === 0) await delay(500);
        }
        continue;
      }
      transfer.check();
      const result = JSON.parse(raw) as UploadReply;
      // 回执丢失后服务端可能比本次重传的短片段更靠前。不能超出本机实际尝试发送过的范围。
      if (!Number.isSafeInteger(result.received) || result.received <= sent || result.received > attempted) {
        throw new Error('link_invalid');
      }
      sent = result.received;
      failures = 0;
      const bytesPerStep = Math.floor(length * 1500 / Math.max(1, Date.now() - start));
      size = Math.max(16384, Math.min(1048576, size * 2, bytesPerStep));
    }
    transfer.check();
    progress(total, total);
  }

  listen(t: LinkTicket, stream: LinkTransfer, connected: () => void, receive: LinkReceiver): Promise<void> {
    if (!Modules.has(Part.Agent)) return Promise.reject(new LinkFailure(403));
    stream.check();
    const h = headers(t);
    h['Accept'] = 'text/event-stream';
    return new Promise<void>((resolve: () => void, reject: (error: Error | LinkFailure) => void) => {
      const req = http.createHttp();
      const parser = new LinkEvents(receive);
      let alive = true;
      let started = false;
      let events = false;
      let last = Date.now();
      let watch = -1;
      const finish = (failure?: Error | LinkFailure): void => {
        if (!alive) return;
        alive = false;
        stream.abort = undefined;
        if (watch >= 0) clearInterval(watch);
        req.destroy();
        if (failure && !stream.cancelled) reject(failure);
        else resolve();
      };
      stream.abort = () => { finish(); };
      watch = setInterval(() => {
        if (Date.now() - last > 60000 || Date.now() < last) finish(new Error('link_network'));
      }, 5000);
      req.on('headersReceive', (header: Object) => {
        const map = header as Record<string, string>;
        const content = map['content-type'] ?? map['Content-Type'] ?? '';
        if (typeof content === 'string') events = content.toLowerCase().startsWith('text/event-stream');
      });
      req.on('dataReceive', (data: ArrayBuffer) => {
        if (!alive || stream.cancelled || !events) return;
        last = Date.now();
        try {
          if (!started) {
            started = true;
            connected();
          }
          parser.push(new Uint8Array(data));
        } catch (_) {
          finish(new Error('link_invalid'));
        }
      });
      req.on('dataEnd', () => {
        if (started) finish();
        else setTimeout(() => { finish(new Error('link_network')); }, 150);
      });
      req.requestInStream(t.relay + '/stream', { method: http.RequestMethod.GET, header: h, maxRedirects: 0,
        usingCache: false, connectTimeout: 10000, readTimeout: 16 * 60000 }).then((status: number) => {
        if (status !== 200) finish(new LinkFailure(status));
      }).catch(() => { finish(new Error('link_network')); });
    });
  }
}
