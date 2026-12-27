import { ble, constant } from '@kit.ConnectivityKit';
import { BEAN, BEAN_SERVICE, SONI, SONI_SERVICE, TAG, TAG_SERVICE, RecorderPeer } from '../core/devices/Discovery';
import { bounded, Mailbox, RecorderTransport } from '../core/devices/Transport';

/** 一条已知录音设备服务的 GATT 通道。连接、订阅、写入和释放都由同一会话拥有。 */
export class RecorderGatt implements RecorderTransport {
  private client: ble.GattClientDevice;
  private service: string;
  private chars: Map<string, ble.BLECharacteristic> = new Map();
  private listeners: Map<string, (packet: Uint8Array) => void> = new Map();
  private opened = new Mailbox<boolean>(2);
  private sizes = new Mailbox<number>(2);
  private closed: boolean = false;
  private onEnded: (() => void)[] = [];
  private writes: Promise<void> = Promise.resolve();
  private backlog: number = 0;
  limit: number = 20;
  connected: boolean = false;

  constructor(peer: RecorderPeer) {
    if (!peer.ready) throw new Error('card_disconnected');
    if (peer.kind !== BEAN && peer.kind !== SONI && peer.kind !== TAG) throw new Error('card_type');
    this.service = peer.kind === BEAN ? BEAN_SERVICE : peer.kind === SONI ? SONI_SERVICE : TAG_SERVICE;
    this.client = ble.createGattClientDevice(peer.handle);
  }

  private state: (evt: ble.BLEConnectionChangeState) => void = (evt: ble.BLEConnectionChangeState) => {
    if (this.closed) return;
    if (evt.state === constant.ProfileConnectionState.STATE_CONNECTED) {
      this.connected = true;
      this.opened.push(true);
    } else if (evt.state === constant.ProfileConnectionState.STATE_DISCONNECTED) this.close();
  };

  private mtu: (value: number) => void = (value: number) => {
    if (value >= 23 && value <= 517) {
      this.limit = Math.min(512, value - 3);
      this.sizes.push(value);
    }
  };

  private received: (evt: ble.BLECharacteristic) => void = (evt: ble.BLECharacteristic) => {
    if (!this.connected || evt.serviceUuid.toLowerCase() !== this.service) return;
    const receive = this.listeners.get(evt.characteristicUuid.toLowerCase());
    if (!receive) return;
    try { receive(new Uint8Array(evt.characteristicValue.slice(0))); } catch (_) { this.close(); }
  };

  onClose(handler: () => void): void {
    if (this.closed) handler();
    else this.onEnded.push(handler);
  }

  async open(): Promise<void> {
    if (this.closed || this.connected) throw new Error('card_disconnected');
    try {
      this.client.on('BLEConnectionStateChange', this.state);
      this.client.on('BLECharacteristicChange', this.received);
      this.client.on('BLEMtuChange', this.mtu);
      this.client.connect();
      await this.opened.receive(12000);
      try {
        this.client.setBLEMtuSize(517);
        await this.sizes.receive(2000);
      } catch (_) {}
      this.ensure();
      const services = await bounded(this.client.getServices(), 10000);
      this.ensure();
      const found = services.find((s: ble.GattService): boolean => s.serviceUuid.toLowerCase() === this.service);
      if (!found) throw new Error('card_type');
      for (const c of found.characteristics) this.chars.set(c.characteristicUuid.toLowerCase(), c);
    } catch (e) {
      this.close();
      throw e as Error;
    }
  }

  private ensure(): void {
    if (this.closed || !this.connected) throw new Error('card_disconnected');
  }

  async notify(uuid: string, receive: (packet: Uint8Array) => void): Promise<void> {
    this.ensure();
    const c = this.chars.get(uuid);
    if (!c) throw new Error('card_type');
    this.listeners.set(uuid, receive);
    try {
      if (c.properties?.indicate && !c.properties.notify) {
        await bounded(this.client.setCharacteristicChangeIndication(c, true), 6500);
      } else await bounded(this.client.setCharacteristicChangeNotification(c, true), 6500);
      this.ensure();
    } catch (e) {
      this.listeners.delete(uuid);
      throw e as Error;
    }
  }

  async write(uuid: string, bytes: Uint8Array, response: boolean): Promise<void> {
    this.ensure();
    const c = this.chars.get(uuid);
    if (!c) throw new Error('card_type');
    if (bytes.length > this.limit) throw new Error('card_mtu');
    if (this.backlog >= 512) {
      this.close();
      throw new Error('card_overflow');
    }
    const value = bytes.slice().buffer as ArrayBuffer;
    this.backlog++;
    const run = this.writes.then(async (): Promise<void> => {
      this.ensure();
      const mode = response ? ble.GattWriteType.WRITE : ble.GattWriteType.WRITE_NO_RESPONSE;
      c.characteristicValue = value;
      await bounded(this.client.writeCharacteristicValue(c, mode), 6000);
    });
    this.writes = run.catch(() => { this.close(); });
    try {
      await run;
    } finally {
      this.backlog--;
    }
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.connected = false;
    this.opened.close();
    this.sizes.close();
    this.listeners.clear();
    this.chars.clear();
    try { this.client.off('BLEConnectionStateChange', this.state); } catch (_) {}
    try { this.client.off('BLECharacteristicChange', this.received); } catch (_) {}
    try { this.client.off('BLEMtuChange', this.mtu); } catch (_) {}
    try { this.client.disconnect(); } catch (_) {}
    try { this.client.close(); } catch (_) {}
    for (const fn of this.onEnded) {
      try { fn(); } catch (_) {}
    }
    this.onEnded = [];
  }
}
