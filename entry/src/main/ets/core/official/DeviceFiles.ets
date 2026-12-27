import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from '../AtomicFile';
import { ServiceFailure } from './OfficialWire';

/** 本机状态专用。备份收集、恢复与系统迁移同时排除该目录。 */
export class DeviceFiles {
  private readonly root: string;

  constructor(ctx: common.Context) {
    this.root = ctx.filesDir + '/device-private';
  }

  private file(name: string): string {
    if (!/^[a-z][a-z0-9-]{0,59}$/.test(name)) throw new ServiceFailure('INVALID_NAME');
    return this.root + '/' + name + '.json';
  }

  read(name: string): string {
    const path = this.file(name);
    const raw = AtomicFile.readText(path);
    if (raw === '' && (fileIo.accessSync(path) || fileIo.accessSync(path + '.bak'))) {
      throw new ServiceFailure('LOCAL_STATE_INVALID');
    }
    return raw;
  }

  removeDeliveryState(id: string): void {
    if (!/^[0-9a-f-]{36}$/.test(id) || !fileIo.accessSync(this.root)) return;
    const names = new RegExp('^(?:history-' + id + '|sync-' + id + '(?:-[0-9]{6,8})?|push-' + id +
      '-[0-9]{8})[.]json(?:[.](?:bak|tmp))?$');
    for (const file of fileIo.listFileSync(this.root)) {
      if (names.test(file)) fileIo.unlinkSync(this.root + '/' + file);
    }
  }

  write(name: string, value: string): void {
    const path = this.file(name);
    if (value.length === 0) throw new ServiceFailure('LOCAL_STATE_INVALID');
    if (!fileIo.accessSync(this.root)) fileIo.mkdirSync(this.root, true);
    AtomicFile.writeText(path, value);
  }
}
