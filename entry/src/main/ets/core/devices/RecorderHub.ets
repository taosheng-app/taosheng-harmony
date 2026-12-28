import { Access, Feature } from '../access/Access';
import { common } from '@kit.AbilityKit';
import { AudioInputs } from '../../platform/AudioInputs';
import { CardInput, LiveStream } from './LiveStream';
import { consumedLive } from './LiveLedger';
import { RecorderGatt } from '../../platform/RecorderGatt';
import { CardScanner, ensureBluetooth } from '../../platform/CardScanner';
import { CloudAsr } from '../CloudAsr';
import { textHash } from '../backup/VolumeFiles';
import { AsrRouter } from '../AsrRouter';
import { BEAN, SONI, TAG, RecorderPeer, SavedRecorder, sameRecorder } from './Discovery';
import { RecorderBook, prunePartials } from './RecorderBook';
import { blankStatus, CardRecording, RecorderDriver, RecorderStatus } from './RecorderDriver';
import { CardSync, transferKey } from './CardSync';
import { receipt } from './CardQueue';
import { BeanDriver } from './BeanDriver';
import { SoniDriver } from './SoniDriver';
import { TagDriver } from './TagDriver';

export interface RecordingChoice {
  audio: CardRecording;
  done: boolean;
}

export class RecorderState {
  remembered: SavedRecorder[] = [];
  nearby: RecorderPeer[] = [];
  recordings: RecordingChoice[] = [];
  checked: boolean = false;
  info: RecorderStatus = blankStatus();
  connected: string = '';
  action: string = '';
  note: string = '';
  error: string = '';
  bytes: number = 0;
  total: number = 0;
  name: string = '';
  copied: number = 0;
  readOnly: boolean = false;
  liveState: string = '';
}

/** 录音卡只有一个会话所有者，页面观察状态，不持有 GATT 连接或传输任务。 */
export class RecorderHub {
  private static current?: RecorderHub;
  readonly view = new RecorderState();
  private ctx: common.Context;
  private book: RecorderBook;
  private revision: number = 0;
  private scanner?: CardScanner;
  private transfer?: CardSync;
  private driver?: RecorderDriver;
  private connecting?: RecorderGatt;
  private stopped: boolean = false;
  private refreshedAt: number = 0;
  private lastPaint: number = 0;
  private released = new Set<string>();

  private syncAfterRelease: boolean = false;
  private temporarilyPaused: boolean = false;
  private sink?: CardInput;
  private live?: LiveStream;
  private attached?: CardInput;
  private liveId: string = '';
  private allowRemoteStart: boolean = false;
  private retryCount: number = 0;
  private retryTimer: number = -1;
  private livePending: boolean = false;

  /** The ordinary recording session is the only owner. Neither a settings visit nor night monitoring starts a card. */
  capture(input?: CardInput, paused: boolean = false): void {
    this.temporarilyPaused = paused;
    if (this.sink === input) return;
    this.sink = input;
    this.preference(false);
  }

  preference(explicit: boolean = true): void {
    if (explicit && AudioInputs.choice.startsWith('card:')) this.released.delete(AudioInputs.choice.slice(5));
    if (this.live && (this.attached !== this.sink || this.liveId !== this.targetId())) {
      if (this.view.readOnly) {
        this.suspend(false).catch(() => {});
        return;
      }
      this.live.detach();
      this.stopScan();
    }
    this.allowRemoteStart = !!this.sink && AudioInputs.choice.startsWith('card:');
    this.retryCount = 0;
    this.clearRetry();
    this.livePending = true;
    this.reconcile();
  }

  usingInput(): boolean { return !!this.live && !this.live.stopped; }

  private targetId(): string {
    if (!Access.canUse(Feature.Recorder)) return '';
    if (!this.sink || !AudioInputs.choice.startsWith('card:')) return '';
    const id = AudioInputs.choice.slice(5);
    if (this.released.has(id)) return '';
    return this.view.remembered.some((row: SavedRecorder) =>
      row.id === id && (row.kind === BEAN || row.kind === SONI)) ? id : '';
  }

