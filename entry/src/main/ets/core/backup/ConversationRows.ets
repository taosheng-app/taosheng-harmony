import { AskConv, AskMsg, AskSrc } from '../Ask';
import { Values, recordOf } from './VolumeSchema';
import { VolumeWriter } from './VolumeWriter';
import { NativeSnapshot, putIf } from './NativeSnapshot';
import { MemoryLinks } from './ExportMemories';
import { RestoredLinks } from './RestoreMemories';
import { intOf, txt } from './RestoreValues';

function sourceId(src: AskSrc, writer: VolumeWriter, links: MemoryLinks): number {
  switch (src.kind) {
    case 'event': return links.events.get(src.id) || 0;
    case 'line': return writer.lookup('transcript_lines', src.id);
    case 'item':
    case 'todo': return writer.lookup('memory_items', src.id);
    case 'topic': return writer.lookup('topics', src.id);
    default: return 0;
  }
}

function encodeSources(msg: AskMsg, writer: VolumeWriter, links: MemoryLinks): string {
  const citations: Values[] = [];
  for (const src of msg.srcs || []) {
    const id = sourceId(src, writer, links);
    if (!id) continue;
    const row: Record<string, Object> = {
      'kind': src.kind === 'todo' ? 'item' : src.kind, 'id': id, 'at': src.at, 'title': src.title, 'quote': src.quote
    };
    citations.push(row);
  }
  const doc: Record<string, Object> = { 'mode': msg.mode === 'prefetch' ? 'Prefetch' : 'Tools', 'sources': citations };
  return JSON.stringify(doc);
}

export function exportConversations(data: NativeSnapshot, writer: VolumeWriter, links: MemoryLinks): void {
  for (const conv of data.list<AskConv>('ask.json', 'convs')) {
    const id = writer.id('ask_conversations', String(conv.id));
    writer.add('ask_conversations', { 'id': id, 'createdAt': conv.msgs[0]?.at || conv.updatedAt, 'title': conv.title });
    for (const msg of conv.msgs) {
      if (msg.streaming && !msg.text) continue;
      const body: Record<string, Object> = {
        'id': writer.id('ask_messages', conv.id + ':' + msg.id), 'conversationId': id,
        'role': msg.role === 'user' ? 'User' : 'Assistant', 'text': msg.text, 'at': msg.at,
        'sourcesJson': encodeSources(msg, writer, links)
      };
      putIf(body, 'error', msg.error);
      writer.add('ask_messages', body);
    }
  }
}

// Android saved an array in older versions. New versions include the query
// mode. Do not replay actions or invoke a tool during migration.
export function restoreCitations(msg: Values, source: Values, links: RestoredLinks): void {
  const citations: AskSrc[] = [];
  msg['srcs'] = citations;
  const raw = txt(source['sourcesJson']);
  if (!raw) return;
  const parsed = JSON.parse(raw) as Object;
  const values = Array.isArray(parsed) ? parsed : recordOf(parsed)['sources'];
  msg['mode'] = !Array.isArray(parsed) && recordOf(parsed)['mode'] === 'Prefetch' ? 'prefetch' : 'tools';
  if (!Array.isArray(values)) return;
  const refs = values as Values[];
  for (let i = 0; i < refs.length; i++) {
    const ref = refs[i];
    const kind = txt(ref['kind']);
    const key = txt(ref['id']);
    let id = '';
    if (kind === 'line') id = txt(links.lines.get(key)?.['id']);
    if (kind === 'event') {
      const pos = links.positions.get(key);
      if (pos) id = txt(pos['day']) + '#' + txt(pos['from']);
    }
    if (kind === 'item') id = 'oi_' + key;
    if (kind === 'topic') id = key;
    if (!id) continue;
    citations.push({ kind: kind, id: id, at: intOf(ref['at']), title: txt(ref['title']),
      quote: txt(ref['quote']), ref: i + 1 });
  }
}
