import { common } from '@kit.AbilityKit';
import { DeviceFiles } from '../official/DeviceFiles';

/** A picker grant is device-local and must never be restored onto another phone. */
export class BackupLocation {
  static current(ctx: common.Context): string {
    const text = new DeviceFiles(ctx).read('backup-folder');
    if (!text) return '';
    const uri = JSON.parse(text) as string;
    if (typeof uri !== 'string' || (uri !== '' && (!uri.startsWith('file://') || /[\x00-\x1f]/.test(uri)))) {
      throw new Error('folder');
    }
    return uri;
  }

  static save(ctx: common.Context, uri: string): void {
    if (uri && (!uri.startsWith('file://') || /[\x00-\x1f]/.test(uri))) throw new Error('folder');
    new DeviceFiles(ctx).write('backup-folder', JSON.stringify(uri));
  }
}
