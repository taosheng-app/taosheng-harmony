/**
 * 备份包口令加密 —— 对齐原版 backup/BackupEncryption.kt。
 *
 * 口径（照原版，不自创）：
 * 1. 魔数头：`RESOUND-ENC-1\n`（ASCII）+ 16 字节随机盐 + 12 字节随机 nonce；头部整体作为 AAD。
 * 2. KDF：PBKDF2WithHmacSHA256，210,000 迭代，派生 256bit（32 字节）密钥；盐取头部 16B。
 * 3. 对称：AES/GCM/NoPadding，128bit tag；nonce 取头部 12B。密文末尾 16B 为 GCM tag。
 * 4. 上限 2GB；口令错误 / 篡改导致 AEAD 校验失败 → 抛「口令不对」。
 * 5. 明文包：无魔数头，isEncrypted=false，走原有明文 zip 链路，保持兼容。
 *
 * 日分卷、状态分卷和鸿蒙整包复用同一封装。只迁移用户选择的数据，不复制设备绑定密钥。
 */
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';

export const BACKUP_PASS_ERR: string = '口令不对';
const PASS_EMPTY: string = '这份备份加了密，请输入口令';
const TOO_BIG: string = '备份文件过大';
const BAD_FORMAT: string = '加密备份格式不支持或已损坏';

const ITERATIONS: number = 210_000;
const KEY_SIZE: number = 32;
const SALT_LEN: number = 16;
const NONCE_LEN: number = 12;
const TAG_LEN: number = 16;
const MAX_BYTES: number = 2 * 1024 * 1024 * 1024;

function magicBytes(): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto('RESOUND-ENC-1\n');
}

function concat(parts: Uint8Array[]): Uint8Array {
  let total: number = 0;
  for (let i = 0; i < parts.length; i++) {
    total += parts[i].length;
  }
  const out: Uint8Array = new Uint8Array(total);
  let off: number = 0;
  for (let i = 0; i < parts.length; i++) {
    out.set(parts[i], off);
    off += parts[i].length;
  }
  return out;
}

function readChunk(fd: number, offset: number, length: number): Uint8Array {
  const data = new Uint8Array(length);
  let at = 0;
  while (at < length) {
    const buf = at > 0 ? new ArrayBuffer(length - at) : data.buffer as ArrayBuffer;
    const n = fileIo.readSync(fd, buf, { offset: offset + at, length: length - at });
    if (n <= 0) throw new Error(BAD_FORMAT);
    if (at) data.set(new Uint8Array(buf, 0, n), at);
    at += n;
  }
  return data;
}

function writeChunk(fd: number, data: Uint8Array): void {
  if (!data || !data.byteLength) return;
  const buf = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
  if (fileIo.writeSync(fd, buf) !== data.byteLength) throw new Error('Short backup write');
}

function deriveKey(passphrase: string, salt: Uint8Array): cryptoFramework.SymKey {
  const kdf: cryptoFramework.Kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
  const spec: cryptoFramework.PBKDF2Spec = {
    algName: 'PBKDF2',
    password: passphrase,
    salt: salt,
    iterations: ITERATIONS,
    keySize: KEY_SIZE,
  };
  const secret: cryptoFramework.DataBlob = kdf.generateSecretSync(spec);
  const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
  return gen.convertKeySync({ data: secret.data });
}

function newHeader(): Uint8Array {
  const random = cryptoFramework.createRandom();
  return concat([magicBytes(), random.generateRandomSync(SALT_LEN).data, random.generateRandomSync(NONCE_LEN).data]);
}

