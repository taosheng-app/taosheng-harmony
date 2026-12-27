import { hexDigest, utf8 } from '../official/OfficialCrypto';
import { DocumentJournal } from './DocumentJournal';
import { post, PushHttp } from './PushHttp';
import { plain, PushMessage, renderedFile } from './PushMessage';

interface Notebook {
  name?: string;
  folder_id?: string;
  folder_type?: number;
  status?: number;
  folder?: FolderInfo;
}

interface FolderInfo {
  basic_info?: Notebook;
}

interface NoteInfo {
  note_id?: string;
  docid?: string;
  title?: string;
  status?: number;
  basic_info?: NoteInfo;
}

interface NoteData {
  note_id?: string;
  content?: string;
  note_folder_infos?: Notebook[];
  note_book_folders?: Notebook[];
  note_book_list?: NoteInfo[];
  is_end?: boolean;
  next_cursor?: string;
}

interface NoteReply {
  code: number;
  data?: NoteData;
}

interface Changes {
  hashes: string[];
  append: string;
}

/** 按行保留出现次数，防止两条内容相同的待办互相抵消。服务只追加，不删除用户已有笔记。 */
export function noteChanges(markdown: string, previous: string[]): Changes {
  const hashes: string[] = [];
  const available = new Map<string, number>();
  for (const id of previous) available.set(id, (available.get(id) ?? 0) + 1);
  const result: string[] = [];
  let heading = '';
  for (const line of markdown.split('\n')) {
    if (!line.trim() || line.trim() === '---' || line.startsWith('# ')) continue;
    if (/^#{2,6} /.test(line)) {
      heading = line;
      continue;
    }
    const hash = hexDigest(utf8(line));
    hashes.push(hash);
    const count = available.get(hash) ?? 0;
    if (count > 0) {
      available.set(hash, count - 1);
      continue;
    }
    if (heading) result.push(heading);
    heading = '';
    result.push(line);
  }
  return { hashes: hashes, append: result.join('\n') };
}

function compact(text: string): string {
  return plain(text).replace(/[\s#_*`\-:.,，。()[\]（）<>]+/g, '').toLowerCase();
}

export class ImaChannel {
  private readonly values: Record<string, string>;
  private readonly journal: DocumentJournal;
  private folder: string | undefined = undefined;

  constructor(values: Record<string, string>, journal: DocumentJournal) {
    this.values = values;
    this.journal = journal;
  }

  private async call(method: string, payload: string): Promise<NoteData> {
    const req = post('https://ima.qq.com/openapi/note/v1/' + method, payload);
    req.headers['ima-openapi-clientid'] = this.values['clientId'];
    req.headers['ima-openapi-apikey'] = this.values['apiKey'];
    const result = JSON.parse((await PushHttp.send(req)).text) as NoteReply;
    if (result.code !== 0) throw new Error('rejected');
    return result.data ?? {};
  }

  private async notebook(): Promise<string> {
    if (this.folder !== undefined) return this.folder;
    const name = this.values['folder'];
    if (!name) return '';
    const seen: Set<string> = new Set();
    const matches: Set<string> = new Set();
    let cursor = '0';
    for (let i = 0; i < 100; i++) {
      if (seen.has(cursor)) throw new Error('rejected');
      seen.add(cursor);
      const page = await this.call('list_notebook', JSON.stringify({ cursor: cursor, limit: 20 }));
      const rows = page.note_folder_infos ?? page.note_book_folders ?? [];
      for (const row of rows) {
        const item = row.folder?.basic_info ?? row;
        if (item.name?.trim() === name && item.status !== 1 && (item.folder_type ?? 0) === 0 && item.folder_id) {
          matches.add(item.folder_id);
        }
      }
      if (page.is_end === true) {
        if (matches.size !== 1) throw new Error(matches.size ? 'conflict' : 'missing');
        this.folder = Array.from(matches)[0];
        return this.folder;
      }
      if (!page.next_cursor) throw new Error('rejected');
      cursor = page.next_cursor;
    }
    throw new Error('limited');
  }

  private async content(id: string): Promise<string> {
    const data = await this.call('get_doc_content', JSON.stringify({ note_id: id, target_content_format: 0 }));
    if (typeof data.content !== 'string') throw new Error('rejected');
    return compact(data.content);
  }

  private async find(folder: string, title: string, body: string): Promise<string> {
    const page = await this.call('list_note', JSON.stringify({ folder_id: folder, cursor: '', limit: 20, sort_type: 0 }));
    const expected = compact(body.replace(/^#[^\n]*\n/, ''));
    for (const entry of page.note_book_list ?? []) {
      const note = entry.basic_info?.basic_info ?? entry.basic_info ?? entry;
      if (note.title !== title || note.status === 1) continue;
      const id = note.note_id ?? note.docid ?? '';
      if (id && expected.length > 0 && (await this.content(id)).includes(expected)) return id;
    }
    return '';
  }

  async send(message: PushMessage): Promise<void> {
    const folder = await this.notebook();
    const row = this.journal.find(folder + '/' + message.path);
    const whole = renderedFile(message, 'Markdown');
    const hash = hexDigest(utf8(whole));
    if (hash === row.hash && !row.pendingHash) return;
    const delta = noteChanges(whole, row.parts);
    let id = row.remoteId;
    if (id === '') {
      if (row.pendingHash === hash) {
        id = await this.find(folder, message.title, whole);
        if (!id) throw new Error('uncertain');
      } else {
        row.pendingHash = hash;
        this.journal.track(row);
        const body = folder ? JSON.stringify({ content_format: 1, content: whole, folder_id: folder }) :
          JSON.stringify({ content_format: 1, content: whole });
        try {
          id = (await this.call('import_doc', body)).note_id ?? '';
        } catch (e) {
          if (['rejected', 'limited', 'auth', 'missing', 'size'].includes((e as Error).message)) {
            row.pendingHash = '';
            this.journal.track(row);
          }
          throw new Error((e as Error).message);
        }
        if (!id) throw new Error('uncertain');
      }
    } else if (delta.append) {
      const retry = row.pendingHash === hash;
      const when = retry ? row.pendingCount : message.at;
      const stamp = 'TaoSheng · ' + new Date(when).toISOString();
      const addition = '\n\n---\n\n**' + stamp + '**\n\n' + delta.append;
      const landed = retry && (await this.content(id)).includes(compact(stamp + delta.append));
      if (!landed) {
        row.pendingHash = hash;
        row.pendingCount = when;
        this.journal.track(row);
        await this.call('append_doc', JSON.stringify({ note_id: id, content_format: 1, content: addition }));
      }
    }
    row.parts = delta.hashes;
    this.journal.finish(row, hash, id);
  }
}
