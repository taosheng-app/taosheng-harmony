import { common } from '@kit.AbilityKit';
import { PushFolder } from '../../platform/PushFolder';
import { utf8 } from '../official/OfficialCrypto';
import { MailBody, sendMailOnce, SmtpConfig } from '../Smtp';
import { checkFields, ResolvedChannel } from './ChannelRules';
import { DocumentJournal } from './DocumentJournal';
import { ImaChannel } from './ImaChannel';
import { NotionChannel } from './NotionChannel';
import { ObjectStorage } from './ObjectStorage';
import { sendMessage } from './MessageChannels';
import { plain, PushMessage, renderedFile } from './PushMessage';

async function email(v: Record<string, string>, message: PushMessage, format: string): Promise<void> {
  const config: SmtpConfig = { host: v['host'], port: Number(v['port']), account: v['account'],
    password: v['password'], to: v['to'] };
  const doc = message.path !== '' && message.type !== 'test' && format === 'Markdown';
  const body: MailBody = { subject: message.title.replace(/[\r\n]/g, ' '), text: plain(message.markdown),
    attachName: doc ? (message.path.split('/').pop() ?? 'memory.md') : '', attachText: doc ? message.markdown : '' };
  const sent = await sendMailOnce(config, body);
  if (!sent.ok) throw new Error(sent.code === 535 ? 'auth' : sent.code === 0 ? 'network' : 'rejected');
}

export class ChannelDelivery {
  private readonly target: ResolvedChannel;
  private folder: PushFolder | undefined = undefined;
  private cloud: ObjectStorage | undefined = undefined;
  private notion: NotionChannel | undefined = undefined;
  private ima: ImaChannel | undefined = undefined;

  constructor(ctx: common.Context, target: ResolvedChannel) {
    const kind = target.channel.kind;
    if (checkFields(kind, target.values)) throw new Error('fields');
    this.target = target;
    const values = target.values;
    if (['LocalFolder','MarkdownFolder','Notion','Ima'].includes(kind)) {
      const journal = new DocumentJournal(ctx, target);
      if (kind === 'LocalFolder') this.folder = new PushFolder(values, journal);
      if (kind === 'MarkdownFolder') this.cloud = new ObjectStorage(values, journal);
      if (kind === 'Notion') this.notion = new NotionChannel(values, journal);
      if (kind === 'Ima') this.ima = new ImaChannel(values, journal);
    }
  }

  async close(): Promise<void> {
    if (this.folder) await this.folder.close();
  }

  async save(path: string, bytes: Uint8Array, mime: string, verify: boolean = false): Promise<void> {
    if (this.cloud) return this.cloud.write(path, bytes, mime, verify);
    if (this.folder) return this.folder.write(path, bytes, verify);
    throw new Error('kind');
  }

  async deliver(message: PushMessage, verify: boolean = false): Promise<void> {
    if (this.cloud || this.folder) {
      return this.save(message.path, utf8(renderedFile(message, 'Markdown')), 'text/markdown; charset=utf-8', verify);
    }
    if (this.notion) return this.notion.send(message, verify);
    if (this.ima) return this.ima.send(message);
    if (this.target.channel.kind === 'Email') return email(this.target.values, message, this.target.channel.format);
    return sendMessage(this.target, message);
  }
}
