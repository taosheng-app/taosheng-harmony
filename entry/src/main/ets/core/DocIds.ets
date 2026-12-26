/**
 * 文档编号登记表：E（事件）/ I（条目）/ L（原话）对齐原版数据库自增编号。
 *
 * 为什么不用哈希：哈希位数长、每次重新整理事件边界一变就换号，外脑与历史链接都对不上。
 * 这里把首次分配的编号落盘到 files/doc_ids.json，后续重复生成文档只查表，号不变。
 * 首次运行从 rawfile/doc_ids_seed.json 继承已有历史编号（旧版每日文档里的事件锚点），
 * 新事件从历史最大号之后继续递增；旧版导入的 oi_数字 / o_数字 直接沿用原号。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

interface DocIdState {
  nextEvent: number;
  nextItem: number;
  nextLine: number;
  events: Record<string, number>;
  items: Record<string, number>;
  lines: Record<string, number>;
  legacyEvents?: Record<string, string[]>;
}

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function clock(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export class DocIds {
  private static loadedRoot: string = '';
  private static state: DocIdState = DocIds.fresh();

  private static fresh(): DocIdState {
    return {
      nextEvent: 4643,
      nextItem: 1106,
      nextLine: 101351,
      events: {},
      items: {},
      lines: {},
      legacyEvents: {},
    };
  }

  private static normalize(raw: DocIdState | undefined): DocIdState {
    const d: DocIdState = DocIds.fresh();
    if (raw === undefined || raw === null) {
      return d;
    }
    if (raw.nextEvent > 0) {
      d.nextEvent = raw.nextEvent;
    }
    if (raw.nextItem > 0) {
      d.nextItem = raw.nextItem;
    }
    if (raw.nextLine > 0) {
      d.nextLine = raw.nextLine;
    }
    if (raw.events !== undefined && raw.events !== null) {
      d.events = raw.events;
    }
    if (raw.items !== undefined && raw.items !== null) {
      d.items = raw.items;
    }
    if (raw.lines !== undefined && raw.lines !== null) {
      d.lines = raw.lines;
    }
    if (raw.legacyEvents !== undefined && raw.legacyEvents !== null) {
      d.legacyEvents = raw.legacyEvents;
    }
    return d;
  }

  private static readText(path: string): string {
    let fd: number = -1;
    try {
      if (!fileIo.accessSync(path)) {
        return '';
      }
      fd = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY).fd;
      const st = fileIo.statSync(path);
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      const n: number = fileIo.readSync(fd, buf);
      return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf.slice(0, n)));
    } catch (e) {
      log('doc_ids_read_error', `${e}`);
      return '';
    } finally {
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd);
        } catch (e) {
        }
      }
    }
  }

  private static path(ctx: common.Context): string {
    return `${ctx.filesDir}/doc_ids.json`;
  }

  private static save(): void {
    const root: string = DocIds.loadedRoot;
    if (root === '') {
      return;
    }
    const fn: string = `${root}/doc_ids.json`;
    let fd: number = -1;
    try {
      fd = fileIo.openSync(fn, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE).fd;
      fileIo.writeSync(fd, JSON.stringify(DocIds.state));
    } catch (e) {
      log('doc_ids_save_error', `${e}`);
    } finally {
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd);
        } catch (e) {
        }
      }
    }
  }

  static ensure(ctx: common.Context): void {
    const root: string = ctx.filesDir;
    if (DocIds.loadedRoot === root) {
      return;
    }
    let st: DocIdState = DocIds.fresh();
    let found: boolean = false;
    const saved: string = DocIds.readText(`${root}/doc_ids.json`);
    if (saved !== '') {
      try {
        st = DocIds.normalize(JSON.parse(saved) as DocIdState);
        found = true;
      } catch (e) {
        log('doc_ids_parse_error', `${e}`);
      }
    }
    if (!found) {
      try {
        const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync('doc_ids_seed.json');
        const seedText: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
        st = DocIds.normalize(JSON.parse(seedText) as DocIdState);
        found = true;
      } catch (e) {
        log('doc_ids_seed_error', `${e}`);
      }
    }
    DocIds.state = st;
    DocIds.loadedRoot = root;
    if (found && saved === '') {
      DocIds.save();
      log('doc_ids_seeded', `nextE=${st.nextEvent},nextI=${st.nextItem},nextL=${st.nextLine}`);
    }
  }

  private static legacyMatch(day: string, title: string, startMs: number, endMs: number): number {
    const legacy: Record<string, string[]> | undefined = DocIds.state.legacyEvents;
    if (legacy === undefined || startMs <= 0) {
      return 0;
    }
    const rows: string[] | undefined = legacy[day];
    if (rows === undefined) {
      return 0;
    }
    const sc: string = clock(startMs);
    const ec: string = endMs > startMs ? clock(endMs) : sc;
    let bestId: number = 0;
    let bestScore: number = -1;
    for (let i = 0; i < rows.length; i++) {
      const p: string[] = rows[i].split('|');
      if (p.length < 4) {
        continue;
      }
      let score: number = 0;
      if (p[0] === sc) {
        score += 2;
      }
      if (p[1] === ec || (p[1] === p[0] && ec === sc)) {
        score += 2;
      }
      if (score < 4) {
        continue;
      }
      const lt: string = p[3];
      if (title !== '') {
        if (lt === title) {
          score += 5;
        } else if (lt.startsWith(title) || title.startsWith(lt)) {
          score += 3;
        } else if (lt.indexOf(title) >= 0 || title.indexOf(lt) >= 0) {
          score += 1;
        }
      }
      const id: number = Number.parseInt(p[2], 10);
      if (!Number.isNaN(id) && id > 0 && score > bestScore) {
        bestScore = score;
        bestId = id;
      }
    }
    return bestId;
  }

  /** 事件号：旧版已有文档用历史锚点；其余首次分配后固定。 */
  static eventNo(day: string, from: number, to: number, title: string = '',
    startMs: number = 0, endMs: number = 0): number {
    const key: string = `${day}|${from}|${to}`;
    const hit: number | undefined = DocIds.state.events[key];
    if (hit !== undefined && hit > 0) {
      return hit;
    }
    let n: number = DocIds.legacyMatch(day, title, startMs, endMs);
    if (n <= 0) {
      n = DocIds.state.nextEvent;
      DocIds.state.nextEvent = n + 1;
    }
    DocIds.state.events[key] = n;
    DocIds.save();
    return n;
  }

  static itemNo(id: string): number {
    if (id.startsWith('oi_')) {
      const orig: number = Number.parseInt(id.substring(3), 10);
      if (!Number.isNaN(orig) && orig > 0) {
        return orig;
      }
    }
    const hit: number | undefined = DocIds.state.items[id];
    if (hit !== undefined && hit > 0) {
      return hit;
    }
    const n: number = DocIds.state.nextItem;
    DocIds.state.nextItem = n + 1;
    DocIds.state.items[id] = n;
    DocIds.save();
    return n;
  }

  static lineNo(id: string): number {
    if (id.startsWith('o_')) {
      const orig: number = Number.parseInt(id.substring(2), 10);
      if (!Number.isNaN(orig) && orig > 0) {
        return orig;
      }
    }
    const hit: number | undefined = DocIds.state.lines[id];
    if (hit !== undefined && hit > 0) {
      return hit;
    }
    const n: number = DocIds.state.nextLine;
    DocIds.state.nextLine = n + 1;
    DocIds.state.lines[id] = n;
    DocIds.save();
    return n;
  }
}