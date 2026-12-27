export interface PushMessage {
  type: string;
  date: string;
  title: string;
  markdown: string;
  at: number;
  path: string;
  json?: string;
}

export function plain(text: string): string {
  return text.replace(/^#{1,6}\s+/gm, '').replace(/\*\*(.+?)\*\*/g, '$1')
    .replace(/`([^`]+)`/g, '$1').replace(/\[([^\]]+)\]\(([^)]+)\)/g, '$1 ($2)');
}

export function part(text: string, limit: number): string {
  if (text.length <= limit) return text;
  const high = text.charCodeAt(limit - 1);
  return text.substring(0, high >= 0xd800 && high <= 0xdbff ? limit - 1 : limit);
}

export function topicName(type: string): string | null {
  if (type === 'test') return null;
  if (type === 'daily_review') return 'DailyReview';
  if (type === 'weekly_review') return 'WeeklyReview';
  if (type === 'todo_reminder') return 'TodoReminder';
  if (type === 'new_event') return 'NewEvent';
  if (type === 'skill_card') return 'SkillCard';
  if (type === 'footprint') return 'Footprint';
  if (type === 'screen_time') return 'ScreenTime';
  return 'DailyMemory';
}

export function render(message: PushMessage, format: string): string {
  if (format === 'Json') {
    if (message.json) return message.json;
    return JSON.stringify({
      title: message.title, body: message.markdown, topic: topicName(message.type),
      deepLink: null, at: message.at, type: message.type, version: 1, app: 'resound',
      date: message.date, fileName: message.path.split('/').pop(), markdown: message.markdown
    });
  }
  return format === 'Text' ? plain(message.markdown) : message.markdown;
}

export function renderedFile(message: PushMessage, format: string): string {
  if (format === 'Json') return render(message, format);
  const text = message.markdown.startsWith('# ') ? message.markdown : '# ' + message.title + '\n\n' + message.markdown;
  return format === 'Text' ? plain(text) : text;
}
