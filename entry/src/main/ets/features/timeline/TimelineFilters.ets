import { DigestEvent, DigestItem } from '../../core/Digest';
import { TimelineFilter, hasEventCategory } from './TimelineEvents';

export enum TimelineScope {
  Today,
  Diary
}

/** 统计两页共有的筛选项。首页单独叠加环境声筛选，记忆页保留历史媒体条目中的灵感。 */
export function filterOptions(scope: TimelineScope, events: DigestEvent[], items: DigestItem[],
  rowNumbers: Map<string, number>, starred: (event: DigestEvent) => boolean): TimelineFilter[] {
  const out: TimelineFilter[] = [{ key: 'all', label: '全部', count: events.length }];
  const peopleLimit: number = scope === TimelineScope.Today ? 5 : 4;
  let starN: number = 0;
  let itemsN: number = 0;
  let ideaN: number = 0;
  let meetN: number = 0;
  let mediaN: number = 0;
  const people: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < events.length; i++) {
    const e: DigestEvent = events[i];
    const media: boolean = e.scene === '媒体';
    if (starred(e)) {
      starN++;
    }
    if (hasEventCategory(e, items, rowNumbers, ['待办', '约定', '备忘'])) {
      itemsN++;
    }
    if ((!media || scope === TimelineScope.Diary) && hasEventCategory(e, items, rowNumbers, ['灵感'])) {
      ideaN++;
    }
    if (media) {
      mediaN++;
      continue;
    }
    if (e.scene === '会议') {
      meetN++;
    }
    for (let p = 0; p < e.people.length; p++) {
      const name: string = e.people[p].trim();
      if (name === '' || name === '我') {
        continue;
      }
      const old: number | undefined = people.get(name);
      people.set(name, old === undefined ? 1 : old + 1);
    }
  }
  if (starN > 0) {
    out.push({ key: 'star', label: '重点', count: starN });
  }
  if (itemsN > 0) {
    out.push({ key: 'items', label: '有待办', count: itemsN });
  }
  if (ideaN > 0) {
    out.push({ key: 'idea', label: '灵感', count: ideaN });
  }
  if (meetN > 0) {
    out.push({ key: 'meeting', label: '会议', count: meetN });
  }
  if (mediaN > 0) {
    out.push({ key: 'media', label: '媒体', count: mediaN });
  }
  const names: string[] = [];
  people.forEach((v: number, k: string) => {
    names.push(k);
  });
  names.sort((a: string, b: string): number => {
    const ca: number | undefined = people.get(a);
    const cb: number | undefined = people.get(b);
    return (cb === undefined ? 0 : cb) - (ca === undefined ? 0 : ca);
  });
  for (let i = 0; i < names.length && i < peopleLimit; i++) {
    const c: number | undefined = people.get(names[i]);
    out.push({ key: `p:${names[i]}`, label: names[i], count: c === undefined ? 0 : c });
  }
  return out;
}
