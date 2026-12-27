import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { utf8 } from '../official/OfficialCrypto';

export interface LinkKeys {
  encryption: string;
  authentication: string;
}

export interface SealedDocument {
  id: string;
  bytes: Uint8Array;
}

function hex(bytes: Uint8Array): string {
  let result = '';
  for (const v of bytes) result += v.toString(16).padStart(2, '0');
  return result;
}

function random(size: number): Uint8Array {
  return cryptoFramework.createRandom().generateRandomSync(size).data;
}

export function linkId(): string {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  let id = '';
  let count = 0;
  let pending = 0;
  const bytes = random(16);
  for (const value of bytes) {
    pending = (pending << 8) | value;
    count += 8;
    while (count >= 5) {
      count -= 5;
      id += alphabet.charAt((pending >>> count) & 31);
    }
  }
  return id + alphabet.charAt((pending << (5 - count)) & 31);
}

export function makeCode(): string { return hex(random(16)); }
export function linkKeys(): LinkKeys { return { encryption: hex(random(32)), authentication: hex(random(32)) }; }

export function keyMaterial(pair: LinkKeys): boolean {
  return !!pair && typeof pair.encryption === 'string' && typeof pair.authentication === 'string' &&
    /^[0-9a-f]{64}$/.test(pair.encryption) && /^[0-9a-f]{64}$/.test(pair.authentication);
}

function key(data: string, kind: string): cryptoFramework.SymKey {
  if (!/^[0-9a-f]{64}$/.test(data)) throw new Error('link_key');
  const raw = new Uint8Array(32);
  for (let i = 0; i < raw.length; i++) raw[i] = parseInt(data.substring(2 * i, 2 * i + 2), 16);
  try {
    return cryptoFramework.createSymKeyGenerator(kind).convertKeySync({ data: raw });
  } finally {
    raw.fill(0);
  }
}

function sign(secret: cryptoFramework.SymKey, first: Uint8Array, last?: Uint8Array): Uint8Array {
  const hmac = cryptoFramework.createMac('SHA256');
  hmac.initSync(secret);
  hmac.updateSync({ data: first });
  if (last) hmac.updateSync({ data: last });
  return hmac.doFinalSync().data;
}

/** Android LinkKeys wire format. Only the authenticated ciphertext leaves the phone. */
function seal(keys: LinkKeys, secret: cryptoFramework.SymKey, iv: Uint8Array, plain: Uint8Array): Uint8Array {
  const encryption = key(keys.encryption, 'AES256');
  try {
    const cipher = cryptoFramework.createCipher('AES256|CBC|PKCS7');
    const params: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: { data: iv } };
    cipher.initSync(cryptoFramework.CryptoMode.ENCRYPT_MODE, encryption, params);
    const size = plain.length + (16 - plain.length % 16);
    const result = new Uint8Array(16 + size + 32);
    result.set(iv, 0);
    let offset = 16;
    const hmac = cryptoFramework.createMac('SHA256');
    hmac.initSync(secret);
    hmac.updateSync({ data: iv });
    for (let i = 0; i < plain.length; i += 65536) {
      const part = plain.subarray(i, Math.min(plain.length, i + 65536));
      const final = i + part.length === plain.length;
      const data: cryptoFramework.DataBlob = { data: part };
      const block = final ? cipher.doFinalSync(data) : cipher.updateSync(data);
      if (!block || !block.data || !block.data.length) throw new Error('link_cipher');
      result.set(block.data, offset);
      offset += block.data.length;
      hmac.updateSync(block);
    }
    if (offset !== 16 + size) throw new Error('link_cipher');
    result.set(hmac.doFinalSync().data, offset);
    return result;
  } finally {
    encryption.clearMem();
  }
}

/** The version identifies the exact ZIP. A range retry uses exactly the same bytes as the first response. */
export function sealDocument(keys: LinkKeys, kind: string, from: string, archive: Uint8Array): SealedDocument {
  const secret = key(keys.authentication, 'HMAC');
  try {
    const sha = cryptoFramework.createMd('SHA256');
    for (let at = 0; at < archive.length; at += 65536) {
      sha.updateSync({ data: archive.subarray(at, Math.min(archive.length, at + 65536)) });
    }
    const id = hex(sign(secret, utf8('pack' + kind + from), sha.digestSync().data).slice(0, 16));
    const iv = sign(secret, utf8('iv' + id)).slice(0, 16);
    return { id: id, bytes: seal(keys, secret, iv, archive) };
  } finally {
    archive.fill(0);
    secret.clearMem();
  }
}

export function sealIndex(keys: LinkKeys, json: string): Uint8Array {
  const secret = key(keys.authentication, 'HMAC');
  const plain = utf8(json);
  try { return seal(keys, secret, random(16), plain); }
  finally {
    secret.clearMem();
    plain.fill(0);
  }
}