function processFile(src: string, dst: string, pass: string, encrypt: boolean): void {
  if (!pass.length || src === dst) throw new Error(BAD_FORMAT);
  const size = fileIo.statSync(src).size;
  const magic = magicBytes();
  const headerSize = magic.length + SALT_LEN + NONCE_LEN;
  const overhead = headerSize + TAG_LEN;
  if (size + (encrypt ? overhead : 0) > MAX_BYTES) throw new Error(TOO_BIG);
  if (size <= (encrypt ? 0 : overhead)) throw new Error(BAD_FORMAT);
  const input = fileIo.openSync(src, fileIo.OpenMode.READ_ONLY);
  // 只在应用私有目录写临时文件。doFinalSync 完成且校验成功后才发布完整 ZIP。
  const temp = dst + '.part';
  try {
    const header = encrypt ? newHeader() : readChunk(input.fd, 0, headerSize);
    for (let i = 0; i < magic.length; i++) {
      if (header[i] !== magic[i]) throw new Error(BAD_FORMAT);
    }
    const tag = encrypt ? new Uint8Array(TAG_LEN) : readChunk(input.fd, size - TAG_LEN, TAG_LEN);
    const key = deriveKey(pass, header.slice(magic.length, magic.length + SALT_LEN));
    const spec: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec', iv: { data: header.slice(headerSize - NONCE_LEN) },
      aad: { data: header }, authTag: { data: tag }
    };
    const cipher = cryptoFramework.createCipher('AES256|GCM');
    const mode = encrypt ? cryptoFramework.CryptoMode.ENCRYPT_MODE : cryptoFramework.CryptoMode.DECRYPT_MODE;
    cipher.initSync(mode, key, spec);
    const output = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      if (encrypt) writeChunk(output.fd, header);
      const end = encrypt ? size : size - TAG_LEN;
      let at = encrypt ? 0 : headerSize;
      while (at < end) {
        const bytes = readChunk(input.fd, at, Math.min(64 * 1024, end - at));
        const part = cipher.updateSync({ data: bytes });
        if (part) writeChunk(output.fd, part.data);
        at += bytes.length;
      }
      const finalBlock = cipher.doFinalSync(null);
      if (finalBlock) writeChunk(output.fd, finalBlock.data);
      fileIo.fsyncSync(output.fd);
    } finally {
      fileIo.closeSync(output);
    }
    if (fileIo.statSync(temp).size !== size + (encrypt ? overhead : -overhead)) {
      throw new Error(BAD_FORMAT);
    }
    fileIo.renameSync(temp, dst);
  } finally {
    fileIo.closeSync(input);
    if (fileIo.accessSync(temp)) fileIo.unlinkSync(temp);
  }
}

/** 判定一个包是不是加密包（读前魔数字节）。 */
export class BackupCrypto {
  static isEncrypted(path: string): boolean {
    try {
      if (!fileIo.accessSync(path)) {
        return false;
      }
      const magic: Uint8Array = magicBytes();
      const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const buf: ArrayBuffer = new ArrayBuffer(magic.length);
      let n = 0;
      try {
        n = fileIo.readSync(f.fd, buf);
      } finally {
        fileIo.closeSync(f);
      }
      if (n !== magic.length) {
        return false;
      }
      const head: Uint8Array = new Uint8Array(buf);
      for (let i = 0; i < magic.length; i++) {
        if (head[i] !== magic[i]) {
          return false;
        }
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 加密：src 明文 zip → dst 加密包。 */
  static encryptFile(src: string, dst: string, passphrase: string): void {
    processFile(src, dst, passphrase, true);
  }

  /** 用指定口令解密：src 加密包 → dst 明文 zip；口令错误抛「口令不对」。 */
  static decryptFile(src: string, dst: string, passphrase: string): void {
    processFile(src, dst, passphrase, false);
  }

  /**
   * 候选口令逐个试（存储口令 + 本次输入，去空去重）；全失败抛「口令不对」。
   * 与原版 decrypt(stored, supplied) 同口径。
   */
  static decryptAny(src: string, dst: string, stored: string, supplied: string): void {
    const candidates: string[] = [];
    const push = (v: string): void => {
      const t: string = v === undefined || v === null ? '' : `${v}`.trim();
      if (t !== '' && candidates.indexOf(t) < 0) {
        candidates.push(t);
      }
    };
    push(supplied);
    push(stored);
    if (candidates.length === 0) {
      throw new Error(PASS_EMPTY);
    }
    let lastErr: string = BACKUP_PASS_ERR;
    for (let i = 0; i < candidates.length; i++) {
      try {
        BackupCrypto.decryptFile(src, dst, candidates[i]);
        return;
      } catch (e) {
        const err = e as BusinessError;
        lastErr = `${err.code}:${err.message}`;
        // 口令不对 / AEAD 失败继续试下一个；格式损坏之类直接抛出
        if (`${err.message}`.indexOf(BAD_FORMAT) >= 0 || `${err.message}`.indexOf(TOO_BIG) >= 0) {
          throw new Error(lastErr);
        }
      }
    }
    throw new Error(BACKUP_PASS_ERR);
  }
}
