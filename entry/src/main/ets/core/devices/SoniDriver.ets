import { Mailbox, RecorderTransport, bytesJoin, little } from './Transport';
import { CardRecording, RecorderDriver, RecorderStatus, TransferSink, blankStatus } from './RecorderDriver';
import { SoniEntry, SoniFrame, SoniParser, SONI_BUTTONS, SONI_NOTIFY, SONI_WRITE, SC_FILES, SC_AUDIO,
  SC_CONTROL, SC_KEY, scClock, scDownload, scEntries, scFinished, scFrame, scOpusMs, scStart, scText } from './SoniProtocol';

export interface SoniEvents {
  discontinuity(): void;
  audio(frame: SoniFrame): void;
  button(key: number): void;
  disconnected(): void;
}

export class SoniDriver implements RecorderDriver {
  link: RecorderTransport;
  status: RecorderStatus = blankStatus();
  events?: SoniEvents;
  private control = new Mailbox<SoniFrame>();
  private transfer = new Mailbox<SoniFrame>();
  private sequence: number = 0;
  private format: string = '';
  private listed = new Map<string, SoniEntry>();
  private busy: boolean = false;

  constructor(link: RecorderTransport) {
    this.link = link;
    this.link.onClose(() => {
      this.control.close();
      this.transfer.close();
      this.events?.disconnected();
    });
  }

  private async subscribe(uuid: string): Promise<void> {
    const parser = new SoniParser();
    await this.link.notify(uuid, (bytes: Uint8Array) => {
      for (const frame of parser.feed(bytes)) {
        this.link.write(SONI_WRITE, scFrame(frame.seq, SC_KEY), false).catch(() => {});
        if (uuid === SONI_NOTIFY && frame.discontinuous) this.events?.discontinuity();
        if (frame.type === SC_AUDIO) {
          this.events?.audio(frame);
        } else if (frame.type === SC_KEY && [1, 3, 5, 7].includes(frame.command)) {
          this.status.state = frame.command === 3 ? 'stopped' : frame.command === 5 ? 'paused' : 'recording';
          this.events?.button(frame.command);
        } else if (frame.type === SC_FILES && frame.command >= 3 && frame.command <= 5) {
          this.transfer.push(frame);
        } else this.control.push(frame);
      }
    });
  }

  private send(type: number, cmd: number, data?: Uint8Array): Promise<void> {
    return this.link.write(SONI_WRITE, scFrame(this.sequence++, type, cmd, data), false);
  }

  private async ask(type: number, cmd: number, attempts: number = 1): Promise<Uint8Array | undefined> {
    for (let i = 0; i < attempts; i++) {
      this.control.clear();
      await this.send(type, cmd);
      try {
        const answer = await this.control.until(4000,
          (f: SoniFrame): boolean => f.type === type && f.command === cmd + 1);
        return answer.body;
      } catch (e) {
        if ((e as Error).message !== 'card_timeout') throw e as Error;
      }
    }
    return undefined;
  }

  async open(): Promise<void> {
    await this.subscribe(SONI_NOTIFY);
    try { await this.subscribe(SONI_BUTTONS); } catch (_) {}
    await this.battery(3);
    const version = await this.ask(SC_CONTROL, 10);
    if (version) this.status.version = scText(version).replace(/[^\x20-\x7e]/g, '').slice(0, 24);
    await this.storage();
    await this.readState();
    if (this.status.state === 'stopped') await this.send(SC_CONTROL, 0, scClock(new Date()));
  }

  private async battery(attempts: number): Promise<void> {
    const b = await this.ask(SC_CONTROL, 3, attempts);
    if (!b?.length) throw new Error('card_type');
    this.status.percent = b[0] <= 100 ? b[0] : -1;
    this.status.charging = b[0] === 110;
  }

  private async storage(): Promise<void> {
    const data = await this.ask(SC_CONTROL, 1);
    if (data && data.length >= 8) {
      this.status.total = little(data, 4, 4) * 1024;
      this.status.free = little(data, 0, 4) * 1024;
    }
  }

  async readState(): Promise<string> {
    const reply = await this.ask(SC_KEY, 19);
    const code = reply?.[0] ?? 0;
    this.status.state = code === 1 ? 'recording' : code === 2 ? 'stopped' : code === 3 ? 'paused' : '';
    return this.status.state;
  }

  async current(state: string): Promise<string> {
    if (!state || state === 'stopped') return '';
    const name = await this.ask(SC_KEY, 23);
    return name?.length ? scText(name) : '';
  }

  audioCommand(command: number): Promise<void> {
    if (this.busy || ![0, 2].includes(command)) throw new Error('card_busy');
    return this.send(SC_AUDIO, command);
  }

  async refresh(): Promise<void> {
    await this.battery(2);
    await this.storage();
    await this.readState();
  }