  private clearRetry(): void {
    if (this.retryTimer !== -1) clearTimeout(this.retryTimer);
    this.retryTimer = -1;
  }

  private retry(): void {
    this.clearRetry();
    if (!this.targetId() || this.retryCount >= 3 || this.view.readOnly) return;
    const delay = [5000, 15000, 60000][this.retryCount++];
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      this.livePending = true;
      this.reconcile();
    }, delay);
  }

  private async suspend(temporary: boolean): Promise<void> {
    const stream = this.live;
    if (!stream) return;
    const prior = this.liveId;
    await stream.close();
    if (this.live === stream) {
      this.live = undefined;
      this.liveId = '';
      this.attached = undefined;
      AudioInputs.external('', '');
      if (this.view.liveState !== 'unconfirmed') this.view.liveState = '';
    }
    if (temporary) {
      this.livePending = true;
      if (prior === this.targetId()) this.allowRemoteStart = stream.canResume();
    }
  }

  private reconcile(): void {
    if (!this.livePending || this.view.action || this.view.readOnly) return;
    this.livePending = false;
    const id = this.targetId();
    const input = this.sink;
    if (this.live && !this.live.stopped && this.attached === input && id === this.liveId) return;
    if (!this.live && !id) return;
    this.clearRetry();
    this.perform('input', async (): Promise<void> => {
      const previous = this.liveId;
      await this.suspend(false);
      if (!id || !input) {
        if (previous && this.view.connected === previous) {
          const old = this.record(previous);
          if (!this.temporarilyPaused && this.authorized(old)) this.syncAfterRelease = true;
        }
        return;
      }
      if (this.targetId() !== id || this.sink !== input) return;
      const row = this.record(id);
      try {
        if (this.view.connected !== id) await this.reconnect(row, false);
        if (this.targetId() !== id || this.sink !== input) return;
        const link = this.requireDriver();
        const stream = new LiveStream(row, link, input, {
          state: (value: string): void => {
            if (this.liveId !== row.id || this.attached !== input) return;
            this.view.liveState = value;
            if (value === 'active') this.retryCount = 0;
            AudioInputs.external(value === 'active' ? 'card:' + row.id : '', row.name);
            this.publish();
          },
          hold: (hold: boolean): void => {
            try {
              const fresh = this.record(id);
              fresh.held = hold;
              this.book.save(fresh);
              this.load();
            } catch (_) {
              this.view.readOnly = true;
              this.view.error = 'card_store';
            }
            this.publish();
          }
        });
        this.live = stream;
        this.attached = input;
        this.liveId = id;
        const ask = this.allowRemoteStart;
        this.allowRemoteStart = false;
        await stream.start((): boolean => ask && this.sink === input && this.targetId() === id);
      } catch (e) {
        await this.suspend(false);
        this.view.liveState = 'lost';
        this.retry();
        throw e as Error;
      }
    }, true);
  }

  private constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.book = new RecorderBook(ctx);
    try { prunePartials(ctx.filesDir + '/device-private/recorders'); } catch (_) { /* 下次冷启动重试 */ }
    this.load();
  }

  static use(ctx: common.Context): RecorderHub {
    if (!RecorderHub.current) RecorderHub.current = new RecorderHub(ctx.getApplicationContext());
    return RecorderHub.current;
  }

  private publish(): void {
    AppStorage.setOrCreate<number>('cardRevision', ++this.revision);
  }

  private load(): void {
    try {
      this.view.remembered = this.book.all();
      this.view.readOnly = false;
    } catch (_) {
      this.view.readOnly = true;
      this.view.error = 'card_store';
    }
  }

  private async perform(action: string, work: () => Promise<void>, silent: boolean = false): Promise<void> {
    if (!Access.canUse(Feature.Recorder) && !['disconnect', 'forget', 'input'].includes(action)) return;
    if (this.view.action || this.view.readOnly) return;
    if (action === 'auto' && (this.live || this.targetId())) return;
    this.stopped = false;
    this.view.action = action;
    if (action !== 'input') {
      this.view.error = '';
      this.view.note = '';
    }
    this.view.bytes = 0;
    this.view.total = 0;
    this.view.copied = 0;
    this.publish();
    try {
      if (this.live && action !== 'input' && action !== 'scan') {
        const temporary = action === 'sync' || action === 'list' || action === 'refresh';
        if (!temporary) this.released.add(this.liveId);
        await this.suspend(temporary);
        this.check();
      }
      await work();
    } catch (e) {
      const code = (e as Error).message;
      if (this.stopped || code === 'card_cancelled') this.view.note = 'cancelled';
      else if (!silent || action === 'sync') this.view.error = /^card_[a-z_]+$/.test(code) ? code : 'card_connection';
    } finally {
      this.transfer = undefined;
      this.scanner = undefined;
      this.connecting = undefined;
      this.view.action = '';
      this.view.name = '';
      this.load();
      this.publish();
      this.reconcile();
      if (this.syncAfterRelease && !this.view.action && !this.targetId()) {
        this.syncAfterRelease = false;
        this.refreshedAt = 0;
        this.foreground().catch(() => {});
      }
    }
  }

  private check(): void {
    if (this.stopped) throw new Error('card_cancelled');
  }

  stopScan(): void {
    if (this.view.action === 'scan') this.cancel();
  }

  cancel(): void {
    if (!this.view.action) return;
    this.stopped = true;
    this.scanner?.stop();
    this.connecting?.close();
    this.transfer?.cancel();
    if (['pair', 'auto', 'connect'].includes(this.view.action) && !this.view.connected) this.driver?.close().catch(() => {});
    this.publish();
  }

  scan(hidden: string[] = []): Promise<void> {
    return this.perform('scan', async (): Promise<void> => {
      this.view.nearby = [];
      await ensureBluetooth(true);
      this.check();
      const scanner = new CardScanner();
      this.scanner = scanner;
      await scanner.search(10000, (_peer: RecorderPeer, list: RecorderPeer[]): boolean => {
        this.view.nearby = list.filter((p: RecorderPeer) => !hidden.includes(p.kind) &&
          !this.view.remembered.some((d: SavedRecorder) => sameRecorder(d, p)));
        if (Date.now() - this.lastPaint >= 250) {
          this.lastPaint = Date.now();
          this.publish();
        }
        return this.stopped;
      });
      if (!this.view.nearby.length && !this.stopped) this.view.note = 'empty';
    });
  }

  private clear(): void {
    this.driver = undefined;
    this.view.connected = '';
    this.view.info = blankStatus();
    this.view.recordings = [];
    this.view.checked = false;
  }

  private async release(): Promise<void> {
    const old = this.driver;
    this.clear();
    if (old) await old.close();
  }

  private record(id: string): SavedRecorder {
    const record = this.book.all().find((r: SavedRecorder) => r.id === id);
    if (!record) throw new Error('card_identity');
    return record;
  }

  private requireDriver(): RecorderDriver {
    this.check();
    const driver = this.driver;
    if (!driver || !driver.link.connected || !this.view.connected) throw new Error('card_disconnected');
    return driver;
  }

  private async open(item: SavedRecorder, peer: RecorderPeer, allowPair: boolean): Promise<void> {
    this.check();
    if (!sameRecorder(item, peer)) throw new Error('card_identity');
    await this.release();
    this.check();
    item.handle = peer.handle;
    if (peer.identity) item.identity = peer.identity;
    const link = new RecorderGatt(peer);
    this.connecting = link;
    try {
      await link.open();
      this.check();
      const driver: RecorderDriver = item.kind === BEAN ? new BeanDriver(link, item.serial ?? '') :
        item.kind === SONI ? new SoniDriver(link) : new TagDriver(link, this.book.vault(item, allowPair, () => {
          this.view.action = 'pair';
          this.publish();
        }));
      this.driver = driver;
      this.connecting = undefined;
      link.onClose(() => {
        if (this.driver !== driver) return;
        const wasReady = !!this.view.connected;
        if (this.live && this.view.connected === this.liveId) {
          this.live.disconnected();
          this.live = undefined;
          this.attached = undefined;
          this.liveId = '';
          AudioInputs.external('', '');
          this.retry();
        }
        this.clear();
        if (wasReady && !this.stopped) this.view.error = 'card_disconnected';
        this.publish();
      });
      await driver.open();
      this.check();
      if (driver !== this.driver || !link.connected) throw new Error('card_disconnected');
      if (driver.status.serial) item.serial = driver.status.serial;
      this.book.save(item);
      this.view.info = driver.status;
      this.view.connected = item.id;
      this.view.nearby = this.view.nearby.filter((p: RecorderPeer) => !sameRecorder(item, p));
      this.released.delete(item.id);
      if (this.view.action === 'connect' && this.targetId() === item.id) this.livePending = true;
      this.load();
      this.publish();
    } catch (e) {
      await this.release();
      link.close();
      throw e as Error;
    }
  }

  pair(peer: RecorderPeer): Promise<void> {
    return this.perform('connect', async (): Promise<void> => {
      await ensureBluetooth(true);
      this.check();
      await this.open(this.book.peer(peer), peer, true);
    });
  }

  private async reconnect(item: SavedRecorder, ask: boolean): Promise<void> {
    await ensureBluetooth(ask);
    this.check();
    const scanner = new CardScanner();
    this.scanner = scanner;
    const peer = await scanner.resolve(item);
    this.scanner = undefined;
    this.check();
    await this.open(item, peer, false);
  }

  connect(id: string): Promise<void> {
    return this.perform('connect', () => this.reconnect(this.record(id), true));
  }

  disconnect(): Promise<void> {
    return this.perform('disconnect', async (): Promise<void> => {
      this.released.add(this.view.connected);
      await this.release();
    });
  }

  forget(id: string): Promise<void> {
    return this.perform('forget', async (): Promise<void> => {
      const item = this.record(id);
      if (item.kind === TAG) {
        if (id !== this.view.connected) throw new Error('card_pair');
        await (this.requireDriver() as TagDriver).unpair();
      }
      if (this.view.connected === id) await this.release();
      this.book.remove(id);
      if (AudioInputs.choice === 'card:' + id) AudioInputs.change('auto', 'select');
      this.released.delete(id);
    });
  }

  refresh(): Promise<void> {
    return this.perform('refresh', async (): Promise<void> => {
      const driver = this.requireDriver();
      await driver.refresh();
      if (this.driver === driver) this.view.info = driver.status;
    });
  }

  private async files(): Promise<RecordingChoice[]> {
    const driver = this.requireDriver();
    const id = this.view.connected;
    const list = await driver.files();
    if (driver !== this.requireDriver()) throw new Error('card_disconnected');
    const rows: RecordingChoice[] = [];
    for (const audio of list) {
      const done = !!receipt(this.ctx, transferKey(id, audio));
      rows.push({ audio: audio, done: done });
    }
    this.view.recordings = rows;
    this.view.checked = true;
    return rows;
  }

  list(): Promise<void> {
    return this.perform('list', async (): Promise<void> => {
      await this.files();
    });
  }

  private async copy(item: SavedRecorder, driver: RecorderDriver, file: CardRecording, source: string): Promise<void> {
    this.view.total = file.size;
    this.view.bytes = 0;
    this.view.name = file.name;
    this.publish();
    const transfer = new CardSync();
    this.transfer = transfer;
    const result = await transfer.start(this.ctx, item, driver, file, source, (n: number): void => {
      this.view.bytes = n;
      this.view.total = file.size;
      if (n < 0 || Date.now() - this.lastPaint >= 200) {
        this.lastPaint = Date.now();
        this.publish();
      }
    });
    this.transfer = undefined;
    if (!result.duplicate) this.view.copied++;
    consumedLive(this.ctx, item, file);
    if (!result.confirmed) throw new Error('card_unconfirmed');
    for (const entry of this.view.recordings) {
      if (entry.audio === file) entry.done = true;
    }
    item.lastSync = Date.now();
    this.book.save(item);
    this.publish();
  }

  private target(source: string): string {
    if (!source || source !== AsrRouter.current() || !AsrRouter.ready(this.ctx, source)) return '';
    // 同一“自建”选项可以指向不同服务，不把新地址视为用户已经同意的接收端。
    return source === 'custom' ? textHash(CloudAsr.endpoint) : textHash(source);
  }

  authorized(item: SavedRecorder): boolean {
    if (!item.auto || !item.autoSource || !item.autoTarget) return false;
    try { return this.target(item.autoSource) === item.autoTarget; } catch (_) { return false; }
  }

  private async download(item: SavedRecorder, source: string, picked?: CardRecording): Promise<void> {
    const target = this.target(source);
    if (!target) throw new Error('card_source');
    const driver = this.requireDriver();
    this.view.action = 'sync';
    this.publish();
    if (picked) {
      const row = this.view.recordings.find((r: RecordingChoice) => r.audio.name === picked.name &&
        r.audio.revision === picked.revision && r.audio.format === picked.format);
      if (!row) throw new Error('card_file');
      await this.copy(item, driver, row.audio, source);
      if (item.kind === TAG && this.driver === driver) await this.files();
    } else {
      const seen = new Set<string>();
      for (let round = 0; round < 250; round++) {
        const entries = await this.files();
        if (!entries.length) break;
        for (const entry of entries) {
          this.check();
          if (entry.done && item.kind !== TAG) continue;
          if (driver !== this.requireDriver()) throw new Error('card_disconnected');
          if (this.target(source) !== target) throw new Error('card_source');
          const key = transferKey(item.id, entry.audio);
          if (seen.has(key)) throw new Error('card_unconfirmed');
          seen.add(key);
          await this.copy(item, driver, entry.audio, source);
        }
        if (item.kind !== TAG) break;
      }
    }
    this.view.note = this.view.copied > 0 ? 'saved' : 'current';
  }

  sync(source: string, picked?: CardRecording): Promise<void> {
    return this.perform('sync', async (): Promise<void> => {
      const item = this.record(this.view.connected);
      await this.download(item, source, picked);
    });
  }

  automatic(id: string, source: string): void {
    if (this.view.action || this.view.readOnly) return;
    try {
      const item = this.record(id);
      const target = source ? this.target(source) : '';
      if (source && !target) {
        this.view.error = 'card_source';
        this.publish();
        return;
      }
      item.autoTarget = target;
      item.auto = !!source;
      item.autoSource = source;
      this.book.save(item);
      this.load();
      this.view.error = '';
      this.view.note = '';
    } catch (_) {
      this.view.error = 'card_store';
    }
    this.publish();
  }

  /** 仅在前台唤醒时尝试已明确授权的设备。不请求新权限，不改变默认转写来源。 */
  async foreground(): Promise<void> {
    const now = Date.now();
    if (this.view.action || this.view.readOnly || this.temporarilyPaused || (now >= this.refreshedAt && now - this.refreshedAt < 60000)) return;
    this.refreshedAt = now;
    this.load();
    if (this.targetId()) {
      if (!this.live && this.retryTimer === -1) {
        this.retryCount = 0;
        this.livePending = true;
        this.reconcile();
      }
      return;
    }
    for (const row of this.view.remembered) {
      if (this.view.action || this.released.has(row.id)) continue;
      if (this.view.connected && this.view.connected !== row.id) continue;
      const source = row.autoSource;
      if (!source || !this.authorized(row)) continue;
      await this.perform('auto', async (): Promise<void> => {
        const temporary = !this.view.connected;
        try {
          if (temporary) await this.reconnect(row, false);
          this.check();
          if (this.authorized(row)) await this.download(row, source);
        } finally {
          if (temporary) await this.release();
        }
      }, true);
      if (this.stopped) return;
    }
  }
}
