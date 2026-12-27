import { RecorderTransport, Mailbox, leBytes, little } from './Transport';
import { blankStatus, RecorderDriver, CardRecording, TransferSink, RecorderStatus } from './RecorderDriver';
import { BeanSession } from './BeanSession';
import { BeanParser, BeanFrame, BeanCursor, BEAN_NOTIFY, BEAN_WRITE, beanFrame, beanRequest, beanInfo,
  beanPage, beanPower, beanState, validOpus20 } from './BeanProtocol';

export interface BeanListener {
  stopped: boolean;
  packet(name: string, sequence: number, data: Uint8Array): void;
}

export class BeanDriver implements RecorderDriver {
  link: RecorderTransport;
  status: RecorderStatus = blankStatus();
  private session = new BeanSession();
  private inbox = new Mailbox<BeanFrame>();
  private expected: string;
  private busy: boolean = false;
  private listed: CardRecording[] = [];

  constructor(link: RecorderTransport, expected: string) {
    this.link = link;
    this.expected = expected;
    link.onClose(() => {
      this.inbox.close();
      this.session.clear();
    });
  }

  private receive(frame: BeanFrame): void {
    const data = frame.body;
    if (frame.command === 0x0103 && data.length >= 2) {
      this.status.percent = beanPower(data[0]);
      this.status.casePercent = beanPower(data[1]);
    } else if (frame.command === 0x0104 && data.length >= 2) this.status.charging = data[0] === 1;
    else if (frame.command === 0x1882 && data[0] <= 2) this.status.state = beanState(data[0]);
    else if (frame.command === 0x1a06 && data.length >= 4 && little(data, 0, 4)) this.status.state = 'recording';
    else if ([0x1a08, 0x1a12, 0x1a0a].includes(frame.command)) {
      if (this.busy) this.inbox.push(frame);
    } else this.inbox.push(frame);
  }

  private async ask(command: number, payload?: Uint8Array, file: number = 0): Promise<Uint8Array> {
    this.inbox.clear();
    await this.link.write(BEAN_WRITE, beanFrame(command, payload), true);
    const frame = await this.inbox.until(8000, (f: BeanFrame): boolean => f.command === command &&
      (!file || (f.body.length >= 4 && little(f.body, 0, 4) === file)));
    if (!frame.ok) throw new Error('card_command');
    return frame.body;
  }

  async open(): Promise<void> {
    const parser = new BeanParser();
    await this.link.notify(BEAN_NOTIFY, (data: Uint8Array) => {
      for (const frame of parser.feed(data)) this.receive(frame);
    });
    await this.refresh();
    this.session.finish(await this.ask(0x2e01, this.session.start()));
  }

  async refresh(): Promise<void> {
    if (this.busy) throw new Error('card_busy');
    beanInfo(this.status, await this.ask(0x0101), this.expected);
  }

  async files(): Promise<CardRecording[]> {
    await this.refresh();
    if (this.status.state !== 'stopped') throw new Error('card_writing');
    const found = new Map<string, CardRecording>();
    const current = new Set<string>();
    const now = Date.now();
    for (let page = 0; page <= 65535; page++) {
      const data = beanPage(await this.ask(0x1b0e, leBytes(page, 2)), now);
      if (this.status.state !== 'stopped') throw new Error('card_writing');
      if (data.active) current.add(String(data.active));
      for (const f of data.files) {
        if (found.has(f.name)) throw new Error('card_frame');
        found.set(f.name, f);
      }
      if (data.count < 10) break;
      if (page === 65535) throw new Error('card_overflow');
    }
    this.listed = Array.from(found.values()).filter((f: CardRecording): boolean => !current.has(f.name))
      .sort((a: CardRecording, b: CardRecording): number => b.start - a.start);
    return this.listed.slice();
  }

  private async header(id: number, at: number, live: boolean): Promise<Uint8Array> {
    for (let attempt = 0; attempt < 4; attempt++) {
      const header = await this.ask(0x1a07, beanRequest(id, at, live), id);
      if (header.length < 87) throw new Error('card_frame');
      if (header[86] === 4) {
        await new Promise<void>((resolve) => setTimeout(resolve, 1000));
        continue;
      }
      if (!live && header[86] !== 0) throw new Error('card_writing');
      this.session.beginFile(header, id);
      return header;
    }
    throw new Error('card_busy');
  }

