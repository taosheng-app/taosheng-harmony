import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { base64, utf8 } from '../official/OfficialCrypto';

function random(size: number): Uint8Array {
  return cryptoFramework.createRandom().generateRandomSync(size).data;
}

function word(): number {
  const bytes = random(4);
  return new DataView(bytes.buffer, bytes.byteOffset, 4).getUint32(0);
}

export function pairingCode(): string {
  const span = 900000;
  const limit = Math.floor(4294967296 / span) * span;
  let n = word();
  while (n >= limit) n = word();
  return String(100000 + n % span);
}

export function weChatNonce(): string { return base64(utf8(String(word()))); }

function hex(bytes: Uint8Array): string {
  let result = '';
  for (const v of bytes) result += v.toString(16).padStart(2, '0');
  return result;
}

export interface EncodedFile {
  content: ArrayBuffer;
  checksum: string;
  key: string;
  filekey: string;
}

/** 只用于微信附件格式。每份文件随机生成独立密钥，摘要用于接口要求的原始文件校验。 */
export async function encodeFile(data: Uint8Array, check: () => void): Promise<EncodedFile> {
  if (data.length < 1 || data.length > 8 * 1024 * 1024) throw new Error('attachment_size');
  check();
  const raw = random(16);
  const secret = cryptoFramework.createSymKeyGenerator('AES128').convertKeySync({ data: raw });
  try {
    const digest = cryptoFramework.createMd('MD5');
    const cipher = cryptoFramework.createCipher('AES128|ECB|PKCS7');
    cipher.initSync(cryptoFramework.CryptoMode.ENCRYPT_MODE, secret, null);
    const result = new Uint8Array(data.length + 16 - data.length % 16);
    let offset = 0;
    for (let i = 0; i < data.length; i += 65536) {
      check();
      const part = data.subarray(i, Math.min(data.length, i + 65536));
      const blob: cryptoFramework.DataBlob = { data: part };
      digest.updateSync(blob);
      const encoded = i + part.length === data.length ? cipher.doFinalSync(blob) : cipher.updateSync(blob);
      if (encoded && encoded.data) {
        result.set(encoded.data, offset);
        offset += encoded.data.length;
      }
      if (i % 524288 === 0) await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 1); });
    }
    check();
    if (offset !== result.length) throw new Error('attachment_size');
    return { content: result.buffer as ArrayBuffer, checksum: hex(digest.digestSync().data),
      key: hex(raw), filekey: hex(random(16)) };
  } finally {
    raw.fill(0);
    secret.clearMem();
  }
}
