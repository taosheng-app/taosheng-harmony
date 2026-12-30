import { DigestEvent, DigestItem } from '../../core/Digest';

export interface TimelineFilter {
  key: string;
  label: string;
  count: number;
}

export interface TimelineGroup {
  part: string;
  events: DigestEvent[];
}

export interface CategoryCount {
  category: string;
  count: number;
}

export function categoryColor(cat: string): string {
  if (cat === '约定') {
    return '#2E9C93';
  }
  if (cat === '备忘') {
    return '#4F86C6';
  }
  if (cat === '灵感') {
    return '#7E68C2';
  }
  if (cat === '关键信息') {
    return '#CC5E82';
  }
  if (cat === '决定') {
    return '#34A853';
  }
  if (cat === '待办') {
    return '#F07B2E';
  }
  if (cat === '寻物') {
    return '#3A8FB7';
  }
  return '#A9803C';
}

export function categoryBackground(cat: string): string {
  return `#24${categoryColor(cat).substring(1)}`;
}

/** 原版 partOfDay：0–5 凌晨、6–11 上午、12–17 下午、18–23 晚上。 */
export function partOfDay(ms: number): string {
  if (ms <= 0) {
    return '未标时间';
  }
  return partForHour(new Date(ms).getHours());
}

/** 只按小时取时段（节奏小时柱点击跳转用：原版 h:30 落在同一分界）。 */
export function partForHour(h: number): string {
  if (h < 6) {
    return '凌晨';
  }
  if (h < 12) {
    return '上午';
  }
  if (h < 18) {
    return '下午';
  }
  return '晚上';
}

export function eventSummary(e: DigestEvent): string {
  if (e.summary !== undefined && e.summary.trim() !== '') {
    return e.summary.trim();
  }
  if (e.points !== undefined && e.points.length > 0) {
    return e.points.join('；');
  }
  return '';
}

// 保留传入顺序。首页沿用既有顺序，记忆页在调用前按用户偏好排序并补齐时间。
export function groupEvents(events: DigestEvent[], start: (event: DigestEvent) => number): TimelineGroup[] {
  const groups: TimelineGroup[] = [];
  for (let i = 0; i < events.length; i++) {
    const event: DigestEvent = events[i];
    const part: string = partOfDay(start(event));
    const group = groups.find((item: TimelineGroup): boolean => item.part === part);
    if (group !== undefined) {
      group.events.push(event);
    } else {
      groups.push({ part: part, events: [event] });
    }
  }
  return groups;
}

interface RowCategory {
  row: number;
  order: number;
  category: string;
}

/** 以原话行号定位当天提取，沿用已有起止行语义。类别按提取首次出现的顺序展示。 */
export class TimelineCategories {
  private entries: RowCategory[] = [];

  constructor(items: DigestItem[], rowNumbers: Map<string, number>) {
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (!item.rowId) continue;
      this.entries.push({ row: rowNumbers.get(item.rowId) ?? -1, order: i, category: item.category });
    }
    this.entries.sort((a: RowCategory, b: RowCategory) => a.row - b.row);
  }

  private first(row: number): number {
    let low = 0;
    let high = this.entries.length;
    while (low < high) {
      const mid = (low + high) >>> 1;
      if (this.entries[mid].row < row) low = mid + 1;
      else high = mid;
    }
    return low;
  }

  has(event: DigestEvent, categories: string[]): boolean {
    for (let i = this.first(event.from); i < this.entries.length && this.entries[i].row <= event.to; i++) {
      if (categories.includes(this.entries[i].category)) return true;
    }
    return false;
  }

  counts(event: DigestEvent): CategoryCount[] {
    const selected: RowCategory[] = [];
    for (let i = this.first(event.from); i < this.entries.length && this.entries[i].row <= event.to; i++) {
      selected.push(this.entries[i]);
    }
    selected.sort((a: RowCategory, b: RowCategory) => a.order - b.order);
    const out: CategoryCount[] = [];
    for (const item of selected) {
      const cat = item.category !== '' ? item.category : '其他';
      const match = out.find((c: CategoryCount): boolean => c.category === cat);
      if (match) match.count++;
      else out.push({ category: cat, count: 1 });
    }
    return out;
  }
}
