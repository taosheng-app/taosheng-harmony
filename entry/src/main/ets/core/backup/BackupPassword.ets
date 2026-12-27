import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { preferences } from '@kit.ArkData';
import { AtomicFile } from '../AtomicFile';

const REF = 'backupPassRef';
const LEGACY = 'backupPassphrase';

function key(ref: string): asset.AssetMap {
  if (!/^[a-fA-F0-9-]{36}$/.test(ref)) throw new Error('backup_invalid_reference');
  const attrs: asset.AssetMap = new Map();
  attrs.set(asset.Tag.ALIAS, new Uint8Array(AtomicFile.encodeUtf8('backup.' + ref)));
  return attrs;
}

function release(ref: string): void {
  if (!ref) return;
  try {
    asset.removeSync(key(ref));
  } catch (_) {}
}

function password(ref: string): string {
  const attrs = key(ref);
  attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  const items = asset.querySync(attrs);
  const bytes: asset.Value | undefined = items.length === 1 ? items[0].get(asset.Tag.SECRET) : undefined;
  if (!(bytes instanceof Uint8Array) || !bytes.byteLength) throw new Error('backup_password_locked');
  const raw = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
  return AtomicFile.decodeUtf8(raw);
}

// An unavailable protected password must never turn encrypted backups into plaintext.
export class BackupPassword {
  private static writing: boolean = false;

  static read(p: preferences.Preferences): string {
    const ref = p.getSync(REF, '') as string;
    return ref ? password(ref) : p.getSync(LEGACY, '') as string;
  }

  static async replace(p: preferences.Preferences, value: string): Promise<boolean> {
    if (BackupPassword.writing) return false;
    BackupPassword.writing = true;
    let ref = '';
    try {
      const old = p.getSync(REF, '') as string;
      const legacy = p.getSync(LEGACY, '') as string;
      if (value) {
        ref = util.generateRandomUUID(false);
        const attrs = key(ref);
        attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
        attrs.set(asset.Tag.SECRET, new Uint8Array(AtomicFile.encodeUtf8(value)));
        asset.addSync(attrs);
        if (password(ref) !== value) throw new Error('backup_password_verification');
      }
      try {
        p.putSync(REF, ref);
        if (p.hasSync(LEGACY)) p.deleteSync(LEGACY);
        await p.flush();
      } catch (_) {
        p.putSync(REF, old);
        if (legacy) p.putSync(LEGACY, legacy);
        await p.flush();
        release(ref);
        return false;
      }
      release(old);
      return true;
    } catch (_) {
      // Keep both assets if preference rollback itself failed.
      return false;
    } finally {
      BackupPassword.writing = false;
    }
  }
}
