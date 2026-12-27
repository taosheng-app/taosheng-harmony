import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

// Matches Android ImportFingerprint.audioFingerprint(FileChannel). A native
// full-file digest is still authoritative when both copies have one.
export function audioFingerprint(path: string): string {
  const size = fileIo.statSync(path).size;
  if (!Number.isSafeInteger(size) || size <= 0) throw new Error('import_unreadable');
  const length = Math.min(65536, size);
  const digest = cryptoFramework.createMd('SHA256');
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    for (const start of [0, size - length]) {
      let pos = 0;
      while (pos < length) {
        const buf = new ArrayBuffer(length - pos);
        const n = fileIo.readSync(file.fd, buf, { offset: start + pos, length: buf.byteLength });
        if (n <= 0) throw new Error('import_unreadable');
        digest.updateSync({ data: new Uint8Array(buf, 0, n) });
        pos += n;
      }
    }
    if (fileIo.statSync(path).size !== size) throw new Error('import_unreadable');
    const hash = digest.digestSync().data;
    let result = size + ':';
    for (const b of hash) result += b.toString(16).padStart(2, '0');
    return result;
  } finally {
    fileIo.closeSync(file);
  }
}
