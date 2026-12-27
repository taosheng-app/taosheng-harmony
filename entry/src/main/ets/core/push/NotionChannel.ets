import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { databaseId } from './ChannelRules';
import { DocumentJournal } from './DocumentJournal';
import { Outgoing, PushHttp } from './PushHttp';
import { part, PushMessage, renderedFile } from './PushMessage';

interface NotionText { content: string; }
interface NotionRichText { type: string; text: NotionText; }
interface NotionTitle { title: NotionRichText[]; }
interface NotionProperties { title: NotionTitle; }
interface NotionParent { type: string; data_source_id: string; }
interface PageCreate {
  parent: NotionParent;
  properties: NotionProperties;
  markdown: string;
  markdown_version: string;
}
interface Replacement { old_str: string; new_str: string; }
interface Replacements { content_updates: Replacement[]; }
interface PageEdit {
  type: string;
  markdown_version: string;
  update_content: Replacements;
}

interface DataSource {
  id: string;
}

interface DatabaseInfo {
  data_sources: DataSource[];
}

interface NotionMarkdown {
  markdown: string;
  truncated: boolean;
  unknown_block_ids: string[];
}

export function selectDataSource(db: DatabaseInfo, choice: string): string {
  if (!Array.isArray(db.data_sources) || !db.data_sources.length) throw new Error('missing');
  if (!choice && db.data_sources.length > 1) throw new Error('source');
  const chosen = choice === '' ? db.data_sources[0].id : choice;
  const id = databaseId(chosen);
  if (!id || !db.data_sources.some((source: DataSource): boolean => databaseId(source.id) === id)) {
    throw new Error('source');
  }
  return id;
}

/** 同步同一页面，不按标题删除重名页。只替换上次由本机写入且仍然完全相同的正文。 */
export class NotionChannel {
  private readonly values: Record<string, string>;
  private readonly journal: DocumentJournal;
  private source: string = '';

  constructor(values: Record<string, string>, journal: DocumentJournal) {
    this.values = values;
    this.journal = journal;
  }

  private async call(path: string, method: string = 'GET', text: string = ''): Promise<string> {
    const headers: Record<string, string> = { 'Authorization': 'Bearer ' + this.values['token'],
      'Content-Type': 'application/json', 'Notion-Version': '2026-12-01' };
    const req: Outgoing = { method: method, url: 'https://api.notion.com/v1/' + path, headers: headers };
    if (text) {
      req.body = utf8(text);
      if (req.body.length > 490000) throw new Error('size');
    }
    return (await PushHttp.send(req)).text;
  }

  private async resolve(): Promise<string> {
    if (this.source) return this.source;
    const db = databaseId(this.values['databaseId']);
    const response = JSON.parse(await this.call('databases/' + db)) as DatabaseInfo;
    this.source = selectDataSource(response, this.values['dataSourceId'] ?? '');
    return this.source;
  }

  private async read(id: string): Promise<string> {
    const result = JSON.parse(await this.call('pages/' + id + '/markdown?markdown_version=v2')) as NotionMarkdown;
    if (typeof result.markdown !== 'string' || result.truncated !== false ||
      !Array.isArray(result.unknown_block_ids) || result.unknown_block_ids.length > 0) throw new Error('conflict');
    return result.markdown;
  }

  async send(message: PushMessage, force: boolean = false): Promise<void> {
    const doc = renderedFile(message, 'Markdown').replace(/</g, '&lt;');
    const hash = hexDigest(utf8(doc));
    const source = await this.resolve();
    const state = this.journal.find(source + '/' + message.path);
    if (!force && state.hash === hash && !state.pendingHash) return;
    let id = databaseId(state.remoteId || state.pendingId);
    if (!id) {
      const title = part(message.title, 1900);
      if (state.pendingHash) throw new Error('uncertain');
      const body: PageCreate = {
        parent: { type: 'data_source_id', data_source_id: source },
        properties: { title: { title: [{ type: 'text', text: { content: title } }] } },
        markdown: doc, markdown_version: 'v2'
      };
      state.pendingHash = hash;
      this.journal.track(state);
      try {
        const created = JSON.parse(await this.call('pages', 'POST', JSON.stringify(body))) as DataSource;
        id = databaseId(created.id);
        if (!id) throw new Error('uncertain');
      } catch (e) {
        const reason = (e as Error).message;
        if (!['rejected', 'auth', 'limited', 'size', 'missing'].includes(reason)) throw new Error('uncertain');
        state.pendingHash = '';
        this.journal.track(state);
        throw new Error(reason);
      }
      state.pendingId = id;
      this.journal.track(state);
    } else {
      const old = await this.read(id);
      const actual = hexDigest(utf8(old));
      if (actual === hash || (hash === state.hash && actual === state.etag)) {
        this.journal.finish(state, hash, id, actual);
        return;
      }
      if (!old || actual !== state.etag) throw new Error('conflict');
      const edit: PageEdit = {
        type: 'update_content', markdown_version: 'v2', update_content: { content_updates: [{ old_str: old, new_str: doc }] }
      };
      state.pendingHash = hash;
      this.journal.track(state);
      await this.call('pages/' + id + '/markdown', 'PATCH', JSON.stringify(edit));
    }
    const stored = await this.read(id);
    if (!stored.trim()) throw new Error('rejected');
    this.journal.finish(state, hash, id, hexDigest(utf8(stored)));
  }
}
