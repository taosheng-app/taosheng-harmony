import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { little } from './Transport';

function same(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

function aesKey(bytes: Uint8Array): cryptoFramework.SymKey {
  try {
    return cryptoFramework.createSymKeyGenerator('AES256').convertKeySync({ data: bytes });
  } finally { bytes.fill(0); }
}

function ctr(key: cryptoFramework.SymKey, iv: Uint8Array, input: Uint8Array): Uint8Array {
  const cipher = cryptoFramework.createCipher('AES256|CTR|NoPadding');
  const params: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: { data: iv } };
  cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, key, params);
  return cipher.doFinalSync({ data: input }).data;
}

/** 每次与用户选择的录音豆建立连接时重新协商，密钥只属于该会话。 */
export class BeanSession {
  private generator = cryptoFramework.createAsyKeyGenerator('ECC256');
  private pair?: cryptoFramework.KeyPair;
  private session?: cryptoFramework.SymKey;
  private file?: cryptoFramework.SymKey;
  private prefix: Uint8Array = new Uint8Array(12);

  start(): Uint8Array {
    this.clear();
    this.pair = this.generator.generateKeyPairSync();
    const der = this.pair.pubKey.getEncoded().data;
    if (der.length < 65 || der[der.length - 65] !== 4) throw new Error('card_auth');
    return der.slice(der.length - 65);
  }

  finish(reply: Uint8Array): void {
    if (!this.pair || reply.length < 97 || reply[0] !== 4) throw new Error('card_auth');
    const pair = this.pair;
    this.pair = undefined;
    let shared: Uint8Array | undefined = undefined;
    try {
      const der = pair.pubKey.getEncoded().data.slice();
      der.set(reply.subarray(0, 65), der.length - 65);
      const peer = this.generator.convertKeySync({ data: der }, null).pubKey;
      shared = cryptoFramework.createKeyAgreement('ECC256').generateSecretSync(pair.priKey, peer).data;
      if (!same(shared, reply.subarray(65, 97))) throw new Error('card_auth');
      const spec: cryptoFramework.HKDFSpec = { algName: 'HKDF', key: shared, salt: new Uint8Array([1, 2, 3]),
        info: new Uint8Array([1, 2, 3]), keySize: 32 };
      this.session = aesKey(cryptoFramework.createKdf('HKDF|SHA256|EXTRACT_AND_EXPAND').generateSecretSync(spec).data);
    } finally {
      if (shared) shared.fill(0);
      reply.fill(0);
      pair.priKey.clearMem();
    }
  }

  beginFile(header: Uint8Array, id: number): void {
    this.endFile();
    if (!this.session || header.length < 87 || little(header, 0, 4) !== id ||
      (header[86] !== 0 && header[86] !== 255)) throw new Error('card_file');
    const data = ctr(this.session, header.slice(70, 86), header.slice(24, 70));
    try {
      const marker = 'soundcored3200';
      if (data.length !== marker.length + 32) throw new Error('card_auth');
      for (let i = 0; i < marker.length; i++) {
        if (data[i] !== marker.charCodeAt(i)) throw new Error('card_auth');
      }
      this.file = aesKey(data.slice(marker.length));
      this.prefix.set(header.subarray(8, 20));
    } finally { data.fill(0); }
  }

  readPacket(sequence: number, data: Uint8Array): Uint8Array {
    if (!this.file || sequence < 0 || sequence > 429496729 || data.length !== 160) throw new Error('card_frame');
    const counter = new Uint8Array(16);
    counter.set(this.prefix);
    new DataView(counter.buffer).setUint32(12, sequence * 10, false);
    return ctr(this.file, counter, data);
  }

  endFile(): void {
    this.file?.clearMem();
    this.file = undefined;
    this.prefix.fill(0);
  }

  clear(): void {
    this.endFile();
    this.pair?.priKey.clearMem();
    this.pair = undefined;
    this.session?.clearMem();
    this.session = undefined;
  }
}
