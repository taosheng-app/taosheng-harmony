// Original conversion logic by JollyX. Keep the records and their references together.
import { RowStore } from './VolumeRows';
import { Values } from './VolumeSchema';
import { RestoreImports } from './RestoreImports';
import { Slicer } from '../Coop';
import { pad2, dayKey, normalDay, rec, txt, boolOf, intOf, strArr, writeNative } from './RestoreValues';

export interface RestoredLinks {
  events: Map<string, Values>;
  lines: Map<string, Values>;
  positions: Map<string, Values>;
}

export interface RestoredCounts {
  days: number;
  transcripts: number;
  events: number;
  items: number;
  todoState: boolean;
  diary: number;
}

export async function restoreMemories(outDir: string, out: RestoredCounts, store: RowStore,
  peopleName: Map<string, string>): Promise<RestoredLinks> {
  const imports = new RestoreImports(store);
  const slicer = new Slicer();
  // ── 1. 原话 transcript_lines → transcripts/<day>.jsonl ─────────────
  const evRows: Record<string, Object>[] = store.list('memory_events');
  const evById: Map<string, Record<string, Object>> = new Map<string, Record<string, Object>>();
  for (const event of evRows) {
    if (!boolOf(event['deleted'])) evById.set(txt(event['id']), event);
  }
  const trRows: Record<string, Object>[] = store.list('transcript_lines');
  const linesByDay: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
  for (let i = 0; i < trRows.length; i++) {
    const r: Record<string, Object> = trRows[i];
    const day: string = dayKey(intOf(r['startAt']));
    let arr: Record<string, Object>[] | undefined = linesByDay.get(day);
    if (arr === undefined) {
      arr = [];
      linesByDay.set(day, arr);
    }
    arr.push(r);
  }
  const lineRefById: Map<string, Record<string, Object>> = new Map<string, Record<string, Object>>();
  const daySortedRows: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
  const dayList: string[] = [];
  const eventRanges = new Map<string, Record<string, Object>>();
  linesByDay.forEach((_arr: Values[], day: string) => dayList.push(day));
  for (const day of dayList) {
    const arr = linesByDay.get(day) as Values[];
    arr.sort((a: Record<string, Object>, b: Record<string, Object>) => {
      const d: number = intOf(a['startAt']) - intOf(b['startAt']);
      return d !== 0 ? d : intOf(a['id']) - intOf(b['id']);
    });
    daySortedRows.set(day, arr);
    const outLines: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const r: Record<string, Object> = arr[i];
      const id: string = `o_${txt(r['id'])}`;
      const startAt: number = intOf(r['startAt']);
      const endAt: number = intOf(r['endAt']);
      const personId: string = txt(r['speakerPersonId']);
      const spkName: string = txt(r['speakerName']) !== '' ? txt(r['speakerName']) : (peopleName.get(personId) ?? '');
      let speaker: number = 0;
      const tag: string = txt(r['speakerTag']);
      const sm: RegExpMatchArray | null = tag.match(/(\d+)/);
      if (sm !== null) {
        speaker = intOf(sm[1]);
      }
      const row: Record<string, Object> = {};
      row['id'] = id;
      row['day'] = day;
      row['startMs'] = startAt;
      row['durMs'] = Math.max(0, endAt - startAt);
      row['text'] = txt(r['text']);
      if (typeof r['originalText'] === 'string') row['originalText'] = r['originalText'];
      if (r['speakerPersonId'] !== null && r['speakerPersonId'] !== undefined && peopleName.has(personId)) {
        row['sourcePerson'] = true;
      }
      row['sourceEventId'] = intOf(r['eventId']);
      if (r['digestedAt']) row['digestedAt'] = intOf(r['digestedAt']);
      row['speaker'] = speaker;
      row['spkName'] = spkName;
      row['spkScore'] = r['speakerScore'] !== undefined && r['speakerScore'] !== null ? intOf(r['speakerScore']) : 0;
      row['spkTag'] = tag;
      row['spkProfile'] = '';
      row['at'] = startAt;
      row['model'] = '';
      row['segments'] = '[]';
      if (boolOf(r['speakerManual'])) {
        row['spkManual'] = true;
      }
      if (boolOf(r['textEditedAt'] !== undefined && r['textEditedAt'] !== null && r['textEditedAt'] !== 0)) {
        row['textManual'] = true;
        row['textEditedAt'] = intOf(r['textEditedAt']);
      }
      imports.attach(row, r);
      const eventId = txt(r['eventId']);
      if (eventId) {
        const origin = evById.get(eventId);
        if (origin) row['sourceEventDay'] = dayKey(intOf(origin['startAt']));
        const key = day + ':' + eventId;
        const range = eventRanges.get(key);
        if (range) range['to'] = i + 1;
        else eventRanges.set(key, { 'from': i + 1, 'to': i + 1 });
      }
      outLines.push(JSON.stringify(row));
      if (i % 100 === 0) await slicer.step();
      const ref: Record<string, Object> = {};
      ref['day'] = day;
      ref['idx'] = i + 1;
      ref['id'] = row['id'];
      lineRefById.set(txt(r['id']), ref);
    }
    writeNative(outDir, `transcripts/${day}.jsonl`, outLines.join('\n') + '\n');
    out.transcripts += arr.length;
  }
  await imports.write(outDir, lineRefById);

  // ── 2. 事件 memory_events → digest/<day>.json ──────────────────────
  const eventsByDay: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
  for (let i = 0; i < evRows.length; i++) {
    const r: Record<string, Object> = evRows[i];
    if (boolOf(r['deleted'])) {
      continue;
    }
    const day: string = dayKey(intOf(r['startAt']));
    let arr: Record<string, Object>[] | undefined = eventsByDay.get(day);
    if (arr === undefined) {
      arr = [];
      eventsByDay.set(day, arr);
      if (!linesByDay.has(day)) dayList.push(day);
    }
    arr.push(r);
  }

  dayList.sort();
  out.days = dayList.length;
  const dayOfEvent = new Map<string, Record<string, Object>>();
  const topicByEvent = new Map<string, number>();
  for (const topic of store.list('topics')) {
    if (topic['eventId']) topicByEvent.set(txt(topic['eventId']), intOf(topic['id']));
  }
  const manual: Values[] = [];
  const merged = new Map<string, string[]>();
  const ordered: Values[] = [];
  const archived = new Map<string, Record<string, Object>>();

  // 条目 memory_items
  const itemRows: Record<string, Object>[] = store.list('memory_items');
  const itemsByEvent: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
  const allItemsOut: Record<string, Object>[] = [];
  const todoState: Record<string, Object> = {};
  const doneIds: string[] = [];
  const hiddenIds: string[] = [];
  const acceptedIds: string[] = [];
  const ignoredIds: string[] = [];
  const strongIds: string[] = [];
  const doneAtMap: Record<string, string> = {};
  const doneHintMap: Record<string, string> = {};
  for (let i = 0; i < itemRows.length; i++) {
    const r: Record<string, Object> = itemRows[i];
    if (boolOf(r['deleted'])) {
      continue;
    }
    const eid: string = txt(r['eventId']);
    const ev: Record<string, Object> | undefined = evById.get(eid);
    const day: string = ev !== undefined ? dayKey(intOf(ev['startAt'])) : dayKey(intOf(r['createdAt']));
    const itemId: string = `oi_${txt(r['id'])}`;
    const content: string = txt(r['content']);
    const category: string = txt(r['category']) !== '' ? txt(r['category']) : txt(r['kind'], 'todo');
    const kind: string = txt(r['kind'], 'todo');
    const dueText = txt(r['dueText']);
    let due = dueText;
    const dueAt = intOf(r['dueAt']);
    if (dueAt > 0) {
      const time = new Date(dueAt);
      due = dayKey(dueAt) + ' ' + pad2(time.getHours()) + ':' + pad2(time.getMinutes());
    }
    const who: string = txt(r['who']);
    const lineIdNum: number = intOf(r['lineId']);
    const rowId = txt(lineRefById.get(txt(lineIdNum))?.['id']);
    const dItem: Record<string, Object> = {};
    dItem['category'] = category;
    dItem['kind'] = kind;
    dItem['content'] = content;
    dItem['due'] = due;
    dItem['who'] = who;
    if (rowId !== '') {
      dItem['rowId'] = rowId;
    }
    let evArr: Record<string, Object>[] | undefined = itemsByEvent.get(eid);
    if (evArr === undefined) {
      evArr = [];
      itemsByEvent.set(eid, evArr);
    }
    evArr.push(dItem);
    const stored: Record<string, Object> = {};
    stored['id'] = itemId;
    if (ev) stored['sourceEventId'] = intOf(ev['id']);
    stored['day'] = day;
    stored['category'] = category;
    stored['kind'] = kind;
    stored['content'] = content;
    stored['due'] = due;
    const doneAt = intOf(r['doneAt']);
    const timing: Record<string, Object> = {
      'display': due, 'text': dueText, 'at': dueAt, 'status': txt(r['status']),
      'statusAt': intOf(r['statusChangedAt']), 'doneAt': doneAt, 'doneDay': doneAt > 0 ? dayKey(doneAt) : '',
      'noMerge': boolOf(r['noMerge']), 'uncertain': boolOf(r['attributionUncertain'])
    };
    stored['timing'] = timing;
    stored['who'] = who;
    stored['createdAt'] = intOf(r['createdAt']);
    if (rowId !== '') {
      stored['rowId'] = rowId;
    }
    const origin = txt(r['origin']);
    if (origin === 'typed' || origin === 'voice') {
      stored['origin'] = origin;
      stored['sourceText'] = txt(r['sourceText']);
      manual.push(stored);
    } else {
      allItemsOut.push(stored);
    }
    archived.set(itemId, stored);
    if (r['sortOrder'] !== undefined && r['sortOrder'] !== null) ordered.push(r);
    if (intOf(r['mergedInto']) > 0) {
      const parent = 'oi_' + r['mergedInto'];
      const other = merged.get(parent) ?? [];
      other.push(itemId);
      merged.set(parent, other);
    }
    out.items++;

    const status: string = txt(r['status'], 'Pending');
    if (status === 'Done') {
      doneIds.push(itemId);
      acceptedIds.push(itemId);
      const da: number = intOf(r['doneAt']);
      if (da > 0) {
        doneAtMap[itemId] = dayKey(da);
      }
      const hintLine: number = intOf(r['doneHintLineId']);
      if (hintLine > 0) {
        const ref: Record<string, Object> | undefined = lineRefById.get(txt(hintLine));
        if (ref !== undefined) {
          doneHintMap[itemId] = `line:${txt(ref['day'])}:${txt(ref['idx'])}`;
        }
      }
    } else if (status === 'Ignored') {
      ignoredIds.push(itemId);
      hiddenIds.push(itemId);
    } else if (status === 'Accepted') {
      acceptedIds.push(itemId);
    }
    if (boolOf(r['strongReminder'])) {
      strongIds.push(itemId);
    }
  }

  for (let d = 0; d < dayList.length; d++) {
    const day: string = dayList[d];
    const evs: Record<string, Object>[] | undefined = eventsByDay.get(day);
    const dayRows: Record<string, Object>[] = daySortedRows.get(day) ?? [];
    const outEvents: Record<string, Object>[] = [];
    if (evs !== undefined) {
      evs.sort((a: Record<string, Object>, b: Record<string, Object>) => intOf(a['startAt']) - intOf(b['startAt']));
      for (let i = 0; i < evs.length; i++) {
        const r: Record<string, Object> = evs[i];
        const startAt: number = intOf(r['startAt']);
        const endAt: number = intOf(r['endAt']);
        // Prefer explicit transcript ownership, especially when a file import
        // and live recording happened at the same time. Older exports may omit it.
        const range = eventRanges.get(day + ':' + r['id']);
        let from = intOf(range?.['from']);
        let to = intOf(range?.['to']);
        if (!from) {
          for (let k = 0; k < dayRows.length; k++) {
            const s = intOf(dayRows[k]['startAt']);
            if (s > endAt) break;
            if (s >= startAt && !dayRows[k]['eventId']) {
              if (!from) from = k + 1;
              to = k + 1;
            }
          }
        }
        if (from === 0) from = 1;
        to = Math.max(from, to);
        dayOfEvent.set(txt(r['id']), { 'day': day, 'idx': i + 1, 'from': from, 'to': to });
        const topicId = topicByEvent.get(txt(r['id']));
        const evOut: Record<string, Object> = {};
        if (topicId) evOut['topicId'] = topicId;
        if (r['transcriptEditedAt']) evOut['transcriptEditedAt'] = r['transcriptEditedAt'];
        if (r['peopleEditsJson']) evOut['peopleEdits'] = JSON.parse(txt(r['peopleEditsJson'])) as Object;
        evOut['sourceEventId'] = intOf(r['id']);
        evOut['important'] = boolOf(r['important']);
        evOut['createdAt'] = intOf(r['createdAt']);
        evOut['model'] = txt(r['model']);
        if (r['emotion']) evOut['emotion'] = r['emotion'];
        if (typeof r['intensity'] === 'number') evOut['intensity'] = r['intensity'];
        if (r['strategy']) evOut['strategy'] = r['strategy'];
        evOut['from'] = from;
        evOut['to'] = Math.max(from, to);
        evOut['scene'] = txt(r['scene']);
        evOut['title'] = txt(r['title']);
        evOut['summary'] = txt(r['summary']);
        evOut['points'] = strArr(r['pointsJson']);
        evOut['people'] = strArr(r['peopleJson']);
        const place: string = txt(r['place']);
        if (place !== '') {
          evOut['place'] = place;
        }
        evOut['startMs'] = startAt;
        evOut['endMs'] = endAt;
        if (boolOf(r['starred'])) {
          evOut['starred'] = true;
          evOut['starredAt'] = intOf(r['starredAt']);
        }
        const editedAt: number = intOf(r['editedAt']);
        if (editedAt > 0) {
          evOut['editedAt'] = editedAt;
          evOut['origTitle'] = txt(r['originalTitle']);
          evOut['origSummary'] = txt(r['originalSummary']);
          evOut['origPoints'] = strArr(r['originalPointsJson']);
        }
        outEvents.push(evOut);
      }
    }
    // 按 event 找 items（需按 day 分桶）
    const outItemsPerDay: Record<string, Object>[] = [];
    const evIdsForDay: string[] = [];
    if (evs !== undefined) {
      for (let i = 0; i < evs.length; i++) {
        evIdsForDay.push(txt(evs[i]['id']));
      }
    }
    for (let i = 0; i < evIdsForDay.length; i++) {
      const arr: Record<string, Object>[] | undefined = itemsByEvent.get(evIdsForDay[i]);
      if (arr !== undefined) {
        for (let k = 0; k < arr.length; k++) {
          outItemsPerDay.push(arr[k]);
        }
      }
    }
    const digest: Record<string, Object> = {};
    digest['events'] = outEvents;
    digest['items'] = outItemsPerDay;
    digest['doneIds'] = [];
    writeNative(outDir, `digest/${day}.json`, JSON.stringify(digest));
    out.events += outEvents.length;
    await slicer.step();
  }
  // items.json / todos_state.json / stars.json
  // 与 MemoryStore.saveItems 的原生格式保持一致：顶层就是 StoredItem[]（不再包 {items:[]}）。
  writeNative(outDir, 'items.json', JSON.stringify(allItemsOut));
  todoState['done'] = doneIds;
  todoState['hidden'] = hiddenIds;
  todoState['manual'] = manual;
  todoState['accepted'] = acceptedIds;
  todoState['ignored'] = ignoredIds;
  todoState['edited'] = [];
  todoState['strong'] = strongIds;
  todoState['doneAt'] = doneAtMap;
  todoState['doneHints'] = doneHintMap;
  const mergedMap: Record<string, Object> = {};
  merged.forEach((ids: string[], parent: string) => {
    const original = archived.get(parent);
    if (!original) return;
    ids.forEach((id: string) => hiddenIds.push(id));
    const record: Record<string, Object> = { 'ids': ids, 'content': original['content'], 'due': original['due'],
      'who': original['who'], 'at': original['createdAt'] };
    mergedMap[parent] = record;
  });
  todoState['merged'] = mergedMap;
  ordered.sort((a: Values, b: Values) => intOf(a['sortOrder']) - intOf(b['sortOrder']));
  todoState['order'] = ordered.map((item: Values) => 'oi_' + item['id']);
  todoState['seeded'] = true;
  writeNative(outDir, 'todos_state.json', JSON.stringify(todoState));
  out.todoState = true;

  // 星标事件单独落 stars.json
  const stars: Record<string, Object>[] = [];
  for (let i = 0; i < evRows.length; i++) {
    const r: Record<string, Object> = evRows[i];
    if (boolOf(r['deleted']) || !boolOf(r['starred'])) {
      continue;
    }
    const ref: Record<string, Object> | undefined = dayOfEvent.get(txt(r['id']));
    if (ref === undefined) {
      continue;
    }
    const star: Record<string, Object> = {};
    star['day'] = ref['day'];
    star['from'] = ref['from'];
    star['to'] = ref['to'];
    star['title'] = txt(r['title']);
    star['at'] = intOf(r['starredAt']);
    stars.push(star);
  }
  writeNative(outDir, 'stars.json', JSON.stringify(stars));

  // ── 6. 日记 reviews(type=daily) ───────────────────────────────────
  const revRows: Record<string, Object>[] = store.list('reviews');
  for (let i = 0; i < revRows.length; i++) {
    const r: Record<string, Object> = revRows[i];
    if (txt(r['type'], 'daily') !== 'daily') {
      continue;
    }
    const day: string = normalDay(r['startDate']);
    if (day === '') {
      continue;
    }
    const outSections: Record<string, Object>[] = [];
    let rawSec: Object | undefined = r['sectionsJson'];
    if (rawSec !== undefined && rawSec !== null) {
      try {
        const arr: Object[] = typeof rawSec === 'string' ? JSON.parse(rawSec as string) as Object[] : rawSec as Object[];
        if (Array.isArray(arr)) {
          for (let k = 0; k < arr.length; k++) {
            const src: Record<string, Object> = rec(arr[k]);
            const sec: Record<string, Object> = {};
            sec['title'] = txt(src['title']);
            const linesIn: string[] = strArr(src['lines']);
            const ids = Array.isArray(src['eventIds']) ? src['eventIds'] as Object[] : [];
            const linesOut: Record<string, Object>[] = [];
            for (let q = 0; q < linesIn.length; q++) {
              const ln: Record<string, Object> = {};
              ln['text'] = linesIn[q];
              const ref = dayOfEvent.get(txt(ids[q]));
              ln['eventId'] = ref ? ref['idx'] : 0;
              if (ref) {
                ln['eventDay'] = ref['day'];
                ln['eventFrom'] = ref['from'];
              }
              linesOut.push(ln);
            }
            sec['lines'] = linesOut;
            outSections.push(sec);
          }
        }
      } catch (e) {
        // sectionsJson 解析失败就保留空段落
      }
    }
    const doc: Record<string, Object> = {};
    doc['day'] = day;
    doc['at'] = intOf(r['generatedAt']);
    doc['ok'] = true;
    doc['brief'] = txt(r['brief']);
    doc['sections'] = outSections;
    doc['promptStamp'] = '';
    doc['model'] = txt(r['model']);
    doc['err'] = '';
    writeNative(outDir, `diary/${day}.json`, JSON.stringify(doc));
    out.diary++;
  }

  return { events: evById, lines: lineRefById, positions: dayOfEvent };
}
