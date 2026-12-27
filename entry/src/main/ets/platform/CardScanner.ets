import { access, ble } from '@kit.ConnectivityKit';
import { allAllowed, requestPermissions } from './Permission';
import { Advertisement, Discovery, RecorderPeer, RouteLookup, SavedRecorder } from '../core/devices/Discovery';
import { bounded } from '../core/devices/Transport';

export async function ensureBluetooth(ask: boolean): Promise<boolean> {
  if (!allAllowed(['ohos.permission.ACCESS_BLUETOOTH'])) {
    if (!ask || !await requestPermissions(['ohos.permission.ACCESS_BLUETOOTH'])) throw new Error('card_permission');
  }
  if (access.getState() !== access.BluetoothState.STATE_ON) throw new Error('card_bluetooth');
  return true;
}

function advertised(scan: ble.ScanResult): Advertisement {
  return { name: scan.deviceName ?? '', handle: scan.deviceId, rssi: scan.rssi, ready: scan.connectable === true,
    services: scan.serviceUuids ?? [], vendors: scan.manufacturerDataMap ?? new Map<number, Uint8Array>() };
}

/** 扫描只在用户打开设备发现或连接已保存设备时进行。每次使用独立扫描实例。 */
export class CardScanner {
  private done?: () => void;
  private cancelled: boolean = false;

  stop(): void {
    this.cancelled = true;
    if (this.done) this.done();
  }

  async search(ms: number, found: (peer: RecorderPeer, list: RecorderPeer[]) => boolean): Promise<void> {
    const scanner = ble.createBleScanner();
    const discovery = new Discovery();
    const wait = new Promise<void>((resolve) => { this.done = resolve; });
    let timer: number = -1;
    const report = (evt: ble.ScanReport): void => {
      if (this.cancelled || !this.done) return;
      for (const scan of evt.scanResult) {
        const peer = discovery.update(advertised(scan));
        if (peer && found(peer, discovery.list())) {
          this.done();
          return;
        }
      }
    };
    try {
      scanner.on('BLEDeviceFind', report);
      await bounded(scanner.startScan([], { interval: 0, dutyMode: ble.ScanDuty.SCAN_MODE_BALANCED }), 5000);
      if (!this.cancelled) {
        timer = setTimeout(() => { if (this.done) this.done(); }, ms);
        await wait;
      }
    } finally {
      if (timer !== -1) clearTimeout(timer);
      this.done = undefined;
      try { scanner.off('BLEDeviceFind', report); } catch (_) {}
      try { await bounded(scanner.stopScan(), 2000); } catch (_) {}
    }
    if (this.cancelled) throw new Error('card_cancelled');
  }

  async resolve(saved: SavedRecorder): Promise<RecorderPeer> {
    const route = new RouteLookup(saved);
    let selected: RecorderPeer | undefined = undefined;
    await this.search(3000, (peer: RecorderPeer): boolean => {
      if (!route.match(peer)) return false;
      selected = peer;
      return true;
    });
    if (selected) return selected;
    return { name: saved.name, handle: route.fallback(), identity: saved.identity,
      kind: saved.kind, ready: true, rssi: 0 };
  }
}
