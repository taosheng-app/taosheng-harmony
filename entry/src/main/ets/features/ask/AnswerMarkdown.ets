export interface AnswerSpan {
  text: string;
  kind: string;
  bold: boolean;
}

export interface AnswerBlock {
  kind: string;
  marker: string;
  indent: number;
  spans: AnswerSpan[];
}

function inline(value: string, bold: boolean = false): AnswerSpan[] {
  const spans: AnswerSpan[] = [];
  const tokens = /\[\^(\d+)\]|\x60([^\x60\n]+)\x60|\*\*(.+?)\*\*|\b__(.+?)__\b|~~(.+?)~~|\*([^\s*](?:[^*\n]*[^\s*])?)\*/g;
  let pos = 0;
  let match = tokens.exec(value);
  while (match !== null) {
    if (match.index > pos) spans.push({ text: value.slice(pos, match.index), kind: 'text', bold: bold });
    if (match[3] || match[4]) {
      // Only the already delimited text is passed back, so citations inside bold stay separate.
      for (const part of inline(match[3] || match[4], true)) spans.push(part);
    } else {
      const kind = match[1] ? 'ref' : match[2] ? 'code' : match[5] ? 'strike' : 'italic';
      spans.push({ text: match[1] || match[2] || match[5] || match[6], kind: kind, bold: bold });
    }
    pos = tokens.lastIndex;
    match = tokens.exec(value);
  }
  const rest = value.slice(pos).replace(/\[\^\d*$/, '').replace(/(^|\s)(?:\*\*|__|\x60)(?=\S|$)/g, '$1');
  if (rest) spans.push({ text: rest, kind: 'text', bold: bold });
  return spans;
}

function block(kind: string, text: string, marker: string = '', indent: number = 0): AnswerBlock {
  return { kind: kind, marker: marker, indent: indent, spans: inline(text, kind === 'heading' || kind === 'subtitle') };
}

export function answerBlocks(value: string): AnswerBlock[] {
  const result: AnswerBlock[] = [];
  const paragraph: string[] = [];
  const flush = (): void => {
    if (paragraph.length > 0) result.push(block('paragraph', paragraph.join('\n').trim()));
    paragraph.length = 0;
  };
  for (const raw of value.replace(/\r/g, '').split('\n')) {
    const line = raw.trim();
    const heading = /^(#{1,6})\s+(.+)$/.exec(line);
    const numbered = /^(\d{1,3})(?:[.)]\s+|、\s*)(.+)$/.exec(line);
    const bullet = /^[-*+•]\s+(.+)$/.exec(line);
    if (!line) flush();
    else if (/^([-*_])(\s*\1){2,}$/.test(line)) {
      flush();
      result.push(block('rule', ''));
    } else if (heading) {
      flush();
      result.push(block(heading[1].length <= 2 ? 'heading' : 'subtitle', heading[2]));
    } else if (numbered || bullet) {
      flush();
      const depth = Math.floor((raw.length - raw.trimStart().length) / 2);
      if (numbered) result.push(block('list', numbered[2], numbered[1] + '.', depth));
      else if (bullet) result.push(block('list', bullet[1], '•', depth));
    } else if (line.startsWith('>')) {
      flush();
      result.push(block('quote', line.slice(1).trim()));
    } else if (line.includes('|') && (/^\|.*\|$/.test(line) || /^[\s|:-]+$/.test(line))) {
      flush();
      const cells = line.replace(/^\||\|$/g, '').split('|').map((cell: string) => cell.trim());
      if (!cells.every((cell: string) => /^:?-{3,}:?$/.test(cell))) result.push(block('paragraph', cells.join(' · ')));
    } else paragraph.push(raw.trimEnd());
  }
  flush();
  return result;
}

export function plainAnswer(value: string): string {
  return answerBlocks(value).map((b: AnswerBlock) => {
    const body = b.spans.filter((s: AnswerSpan) => s.kind !== 'ref').map((s: AnswerSpan) => s.text).join('').trim();
    if (b.kind === 'quote') return '> ' + body;
    if (b.kind === 'list') return '  '.repeat(Math.min(b.indent, 12)) + b.marker + ' ' + body;
    return body;
  }).join('\n').replace(/\n{3,}/g, '\n\n').trim();
}
