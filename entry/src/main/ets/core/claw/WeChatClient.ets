import { Modules, Part } from '../modules/Modules';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { UiLanguage } from '../../i18n/UiLanguage';
import { base64, utf8 } from '../official/OfficialCrypto';
import { encodeFile, weChatNonce } from './WeChatAttachment';
import { Batch, Login, WeChatFailure, WeChatResponse, loginFor, nonempty, parseResponse, qrAddress,
  readMessages, trustedHost, uploadAddress } from './WeChatWire';
import { ClawReply } from './ClawRequests';

const HOST: string = 'ilinkai.weixin.qq.com';
const LIMIT: number = 2097152;

interface Packet {
  data: string;
  upload: string;
  status: number;
}

interface Content {
  type: number;
  text_item?: TextContent;
  file_item?: FileContent;
}

interface TextContent {
  text: string;
}

interface MediaDescriptor {
  encrypt_query_param: string;
  encrypt_type: number;
  aes_key: string;
}

interface FileContent {
  media: MediaDescriptor;
  file_name: string;
  len: string;
}

interface BaseInfo {
  channel_version: string;
  bot_agent: string;
}

interface Outgoing {
  context_token: string;
  from_user_id: string;
  to_user_id: string;
  client_id: string;
  message_type: number;
  message_state: number;
  item_list: Content[];
}

interface RequestBody {
  local_token_list?: string[];
  get_updates_buf?: string;
  base_info?: BaseInfo;
  msg?: Outgoing;
  filekey?: string;
  media_type?: number;
  to_user_id?: string;
  rawsize?: number;
  filesize?: number;
  rawfilemd5?: string;
  no_need_thumb?: boolean;
  aeskey?: string;
}

export interface WeChatTransport {
  login: (show: (qr: string) => void) => Promise<Login>;
  poll: (login: Login, cursor: string, since: number) => Promise<Batch>;
  send: (login: Login, context: string, reply: ClawReply, verify: () => Promise<void>) => Promise<void>;
  cancel: () => void;
}

export function shorten(value: string): string {
  if (value.length <= 1200) return value;
  return value.slice(0, 1160).replace(/[\uD800-\uDBFF]$/, '') + '\n' + UiLanguage.text($r('app.string.ui_wx_truncated'));
}

/** 每次用户主动打开时创建一个客户端，结束时中断正在进行的长轮询或附件上传。 */
export class WeChatClient implements WeChatTransport {
  private task?: http.HttpRequest;
  private stopped: boolean = false;

  cancel(): void {
    this.stopped = true;
    this.task?.destroy();
    this.task = undefined;
  }

  private check(): void {
    if (this.stopped || !Modules.has(Part.WeChat)) throw new WeChatFailure('closed');
  }

  private async request(url: string, headers: Record<string, string>, body?: string | ArrayBuffer): Promise<Packet> {
    this.check();
    const task = http.createHttp();
    this.task = task;
    try {
      const options: http.HttpRequestOptions = {
        method: body === undefined ? http.RequestMethod.GET : http.RequestMethod.POST,
        header: headers, usingCache: false, maxRedirects: 0, maxLimit: LIMIT, connectTimeout: 10000,
        readTimeout: 40000, expectDataType: http.HttpDataType.STRING
      };
      if (body !== undefined) options.extraData = body;
      const response = await task.request(url, options);
      this.check();
      const h = response.header as Record<string, string>;
      const data = typeof response.result === 'string' ? response.result : '';
      if (data.length > LIMIT) throw new WeChatFailure('invalid');
      let token = '';
      for (const name of Object.keys(h)) {
        if (name.toLowerCase() === 'x-encrypted-param') token = h[name];
      }
      return { data: data, upload: token, status: response.responseCode };
    } catch (e) {
      this.check();
      if (e instanceof WeChatFailure) throw e;
      if ((e as BusinessError).code === 2300028) throw new WeChatFailure('timeout');
      throw new WeChatFailure('network');
    } finally {
      if (this.task === task) {
        this.task = undefined;
        task.destroy();
      }
    }
  }

