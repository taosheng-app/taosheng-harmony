import type { StoredItem, TodoState } from './MemoryStore';

export interface DuplicatePlan {
  groups: number;
  ids: string[];
}

/** 同一日同一原话只留优先级最高的一项。同分保留最早入库项。 */
export function planDuplicates(all: StoredItem[], state: TodoState): DuplicatePlan {
  const ignored = new Set<string>(state.ignored);
  const hidden = new Set<string>(state.hidden);
  const accepted = new Set<string>(state.accepted);
  const done = new Set<string>(state.done);
  const groups = new Map<string, StoredItem[]>();
  for (const it of all) {
    if (!it.rowId || ignored.has(it.id) || hidden.has(it.id)) continue;
    if (it.category !== '待办' && it.category !== '约定' && it.category !== '备忘' && it.kind !== '我要做') continue;
    const key = it.day + '#' + it.rowId;
    const list = groups.get(key);
    if (list) list.push(it);
    else groups.set(key, [it]);
  }
  const score = (it: StoredItem): number => {
    const complete = done.has(it.id);
    return (accepted.has(it.id) ? (complete ? 1000 : 500) : (complete ? 300 : 0)) + (it.due !== '' ? 50 : 0);
  };
  const plan: DuplicatePlan = { groups: 0, ids: [] };
  groups.forEach((list: StoredItem[]) => {
    if (list.length < 2) return;
    plan.groups++;
    let main = list[0];
    for (const item of list) {
      if (score(item) > score(main)) main = item;
    }
    for (const item of list) {
      if (item === main || ignored.has(item.id)) continue;
      ignored.add(item.id);
      plan.ids.push(item.id);
    }
  });
  return plan;
}
