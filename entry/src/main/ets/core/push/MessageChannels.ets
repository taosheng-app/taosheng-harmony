import { base64, uniqueNonce, utf8 } from '../official/OfficialCrypto';
import { customHeaders, ResolvedChannel } from './ChannelRules';
import { bytesHex, mac256, Outgoing, post, PushHttp } from './PushHttp';
import { part, PushMessage, render, renderedFile } from './PushMessage';

interface BotBody {
  content?: string;
  title?: string;
  text?: string;
}

interface BotMessage {
  msgtype: string;
  text?: BotBody;
  markdown?: BotBody;
}

function bot(value: BotMessage): string {
  return JSON.stringify(value);
}

function form(value: string): string {
  return encodeURIComponent(value).replace(/%20/g, '+').replace(/!/g, '%21').replace(/'/g, '%27')
    .replace(/\(/g, '%28').replace(/\)/g, '%29').replace(/~/g, '%7E');
}

function html(value: string): string {
  return value.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function webhook(values: Record<string, string>, msg: PushMessage, format: string, now: number): Outgoing {
  const content = renderedFile(msg, format);
  const type = format === 'Json' ? 'application/json' : format === 'Text' ? 'text/plain' : 'text/markdown';
  const request = post(values['url'], content, type + '; charset=utf-8');
  const headers = request.headers;
  if (values['authorization']) headers['Authorization'] = values['authorization'];
  const extra = customHeaders(values['headers'] ?? '');
  for (const key of Object.keys(extra)) headers[key] = extra[key];
  headers['X-Resound-Type'] = msg.type;
  headers['X-Resound-Date'] = msg.date;
  headers['X-Resound-Title'] = form(msg.title);
  if (values['signSecret']) {
    const stamp = String(Math.floor(now / 1000));
    headers['X-Resound-Timestamp'] = stamp;
    headers['X-Resound-Signature'] = 'sha256=' + bytesHex(mac256(utf8(values['signSecret']), stamp + '.' + content));
  }
  return request;
}

function telegram(v: Record<string, string>, msg: PushMessage, format: string): Outgoing {
  const url = (v['baseUrl'] || 'https://api.telegram.org').replace(/\/+$/, '') + '/bot' + v['token'];
  const body = render(msg, format);
  const title = part(msg.title, 1000);
  if (msg.path !== '' && msg.type !== 'test') {
    const boundary = 'taosheng' + uniqueNonce();
    const name = (msg.path.split('/').pop() ?? 'memory.md').replace(/[\x00-\x1f"\\]/g, '_');
    const fields: string[] = [
      '--' + boundary, 'Content-Disposition: form-data; name="chat_id"', '', v['chatId'],
      '--' + boundary, 'Content-Disposition: form-data; name="caption"', '', title,
      '--' + boundary, 'Content-Disposition: form-data; name="document"; filename="' + name + '"',
      'Content-Type: text/markdown; charset=utf-8', '', msg.markdown, '--' + boundary + '--', ''
    ];
    return post(url + '/sendDocument', fields.join('\r\n'), 'multipart/form-data; boundary=' + boundary);
  }
  const text = part(body, 4000 - title.length - 1);
  if (format === 'Markdown') {
    return post(url + '/sendMessage', JSON.stringify({ chat_id: v['chatId'],
      text: '<b>' + html(title) + '</b>\n' + html(text), parse_mode: 'HTML' }));
  }
  return post(url + '/sendMessage', JSON.stringify({ chat_id: v['chatId'], text: title + '\n' + text }));
}

function feishu(v: Record<string, string>, msg: PushMessage, format: string, now: number): Outgoing {
  const json: Record<string, Object> = {};
  if (format === 'Markdown') {
    json['msg_type'] = 'interactive';
    const title: Record<string, string> = { 'tag': 'plain_text', 'content': msg.title };
    const block: Record<string, string> = { 'tag': 'markdown', 'content': msg.markdown };
    const header: Record<string, Object> = { 'title': title };
    const card: Record<string, Object> = { 'header': header, 'elements': [block] };
    json['card'] = card;
  } else {
    json['msg_type'] = 'text';
    const content: Record<string, string> = { 'text': msg.title + '\n' + render(msg, format) };
    json['content'] = content;
  }
  if (v['signSecret']) {
    const ts = String(Math.floor(now / 1000));
    json['timestamp'] = ts;
    json['sign'] = base64(mac256(utf8(ts + '\n' + v['signSecret']), ''));
  }
  return post(v['webhook'], JSON.stringify(json));
}

export function messageRequest(input: ResolvedChannel, msg: PushMessage, now: number): Outgoing {
  const v = input.values;
  const format = input.channel.format;
  const title = msg.title;
  const body = render(msg, format);
  const markdown = format === 'Markdown';
  switch (input.channel.kind) {
    case 'PushPlus': {
      const payload: Record<string, string> = { 'token': v['token'], 'title': title,
        'content': body, 'template': markdown ? 'markdown' : 'txt' };
      if (v['topic']) payload['topic'] = v['topic'];
      return post('https://www.pushplus.plus/send', JSON.stringify(payload));
    }
    case 'ServerChan':
      return post('https://sctapi.ftqq.com/' + v['sendKey'] + '.send', 'title=' + form(title) +
        '&desp=' + form(body), 'application/x-www-form-urlencoded; charset=utf-8');
    case 'WeCom': {
      const content = title + '\n' + body;
      if (utf8(content).length > (markdown ? 4096 : 2048)) throw new Error('size');
      return post(v['webhook'], markdown ? bot({ msgtype: 'markdown', markdown: { content: content } }) :
        bot({ msgtype: 'text', text: { content: content } }));
    }
    case 'Feishu': return feishu(v, msg, format, now);
    case 'DingTalk': {
      let url = v['webhook'];
      if (v['signSecret']) {
        const secret = v['signSecret'];
        const signature = base64(mac256(utf8(secret), String(now) + '\n' + secret));
        url += '&timestamp=' + now + '&sign=' + encodeURIComponent(signature);
      }
      return post(url, markdown ?
        bot({ msgtype: 'markdown', markdown: { title: title, text: '## ' + title + '\n\n' + body } }) :
        bot({ msgtype: 'text', text: { content: title + '\n' + body } }));
    }
    case 'Telegram': return telegram(v, msg, format);
    case 'Webhook': return webhook(v, msg, format, now);
    default: throw new Error('kind');
  }
}

export function accepted(kind: string, body: string): boolean {
  if (kind === 'Webhook') return true;
  try {
    const obj = JSON.parse(body) as Record<string, Object>;
    if (kind === 'Telegram') return obj['ok'] === true;
    if (kind === 'WeCom' || kind === 'DingTalk') return obj['errcode'] === 0;
    if (kind === 'PushPlus') return obj['code'] === 200;
    return (kind === 'Feishu' || kind === 'ServerChan') && obj['code'] === 0;
  } catch (_) {
    return false;
  }
}

export async function sendMessage(input: ResolvedChannel, msg: PushMessage): Promise<void> {
  const kind = input.channel.kind;
  const request = messageRequest(input, msg, Date.now());
  const reply = await PushHttp.send(request, [], kind !== 'Webhook');
  if (!accepted(kind, reply.text)) throw new Error('rejected');
}
