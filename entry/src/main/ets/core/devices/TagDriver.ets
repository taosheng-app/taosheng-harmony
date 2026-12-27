import { util } from '@kit.ArkTS';
import { RecorderTransport, Mailbox } from './Transport';
import { CardRecording, RecorderStatus, TransferSink, RecorderDriver, blankStatus } from './RecorderDriver';
import { TagData, TagMessage, TagOffer, TAG_CONTROL, TAG_NOTICE, tagData, tagKey, tagProof } from './TagProtocol';

export interface Pairing {
  read: () => string;
  save: (token: string) => void;
  allow: boolean;
  prompt: () => void;
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve) => { setTimeout(resolve, ms); });
}

export class TagDriver implements RecorderDriver {
  link: RecorderTransport;
  status: RecorderStatus = blankStatus();
  private messages = new Mailbox<TagMessage>();
  private chunks = new Mailbox<TagData>();
  private pairing: Pairing;
  private assembler = new TagOffer();
  private caps?: string[];
  private mine: boolean = false;
  private offered?: CardRecording;
  private received?: CardRecording;
  private ended: boolean = false;
  private batch: string = '';
  private batchStatus: string = '';
  private pairingId: string = '';
  private skipped: boolean = false;

  constructor(link: RecorderTransport, pairing: Pairing) {
    this.link = link;
    this.pairing = pairing;
    this.link.onClose(() => {
      this.mine = false;
      this.messages.close();
      this.chunks.close();
    });
  }

