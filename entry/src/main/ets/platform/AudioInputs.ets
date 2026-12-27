import { audio } from '@kit.AudioKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from '../core/AtomicFile';
import { InputEntry, InputPort, InputRoute, InputPlan, defaultPlan, readPlan,
  rankInputs, chooseInput, editInput, deviceKey } from '../core/input/InputRules';

function asPort(device: audio.AudioDeviceDescriptor): InputPort {
  let kind: string = 'other';
  switch (device.deviceType) {
    case audio.DeviceType.MIC: kind = 'phone'; break;
    case audio.DeviceType.BLUETOOTH_SCO:
    case audio.DeviceType.BLUETOOTH_A2DP:
    case audio.DeviceType.NEARLINK:
    case audio.DeviceType.HEARING_AID: kind = 'bt'; break;
    case audio.DeviceType.USB_DEVICE:
    case audio.DeviceType.USB_HEADSET: kind = 'usb'; break;
    case audio.DeviceType.WIRED_HEADSET:
    case audio.DeviceType.WIRED_HEADPHONES: kind = 'wired'; break;
  }
  return { id: device.id, type: kind, address: kind === 'bt' ? device.address ?? '' : '',
    name: (device.name || '').replace(/[\u0000-\u001f]/g, '').trim().slice(0, 80) };
}

function session(): audio.AudioSessionManager {
  return audio.getAudioManager().getSessionManager();
}

/** 一份输入顺序供日间、睡眠和常驻录音共用。只报告采集器反馈的实际输入。 */
export class AudioInputs {
  private static path: string = '';
  private static plan: InputPlan = defaultPlan();
  private static routes: InputRoute[] = [];
  private static users: Set<audio.AudioCapturer> = new Set();
  private static changing?: Promise<void>;
  private static dirty: boolean = false;
  private static last: string = '';
  private static available: audio.AudioDeviceDescriptors = [];
  private static failedLoad: boolean = false;
  private static initialized: boolean = false;
  private static observed?: InputPort;
  private static changed: () => void = () => { AudioInputs.refresh(); };
  private static active: () => void = () => { AudioInputs.observe(); };
  static actual: string = '';
  static actualName: string = '';
  static unavailable: boolean = false;
  static revision: number = 0;
  static get readOnly(): boolean { return AudioInputs.failedLoad; }
  static get choice(): string { return AudioInputs.plan.choice; }

  static start(ctx: common.Context): void {
    if (AudioInputs.initialized) return;
    const root = ctx.filesDir + '/device-private';
    AudioInputs.path = root + '/audio-inputs.json';
    try {
      if (!fileIo.accessSync(root)) fileIo.mkdirSync(root, true);
      const text = AtomicFile.readText(AudioInputs.path);
      if (text || fileIo.accessSync(AudioInputs.path) || fileIo.accessSync(AudioInputs.path + '.bak')) {
        AudioInputs.plan = readPlan(text);
      }
    } catch (_) {
      AudioInputs.failedLoad = true;
    }
    AudioInputs.initialized = true;
    try {
      session().on('availableDeviceChange', audio.DeviceUsage.MEDIA_INPUT_DEVICES, AudioInputs.changed);
      session().on('currentInputDeviceChanged', AudioInputs.active);
    } catch (_) {}
    AudioInputs.refresh();
  }

  static entries(): InputEntry[] {
    return AudioInputs.plan.order.slice();
  }

  static connected(key: string): boolean {
    return AudioInputs.routes.some((r: InputRoute): boolean => r.key === key);
  }

  static async capture(device: audio.AudioCapturer): Promise<void> {
    AudioInputs.users.add(device);
    await AudioInputs.refresh();
    try {
      await device.start();
      AudioInputs.observe();
    } catch (e) {
      AudioInputs.release(device);
      throw e as Error;
    }
  }

  static release(device: audio.AudioCapturer): void {
    if (!AudioInputs.users.delete(device)) return;
    AudioInputs.observe();
    AudioInputs.route();
  }

  private static observe(): void {
    let source: InputPort | undefined = undefined;
    AudioInputs.users.forEach((device: audio.AudioCapturer): void => {
      try {
        const actual = device.getCurrentAudioCapturerChangeInfo().deviceDescriptors;
        if (actual.length) source = asPort(actual[0]);
      } catch (_) {}
    });
    AudioInputs.observed = source;
    AudioInputs.publish();
  }

