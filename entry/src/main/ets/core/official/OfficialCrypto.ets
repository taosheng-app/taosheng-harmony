import { common } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { util } from '@kit.ArkTS';
import { ServiceFailure } from './OfficialWire';

const KEY_ALIAS: string = 'taosheng.device.sign.v1';

export function utf8(text: string): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(text);
}

export function asText(data: Uint8Array): string {
  return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(data);
}

export function base64(data: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(data);
}

export function unbase64(text: string): Uint8Array {
  return new util.Base64Helper().decodeSync(text);
}

export function uniqueNonce(): string {
  const data = cryptoFramework.createRandom().generateRandomSync(16).data;
  return new util.Base64Helper().encodeToStringSync(data, util.Type.BASIC_URL_SAFE).replace(/=+$/, '');
}

export function hexDigest(data: Uint8Array): string {
  const hash = cryptoFramework.createMd('SHA256');
  if (data.length > 0) hash.updateSync({ data: data });
  const digest = hash.digestSync().data;
  let hex = '';
  for (let i: number = 0; i < digest.length; i++) hex += digest[i].toString(16).padStart(2, '0');
  return hex;
}

/** 验签公钥与 Android 随包资源相同。校验原始字节后再解码和解析。 */
export async function verifyServiceFile(ctx: common.Context, file: Uint8Array, signature: Uint8Array): Promise<boolean> {
  const text = asText(await ctx.resourceManager.getRawFileContent('device-cards-public-key.hex')).trim();
  if (!/^[0-9a-fA-F]{182}$/.test(text) || signature.length < 8 || signature.length > 72) return false;
  const bytes = new Uint8Array(text.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = Number.parseInt(text.substring(i * 2, i * 2 + 2), 16);
  }
  const pair = await cryptoFramework.createAsyKeyGenerator('ECC256').convertKey({ data: bytes }, null);
  const verify = cryptoFramework.createVerify('ECC256|SHA256');
  await verify.init(pair.pubKey);
  return verify.verify({ data: file }, { data: signature });
}

function signingOptions(generate: boolean): huks.HuksOptions {
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN },
    { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 }
  ];
  if (generate) {
    props.push({ tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 });
  }
  return { properties: props };
}

/** 私钥只通过 HUKS 的签名会话使用，不写入应用文件。 */
export class DeviceSigner {
  static async exists(slot: string = ''): Promise<boolean> {
    return huks.hasKeyItem(KEY_ALIAS + slot, { properties: [] });
  }

  static async generate(slot: string = ''): Promise<void> {
    if (await DeviceSigner.exists(slot)) throw new ServiceFailure('KEY_ALREADY_EXISTS');
    await huks.generateKeyItem(KEY_ALIAS + slot, signingOptions(true));
  }

  static async publicKey(slot: string = ''): Promise<string> {
    const result = await huks.exportKeyItem(KEY_ALIAS + slot, { properties: [] });
    if (!result.outData || result.outData.length !== 91) throw new ServiceFailure('KEY_UNAVAILABLE');
    return base64(result.outData);
  }

  static async sign(message: string, slot: string = ''): Promise<string> {
    const options = signingOptions(false);
    const session = await huks.initSession(KEY_ALIAS + slot, options);
    try {
      options.inData = utf8(message);
      const result = await huks.finishSession(session.handle, options);
      if (!result.outData || result.outData.length < 8 || result.outData.length > 72) {
        throw new ServiceFailure('KEY_UNAVAILABLE');
      }
      return base64(result.outData);
    } catch (_) {
      try {
        await huks.abortSession(session.handle, { properties: [] });
      } catch (_) {}
      throw new ServiceFailure('KEY_UNAVAILABLE');
    }
  }
}