  private receive(bytes: Uint8Array): void {
    const chunk = tagData(bytes);
    if (chunk) {
      if (this.mine) this.chunks.push(chunk);
      return;
    }
    if (bytes[0] !== 123) return;
    const message = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes)) as TagMessage;
    if (message.type === 'device_features') {
      if (Array.isArray(message.caps)) this.caps = message.caps;
    } else if (message.type === 'device_status') {
      if (message.battery_available && typeof message.battery_percent === 'number') {
        this.status.percent = Math.min(100, Math.max(0, message.battery_percent));
        this.status.charging = message.charging === true;
      }
      if (typeof message.fw_version === 'string') this.status.version = message.fw_version.slice(0, 24);
    } else if (message.type === 'unpaired') {
      this.mine = false;
      this.chunks.close('card_owner');
    } else if (message.type === 'file_start' || message.type === 'file_spans') {
      const next = this.assembler.read(message, Date.now());
      if (next) {
        this.offered = next;
        this.ended = false;
      }
      if (!next) return;
    } else if (message.type === 'file_end' && this.offered?.name === message.name) this.ended = true;
    else if (message.type === 'sync_now_done' && this.batch === message.request_id) this.batchStatus = message.status || 'failed';
    this.messages.push(message);
  }

  private send(command: string): Promise<void> {
    return this.link.write(TAG_CONTROL, util.TextEncoder.create('utf-8').encodeInto(command), true);
  }

  private async request(command: string, allow: string[], ms: number = 6000, id: string = ''): Promise<TagMessage> {
    this.messages.clear();
    await this.send(command);
    return this.messages.until(ms, (reply: TagMessage): boolean =>
      allow.includes(reply.type) && (!id || !reply.request_id || reply.request_id === id));
  }

  private async authenticate(): Promise<boolean> {
    for (let i = 0; i < 4; i++) {
      const challenge = await this.request('{"type":"auth_begin"}', ['auth_challenge', 'auth_result'], 4000);
      if (challenge.type === 'auth_challenge') {
        const key = this.pairing.read();
        if (!key) throw new Error('card_owner');
        const mac = tagProof(key, challenge.nonce ?? '');
        const reply = await this.request('{"type":"auth","mac":"' + mac + '"}', ['auth_result'], 4000);
        if (reply.status === 'ok') return true;
        if (reply.status === 'fail') throw new Error('card_owner');
      } else if (challenge.status === 'open') return false;
      await delay(600);
    }
    throw new Error('card_busy');
  }

  private async pair(): Promise<void> {
    if (!this.pairing.allow) throw new Error('card_pair');
    this.pairingId = util.generateRandomUUID();
    const id = this.pairingId;
    let result = await this.request(`{"type":"pair_begin","method":"button_confirm","request_id":"${id}"}`,
      ['pair_ready', 'pair_result'], 10000, id);
    if (result.type === 'pair_ready') {
      this.pairing.prompt();
      const deadline = Math.min(120000, Math.max(1000, Number(result.confirm_ms) || 30000));
      result = await this.messages.until(deadline + 3000, (m: TagMessage): boolean =>
        m.type === 'pair_result' && (!m.request_id || m.request_id === id));
    }
    this.pairingId = '';
    if (result.status === 'already_bonded') throw new Error('card_owner');
    if (result.status !== 'ok' || !result.token) throw new Error('card_pair');
    tagKey(result.token).fill(0);
    this.pairing.save(result.token);
    for (let i = 0; i < 4; i++) {
      if (await this.authenticate()) return;
      await delay(400);
    }
    throw new Error('card_auth');
  }

  async open(): Promise<void> {
    await this.link.notify(TAG_NOTICE, (bytes: Uint8Array) => this.receive(bytes));
    await this.refresh();
    if (!this.caps) {
      try { await this.messages.until(3000, (m: TagMessage): boolean => m.type === 'device_features'); } catch (_) {}
    }
    if (!this.caps?.includes('button_pair') || !this.caps.includes('sync_now')) throw new Error('card_firmware');
    if (!await this.authenticate()) await this.pair();
    this.mine = true;
    const offset = Math.max(-720, Math.min(840, -new Date().getTimezoneOffset()));
    await this.send(`{"type":"time_sync","epoch_ms":${Date.now()},"tz_min":${offset}}`);
    const id = util.generateRandomUUID();
    try {
      await this.request(`{"type":"skip_reset","request_id":"${id}"}`, ['skip_result'], 4000, id);
    } catch (_) {}
    await this.refresh();
  }

  async refresh(): Promise<void> {
    await this.request('{"type":"status_request"}', ['device_status']);
  }

  async unpair(): Promise<void> {
    if (!this.mine) throw new Error('card_owner');
    const result = await this.request('{"type":"unpair"}', ['pair_result']);
    if (result.status !== 'unpaired') throw new Error('card_pair');
    this.mine = false;
  }

  private async skip(file: CardRecording): Promise<void> {
    const id = util.generateRandomUUID();
    const command = `{"type":"skip_add","request_id":"${id}","fileId":"${file.name}","size":${file.size},"crc32":${file.checksum}}`;
    const result = await this.request(command, ['skip_result'], 5000, id);
    if (result.status !== 'ok') throw new Error('card_busy');
    this.skipped = true;
    this.offered = undefined;
    this.batch = '';
    this.batchStatus = '';
    await this.send(`{"fileId":"${file.name}","status":"error"}`);
  }

  async files(): Promise<CardRecording[]> {
    if (!this.mine) throw new Error('card_owner');
    // 同一时刻只接收设备当前提供的一份文件，避免跨文件确认。
    for (let round = 0; round < 1000; round++) {
      if (this.offered) {
        const file = this.offered;
        if (file.duration > 0 && !/_idea\d{4}\.opus$/.test(file.name)) return [file];
        await this.skip(file);
        continue;
      }
      if (this.batchStatus) {
        const done = this.batchStatus;
        this.batch = '';
        this.batchStatus = '';
        if (done !== 'ok' && !this.skipped) throw new Error('card_busy');
        return [];
      }
      if (!this.batch) {
        const id = util.generateRandomUUID();
        this.batch = id;
        const result = await this.request(`{"type":"sync_now","request_id":"${id}","batch":true}`,
          ['sync_now_result'], 15000, id);
        if (result.status === 'failed') {
          this.batch = '';
          throw new Error('card_busy');
        }
        continue;
      }
      await this.messages.until(50000, (): boolean => !!this.offered || !!this.batchStatus || !this.mine);
      if (!this.mine) throw new Error('card_owner');
    }
    throw new Error('card_busy');
  }

  private check(file: CardRecording): void {
    if (!this.mine) throw new Error('card_owner');
    if (!this.offered || this.offered.name !== file.name || this.offered.size !== file.size ||
      this.offered.revision !== file.revision) throw new Error('card_file');
  }

  private control(file: CardRecording, command: string, offset: number): Promise<void> {
    this.check(file);
    return this.send(`{"fileId":"${file.name}","status":"${command}","offset":${offset}}`);
  }

  private async end(file: CardRecording): Promise<void> {
    if (!this.ended) {
      await this.messages.until(10000, (m: TagMessage): boolean => m.type === 'file_end' && m.name === file.name);
    }
    this.check(file);
    if (!this.ended) throw new Error('card_file');
  }

  async pull(file: CardRecording, sink: TransferSink): Promise<void> {
    this.check(file);
    this.received = undefined;
    this.chunks.clear();
    this.ended = false;
    if (sink.offset < 0 || sink.offset > file.size) throw new Error('card_gap');
    await this.control(file, 'ready', sink.offset);
    let attempts = 0;
    let retry = false;
    let through = sink.offset;
    let started = false;
    while (sink.offset < file.size) {
      if (sink.cancelled) throw new Error('card_cancelled');
      let chunk: TagData;
      try { chunk = await this.chunks.receive(8000); }
      catch (e) {
        if ((e as Error).message !== 'card_timeout' || ++attempts > 2) throw e as Error;
        await this.control(file, started ? 'retry' : 'ready', sink.offset);
        continue;
      }
      this.check(file);
      started = true;
      const end = chunk.offset + chunk.bytes.length;
      if (end > file.size) throw new Error('card_frame');
      if (chunk.offset > sink.offset) {
        if (!retry) await this.control(file, 'retry', sink.offset);
        retry = true;
        continue;
      }
      if (end <= sink.offset) continue;
      retry = false;
      attempts = 0;
      sink.write(chunk.bytes.subarray(sink.offset - chunk.offset));
      if (sink.offset - through >= 8192 || sink.offset === file.size) {
        await this.control(file, 'chunk', sink.offset);
        through = sink.offset;
      }
    }
    await this.end(file);
    if (sink.checksum !== file.checksum) throw new Error('card_checksum');
    this.received = file;
  }

  async accept(file: CardRecording): Promise<void> {
    this.check(file);
    if (this.received !== file) throw new Error('card_unconfirmed');
    if (!this.ended) {
      await this.control(file, 'ready', file.size);
      await this.end(file);
    }
    this.received = undefined;
    this.offered = undefined;
    this.ended = false;
    await this.send(`{"fileId":"${file.name}","status":"done"}`);
  }

  async close(): Promise<void> {
    if (this.pairingId && this.link.connected) {
      try {
        await this.send(`{"type":"pair_cancel","method":"button_confirm","request_id":"${this.pairingId}"}`);
      } catch (_) {}
    }
    this.link.close();
  }
}