  private static card: string = '';
  private static cardName: string = '';

  static external(key: string, name: string): void {
    if (AudioInputs.card === key && (!key || AudioInputs.cardName === name)) return;
    AudioInputs.card = key;
    AudioInputs.cardName = key ? name : '';
    AudioInputs.publish();
  }

  private static publish(): void {
    const source = AudioInputs.observed;
    const known = AudioInputs.routes.find((r: InputRoute): boolean =>
      r.port.type === source?.type && r.port.id === source?.id);
    const identified = source && source.type === 'bt' ? deviceKey(source) : '';
    AudioInputs.actual = AudioInputs.card || identified || known?.key || source?.type || '';
    AudioInputs.actualName = AudioInputs.card ? AudioInputs.cardName : (source?.name ?? '');
    AppStorage.setOrCreate('inputRevision', ++AudioInputs.revision);
  }

  private static scan(): boolean {
    try {
      const inputs = session().getAvailableDevices(audio.DeviceUsage.MEDIA_INPUT_DEVICES);
      const ports: InputPort[] = [];
      for (const input of inputs) {
        if (input.deviceType !== audio.DeviceType.INVALID) ports.push(asPort(input));
      }
      const before = JSON.stringify(AudioInputs.plan);
      const next = readPlan(before);
      AudioInputs.routes = rankInputs(next, ports, AudioInputs.routes, (): string => util.generateRandomUUID());
      AudioInputs.available = inputs;
      if (before !== JSON.stringify(next) && !AudioInputs.failedLoad) AudioInputs.save(next);
      AudioInputs.unavailable = false;
      return true;
    } catch (_) {
      AudioInputs.unavailable = true;
      return false;
    }
  }

  private static save(plan: InputPlan): boolean {
    if (AudioInputs.failedLoad) return false;
    try {
      const data = JSON.stringify(plan);
      readPlan(data);
      AtomicFile.writeText(AudioInputs.path, data);
      AudioInputs.plan = plan;
      return true;
    } catch (_) {
      AudioInputs.failedLoad = true;
      return false;
    }
  }

  static change(key: string, action: string): boolean {
    if (!AudioInputs.scan() || AudioInputs.failedLoad) return false;
    AudioInputs.observe();
    const next = readPlan(JSON.stringify(AudioInputs.plan));
    if (action === 'select') next.choice = key;
    else if (!editInput(next, key, action, AudioInputs.routes, AudioInputs.actual)) return false;
    if (!AudioInputs.save(next)) return false;
    AudioInputs.publish();
    AudioInputs.route();
    return true;
  }

  static refresh(): Promise<void> {
    if (!AudioInputs.initialized) return Promise.resolve();
    AudioInputs.scan();
    AudioInputs.observe();
    return AudioInputs.route();
  }

  /** 设备变动和用户连点时合并到最新选择，防止慢回调反向覆盖。 */
  private static route(): Promise<void> {
    AudioInputs.dirty = true;
    if (AudioInputs.changing) return AudioInputs.changing;
    const work = Promise.resolve().then(async (): Promise<void> => {
      try {
        while (AudioInputs.dirty) {
          AudioInputs.dirty = false;
          const chosen = AudioInputs.users.size ? chooseInput(AudioInputs.plan, AudioInputs.routes) : undefined;
          const target = AudioInputs.available.find((d: audio.AudioDeviceDescriptor): boolean => d.id === chosen?.port.id);
          const signature = target && chosen ? chosen.key + '/' + target.id : '';
          if (signature === AudioInputs.last) continue;
          try {
            if (target) await session().selectMediaInputDevice(target);
            else await session().clearSelectedMediaInputDevice();
            AudioInputs.last = signature;
          } catch (_) {
            AudioInputs.unavailable = true;
            AudioInputs.last = '';
            try { await session().clearSelectedMediaInputDevice(); } catch (_) {}
          }
          AudioInputs.observe();
        }
      } finally {
        AudioInputs.changing = undefined;
      }
    });
    AudioInputs.changing = work;
    return work;
  }
}