  async pull(file: CardRecording, sink: TransferSink): Promise<void> {
    if (!this.listed.some((f: CardRecording): boolean => f.name === file.name && f.revision === file.revision)) {
      throw new Error('card_file');
    }
    if (sink.offset % 160) throw new Error('card_gap');
    await this.refresh();
    if (this.status.state !== 'stopped') throw new Error('card_writing');
    this.busy = true;
    try {
      const first = Math.max(0, sink.offset / 160 - 1);
      const header = await this.header(Number(file.name), first * 166, false);
      const cursor = new BeanCursor(sink.offset, little(header, 4, 4));
      file.size = cursor.size;
      file.duration = file.size / 160 * 20;
      let deadline = Date.now() + 45000;
      while (!cursor.complete) {
        if (sink.cancelled) throw new Error('card_cancelled');
        if (this.status.state !== 'stopped') throw new Error('card_writing');
        const frame = await this.inbox.receive(deadline - Date.now());
        if (frame.command === 0x1a0a) throw new Error('card_gap');
        if (frame.command !== 0x1a08 && frame.command !== 0x1a12) continue;
        const payload = frame.body;
        if (payload.length % 166) throw new Error('card_frame');
        for (let i = 0; i < payload.length; i += 166) {
          const seq = little(payload, i, 4);
          const packet = this.session.readPacket(seq, payload.slice(i + 5, i + 165));
          if (cursor.accept(seq, packet)) {
            sink.write(packet);
            deadline = Date.now() + 45000;
          }
        }
      }
    } finally {
      this.session.endFile();
      this.busy = false;
    }
  }

  /** 已经按下实体录音键才订阅。不因打开设置或选择设备远程开录。 */
  async stream(listener: BeanListener): Promise<void> {
    await this.refresh();
    if (listener.stopped || this.status.state !== 'recording') return;
    this.busy = true;
    try {
      const directory = await this.ask(0x1a0e, leBytes(0, 2));
      const at = 2 + little(directory, 0, 2) * 8;
      const file = little(directory, at, 4);
      let ms = little(directory, at + 4, 4);
      for (let i = 2; i < at; i += 8) {
        if (little(directory, i, 4) === file) ms = Math.max(ms, little(directory, i + 4, 4));
      }
      if (!file || ms > 604800000 || listener.stopped) return;
      const first = Math.max(0, Math.floor(ms / 20) - 50);
      await this.header(file, first * 166, true);
      let last = -1;
      let deadline = Date.now() + 12000;
      let origin = 0;
      while (!listener.stopped && this.status.state === 'recording') {
        const frame = await this.inbox.receive(deadline - Date.now());
        if (frame.command === 0x1a0a) break;
        if (frame.command !== 0x1a08 && frame.command !== 0x1a12) continue;
        const data = frame.body;
        if (data.length % 166) throw new Error('card_frame');
        for (let i = 0; i < data.length; i += 166) {
          if (listener.stopped) return;
          const seq = little(data, i, 4);
          if (seq < first || seq <= last) continue;
          if (last >= 0 && seq !== last + 1) throw new Error('card_gap');
          const packet = this.session.readPacket(seq, data.slice(i + 5, i + 165));
          if (!validOpus20(packet)) throw new Error('card_frame');
          const now = Date.now();
          if (last < 0) origin = now - seq * 20;
          if (now - origin - seq * 20 > 4000) throw new Error('card_gap');
          last = seq;
          listener.packet(String(file), seq, packet);
          deadline = now + 12000;
        }
      }
    } finally {
      this.session.endFile();
      this.busy = false;
    }
  }

  interruptStream(): void {
    if (this.busy) this.inbox.push({ command: 0x1a0a, ok: true, body: new Uint8Array(0) });
  }

  async accept(_file: CardRecording): Promise<void> {}
  async close(): Promise<void> { this.link.close(); }
}