  private async call(path: string, body?: RequestBody, login?: Login, server: string = HOST): Promise<WeChatResponse> {
    const endpoint = 'https://' + trustedHost(login?.host ?? server) + '/ilink/bot/' + path;
    const h: Record<string, string> = { 'iLink-App-Id': 'bot', 'iLink-App-ClientVersion': '196608' };
    if (body) {
      if (login) {
        h['Authorization'] = 'Bearer ' + nonempty(login.token, 4096);
        body.base_info = { channel_version: '3.0.0-beta-1', bot_agent: 'TaoSheng' };
      }
      h['Content-Type'] = 'application/json';
      h['AuthorizationType'] = 'ilink_bot_token';
      h['X-WECHAT-UIN'] = weChatNonce();
    }
    const packet = await this.request(endpoint, h, body ? JSON.stringify(body) : undefined);
    return parseResponse(packet.status, packet.data);
  }

  async login(show: (qr: string) => void): Promise<Login> {
    const qr = await this.call('get_bot_qrcode?bot_type=3', { local_token_list: [] });
    const code = encodeURIComponent(nonempty(qr.qrcode));
    this.check();
    show(qrAddress(nonempty(qr.qrcode_img_content)));
    let server = HOST;
    while (!this.stopped) {
      try {
        const response = await this.call('get_qrcode_status?qrcode=' + code, undefined, undefined, server);
        if (response.status === 'confirmed') return loginFor(response, server);
        if (response.status === 'expired') throw new WeChatFailure('expired');
        if (response.status === 'scaned_but_redirect') {
          server = trustedHost(nonempty(response.redirect_host));
        } else if (response.status !== 'wait' && response.status !== 'scaned') {
          throw new WeChatFailure('verification');
        }
        await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 1000); });
      } catch (e) {
        if (!(e instanceof WeChatFailure) || e.reason !== 'timeout') throw e as Error;
      }
    }
    throw new WeChatFailure('closed');
  }

  async poll(login: Login, cursor: string, since: number): Promise<Batch> {
    try {
      const response = await this.call('getupdates', { get_updates_buf: cursor }, login);
      return readMessages(response, login.owner, cursor, since, Date.now());
    } catch (e) {
      if (e instanceof WeChatFailure && e.reason === 'timeout') return { cursor: cursor, messages: [] };
      throw e as Error;
    }
  }

  async send(login: Login, context: string, reply: ClawReply, verify: () => Promise<void>): Promise<void> {
    if (reply.disconnect || (!reply.text && !reply.body)) throw new WeChatFailure('invalid');
    await verify();
    let item: Content;
    if (reply.body) {
      item = await this.attachment(login, nonempty(reply.name, 96), reply.body, verify);
      await verify();
    } else {
      item = { type: 1, text_item: { text: shorten(reply.text ?? '') } };
    }
    const msg: Outgoing = { context_token: nonempty(context), from_user_id: '', to_user_id: login.owner,
      message_type: 2, message_state: 2, client_id: util.generateRandomUUID(false), item_list: [item] };
    const ack = await this.call('sendmessage', { msg: msg }, login);
    if (ack.ret === undefined && ack.message_id === undefined) throw new WeChatFailure('network');
  }

  private async attachment(login: Login, name: string, raw: Uint8Array, verify: () => Promise<void>): Promise<Content> {
    const file = await encodeFile(raw, () => { this.check(); });
    const result = await this.call('getuploadurl', {
      filekey: file.filekey, media_type: 3, to_user_id: login.owner, rawsize: raw.byteLength,
      filesize: file.content.byteLength, rawfilemd5: file.checksum, no_need_thumb: true, aeskey: file.key
    }, login);
    const url = uploadAddress(result, file.filekey);
    await verify();
    // 加密文件单独上传。此请求无机器人凭据、用户标识或操作令牌。
    const upload = await this.request(url, { 'Content-Type': 'application/octet-stream' }, file.content);
    if (upload.status !== 200) throw new WeChatFailure('network');
    const media: MediaDescriptor = { encrypt_query_param: nonempty(upload.upload), encrypt_type: 1,
      aes_key: base64(utf8(file.key)) };
    return { type: 4, file_item: { media: media, file_name: name, len: String(raw.byteLength) } };
  }
}
