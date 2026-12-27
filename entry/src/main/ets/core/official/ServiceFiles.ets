import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { fileIo, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AtomicFile } from '../AtomicFile';
import { groupedCode, recoveryCode } from './AccountRecovery';
import { unbase64 } from './OfficialCrypto';
import { ServiceFailure } from './OfficialWire';

export class PrivateSurface {
  private active?: window.Window;
  private owned: boolean = false;
  private serial: Promise<void> = Promise.resolve();

  open(ctx: common.UIAbilityContext): Promise<void> {
    const task = this.serial.then(async (): Promise<void> => {
      if (this.active) return;
      const win = await window.getLastWindow(ctx);
      const own = !win.getWindowProperties().isPrivacyMode;
      if (own) await win.setWindowPrivacyMode(true);
      this.owned = own;
      this.active = win;
    });
    this.serial = task.catch(() => {});
    return task.catch(() => { throw new ServiceFailure('PRIVACY_FAILED'); });
  }

  close(): void {
    this.serial = this.serial.then(async (): Promise<void> => {
      if (this.active && this.owned) await this.active.setWindowPrivacyMode(false);
      this.active = undefined;
      this.owned = false;
    }).catch(() => {});
  }
}

async function write(uri: string, data: ArrayBuffer): Promise<void> {
  const f = await fileIo.open(uri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    let offset: number = 0;
    while (offset < data.byteLength) {
      const n = await fileIo.write(f.fd, data.slice(offset));
      if (n <= 0) throw new ServiceFailure('FILE_FAILED');
      offset += n;
    }
    await fileIo.fsync(f.fd);
  } finally {
    await fileIo.close(f);
  }
}

export async function importCode(ctx: common.UIAbilityContext): Promise<string> {
  const opt = new picker.DocumentSelectOptions();
  opt.maxSelectNumber = 1;
  opt.fileSuffixFilters = [UiLanguage.text($r('app.string.ui_of_file')) + '|.txt'];
  const names = await new picker.DocumentViewPicker(ctx).select(opt);
  if (!names.length) return '';
  const file = await fileIo.open(names[0], fileIo.OpenMode.READ_ONLY);
  try {
    const length = (await fileIo.stat(file.fd)).size;
    if (length < 20 || length > 32768) throw new ServiceFailure('RECOVERY_INVALID');
    const data = new ArrayBuffer(length);
    if (await fileIo.read(file.fd, data) !== length) throw new ServiceFailure('FILE_FAILED');
    const code = recoveryCode(AtomicFile.decodeUtf8(data));
    new Uint8Array(data).fill(0);
    if (!code) throw new ServiceFailure('RECOVERY_INVALID');
    return groupedCode(code);
  } finally {
    await fileIo.close(file);
  }
}

export async function exportCode(ctx: common.UIAbilityContext, code: string): Promise<boolean> {
  const safe = groupedCode(code);
  if (!safe) throw new ServiceFailure('RECOVERY_INVALID');
  const opt = new picker.DocumentSaveOptions();
  const name = UiLanguage.text($r('app.string.ui_of_file'));
  opt.newFileNames = [name + '.txt'];
  const output = await new picker.DocumentViewPicker(ctx).save(opt);
  if (!output.length) return false;
  const bytes = AtomicFile.encodeUtf8(name + '\n' + safe + '\n\n' + UiLanguage.text($r('app.string.ui_of_rec_desc')) + '\n');
  try {
    await write(output[0], bytes);
  } finally {
    new Uint8Array(bytes).fill(0);
  }
  return true;
}

/** 仅在系统保存控件临时授权后调用，只写这张小程序码。 */
export async function saveMiniCode(ctx: common.UIAbilityContext, uri: string): Promise<void> {
  if (!/^data:image\/(?:jpeg|png);base64,/.test(uri)) throw new ServiceFailure('INVALID_REPLY');
  const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
  const dest = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, uri.startsWith('data:image/png') ? 'png' : 'jpg');
  const data = unbase64(uri.substring(uri.indexOf(',') + 1));
  await write(dest, data.slice().buffer as ArrayBuffer);
}