  private async directory(): Promise<SoniEntry[]> {
    this.control.clear();
    await this.send(SC_FILES, 0);
    const result = new Map<string, SoniEntry>();
    let received = false;
    for (let i = 0; i < 10000; i++) {
      let frame: SoniFrame;
      try {
        frame = await this.control.until(received ? 1500 : 8000,
          (f: SoniFrame): boolean => f.type === SC_FILES && (f.command === 1 || f.command === 18));
      } catch (e) {
        if ((e as Error).message === 'card_timeout') break;
        throw e as Error;
      }
      if (frame.command === 18) break;
      received = true;
      for (const item of scEntries(frame.body)) result.set(item.name, item);
    }
    return Array.from(result.values());
  }

  private async endTransfer(): Promise<void> {
    if (!this.link.connected) return;
    await this.send(SC_FILES, 7);
    const until = Date.now() + 3000;
    try {
      while (Date.now() < until) {
        const f = await this.transfer.receive(400);
        if (f.command === 5) break;
      }
    } catch (_) {}
    this.transfer.clear();
  }

  private async probe(file: SoniEntry): Promise<void> {
    this.transfer.clear();
    await this.send(SC_FILES, 2, scDownload(file.name + '.opus', 0));
    try {
      const first = await this.transfer.until(12000, (f: SoniFrame): boolean => f.command !== 3);
      if (first.command === 5) {
        if (first.body[0] === 1) this.format = 'wav';
      } else if (first.body.length >= 4) {
        this.format = little(first.body, 0, 4) === 0x46464952 ? 'wav' : 'opus40';
      }
    } finally {
      await this.endTransfer();
    }
  }

  async files(): Promise<CardRecording[]> {
    if (this.busy || this.events) throw new Error('card_busy');
    this.busy = true;
    try {
      const state = await this.readState();
      const current = await this.current(state);
      const data = await this.directory();
      const now = Date.now();
      const ready = scFinished(data, state, current, now);
      if (!this.format && ready.length) await this.probe(ready[ready.length - 1]);
      this.listed.clear();
      const files: CardRecording[] = [];
      for (const entry of ready) {
        this.listed.set(entry.name, entry);
        const opus = this.format === 'wav' ? 0 : scOpusMs(entry);
        const duration = opus || entry.seconds * 1000;
        const start = scStart(entry.name, now);
        files.push({ name: entry.name, start: start || now - duration, duration: duration,
          format: opus ? 'opus40' : 'wav', size: opus ? entry.size : 0,
          revision: String(entry.size) + '-' + entry.seconds, estimated: !start });
      }
      return files.sort((a: CardRecording, b: CardRecording): number => b.start - a.start);
    } finally { this.busy = false; }
  }

  async pull(file: CardRecording, sink: TransferSink): Promise<void> {
    const entry = this.listed.get(file.name);
    if (!entry || file.revision !== String(entry.size) + '-' + entry.seconds) throw new Error('card_file');
    if (this.busy || this.events) throw new Error('card_busy');
    this.busy = true;
    try {
      const state = await this.readState();
      const current = await this.current(state);
      if (!scFinished([entry], state, current, Date.now()).length) throw new Error('card_writing');
      await this.readFile(file, sink);
    } finally { this.busy = false; }
  }

  private async readFile(file: CardRecording, sink: TransferSink): Promise<void> {
    const raw = file.format === 'opus40';
    const name = file.name + (raw ? '.opus' : '.wav');
    let tries = 0;
    let done = false;
    try {
      while (!done) {
        if (sink.cancelled) throw new Error('card_cancelled');
        const before = sink.offset;
        if (raw && before === file.size) return;
        this.transfer.clear();
        let total = raw ? file.size : 0;
        let skip = raw ? 0 : before;
        let header = new Uint8Array(0);
        await this.send(SC_FILES, 2, scDownload(name, raw ? before : 0));
        let started = false;
        while (true) {
          if (sink.cancelled) throw new Error('card_cancelled');
          const f = await this.transfer.receive(12000);
          if (f.command === 3) {
            started = true;
            continue;
          }
          const ended = f.command === 5 && f.body[0] === 0;
          if (started && f.gap && (f.command === 4 || (ended && (!total || sink.offset < total)))) {
            tries = sink.offset > before ? 1 : tries + 1;
            if (tries > 5) throw new Error('card_gap');
            await this.endTransfer();
            break;
          }
          if (f.command === 5) {
            if (!ended) throw new Error(f.body[0] === 1 ? 'card_file' : 'card_busy');
            if (!started || !total || skip || sink.offset !== total) throw new Error('card_gap');
            done = true;
            break;
          }
          if (!started) continue;
          let data = f.body;
          if (!raw && header.length < 8) {
            header = bytesJoin(header, data.subarray(0, 8 - header.length));
            if (header.length === 8) {
              if (little(header, 0, 4) !== 0x46464952) throw new Error('card_frame');
              total = little(header, 4, 4) + 8;
            }
          }
          if (skip) {
            const drop = Math.min(skip, data.length);
            skip -= drop;
            data = data.subarray(drop);
          }
          if (total && sink.offset + data.length > total) throw new Error('card_frame');
          if (data.length) sink.write(data);
        }
      }
    } finally {
      if (!done && this.link.connected) {
        try { await this.send(SC_FILES, 7); } catch (_) {}
      }
    }
  }

  async accept(_file: CardRecording): Promise<void> {}
  async close(): Promise<void> { this.link.close(); }
}
