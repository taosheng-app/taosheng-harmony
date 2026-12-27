import { taskpool } from '@kit.ArkTS';
import { BackupCrypto } from '../BackupCrypto';

// One fresh salt and nonce per volume, including the state archive.
// Keep the password derivation and GCM operation off the UI thread.
@Concurrent
function processVolume(encrypt: boolean, src: string, dst: string, stored: string, supplied: string): boolean {
  if (encrypt) BackupCrypto.encryptFile(src, dst, supplied);
  else BackupCrypto.decryptAny(src, dst, stored, supplied);
  return true;
}

export async function cryptVolume(encrypt: boolean, src: string, dst: string,
  stored: string, supplied: string): Promise<void> {
  const task = new taskpool.Task(processVolume, encrypt, src, dst, stored, supplied);
  const result = await taskpool.execute(task);
  if (result !== true) throw new Error('Backup encryption failed');
}
