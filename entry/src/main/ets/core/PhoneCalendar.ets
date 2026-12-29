/**
 * 一键把待办加进手机日历（对齐原版 PhoneCalendar / CalendarLinks）。
 *
 * 原版思路照搬：不自己造日历，写进用户手机里"默认那个日历"；只加、只撤自己加的，
 * 不动用户已有的日程；待办编号 → 日程编号 存在本机，用来显示"已在日历"和撤销。
 *
 * 与原版的差异（鸿蒙侧能力限制）：原版能拉起日历 App 打开某条日程，鸿蒙的
 * calendarManager 只有数据接口，没有"打开某条日程"的公开入口，所以这里的"查看"
 * 做成在待办里显示已加的时间 + 可撤销，不跳外部 App。
 *
 * 强提醒兜底优先复用手动加入的日程，只管理本应用添加的到点提醒。
 * 没有对应日程时才使用独立的本地日历。两条路径共用写入队列。
 */
import { calendarManager } from '@kit.CalendarKit';
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { AtomicFile } from './AtomicFile';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { parseDueMs, hasClock, Reminders } from './Reminders';
import { MemoryStore, TodoItem } from './MemoryStore';

const FILE: string = 'calendar_links.json';
const STRONG_FILE: string = 'strong_calendar.json';
const STRONG_ACCOUNT: string = 'taosheng_todo_strong';
const STRONG_DISPLAY: string = '涛声待办';
/** 和 Reminders 一样，1 分钟内的强提醒不再排系统级，避免刚建就弹。 */
const MIN_STRONG_LEAD_MS: number = 60 * 1000;
/** 没写具体时间的待办，加进日历按全天；有时刻的按 30 分钟一个块的会议。 */
const BLOCK_MS: number = 30 * 60 * 1000;

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

interface Links {
  /** 待办 id -> 日程 id */
  events: Record<string, number>;
}

interface StrongLink {
  id: number;
  addedZero?: boolean;
  due: string;
  content: string;
  who: string;
}

interface StrongBook {
  /** 待办 id -> 强提醒日程 */
  events: Record<string, StrongLink>;
  /** 默认日历中的到点提醒，与独立日程分别记录，迁移中断后仍能清理旧项。 */
  inline: Record<string, StrongLink>;
}

interface StrongPlan {
  id: string;
  at: number;
  due: string;
  content: string;
  who: string;
}

/** 强提醒日历同步结果，UI 和自检据此判断兜底是否排上。 */
export interface StrongCalendarSync {
  active: boolean;
  wanted: number;
  linked: number;
  added: number;
  removed: number;
  permission: boolean;
  error: string;
}

function emptyStrongBook(): StrongBook {
  return { events: {}, inline: {} };
}

function resultOf(active: boolean): StrongCalendarSync {
  return { active: active, wanted: 0, linked: 0, added: 0, removed: 0, permission: false, error: '' };
}

function withoutKey<T>(source: Record<string, T>, key: string): Record<string, T> {
  const rest: Record<string, T> = {};
  for (const current of Object.keys(source)) {
    if (current !== key) rest[current] = source[current];
  }
  return rest;
}

export class PhoneCalendar {
  private static writes: Promise<void> = Promise.resolve();

  private static enqueue<T>(work: () => Promise<T>): Promise<T> {
    const next = PhoneCalendar.writes.then(work);
    PhoneCalendar.writes = next.then((): void => {}, (): void => {});
    return next;
  }

  /** 日历权限弹窗同一时刻只允许一个：同时加手机日历 + 强提醒兜底时不会并发弹两次/记两次 granted。 */
  private static permPending: Promise<boolean> | null = null;

  private static path(ctx: common.Context): string {
    return `${ctx.filesDir}/${FILE}`;
  }

  private static strongPath(ctx: common.Context): string {
    return `${ctx.filesDir}/${STRONG_FILE}`;
  }

  private static load(ctx: common.Context): Links {
    const raw = AtomicFile.readText(PhoneCalendar.path(ctx));
    const links: Links = raw ? JSON.parse(raw) as Links : { events: {} };
    if (!links.events || typeof links.events !== 'object' || Array.isArray(links.events)) {
      throw new Error('calendar_links_invalid');
    }
    return links;
  }

  private static save(ctx: common.Context, links: Links): void {
    AtomicFile.writeText(PhoneCalendar.path(ctx), JSON.stringify(links));
  }

  private static loadStrong(ctx: common.Context): StrongBook {
    const raw = AtomicFile.readText(PhoneCalendar.strongPath(ctx));
    const book: StrongBook = raw ? JSON.parse(raw) as StrongBook : emptyStrongBook();
    if (!book.events || typeof book.events !== 'object' || Array.isArray(book.events)) {
      throw new Error('calendar_book_invalid');
    }
    if (book.inline === undefined) book.inline = {};
    if (!book.inline || typeof book.inline !== 'object' || Array.isArray(book.inline)) {
      throw new Error('calendar_inline_invalid');
    }
    return book;
  }

  private static saveStrong(ctx: common.Context, book: StrongBook): void {
    AtomicFile.writeText(PhoneCalendar.strongPath(ctx), JSON.stringify(book));
  }

  /** 这条待办是否已经加过日历（返回日程 id，没加过返回 0）。 */
  static eventOf(ctx: common.Context, itemId: string): number {
    try {
      return PhoneCalendar.load(ctx).events[itemId] ?? 0;
    } catch (e) {
      log('calendar_links_error', String(e));
      return 0;
    }
  }

  /** 这条待办的强提醒兜底日程 id（没有返回 0）。 */
  static strongEventOf(ctx: common.Context, itemId: string): number {
    try {
      const book = PhoneCalendar.loadStrong(ctx);
      return book.inline[itemId]?.id ?? book.events[itemId]?.id ?? 0;
    } catch (e) {
      log('calendar_book_error', String(e));
      return 0;
    }
  }

  /** 当前是否已经拿到日历读写权限（不弹窗，用于后台同步判断）。 */
  static hasPerm(): boolean {
    try {
      const mgr: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const token: number = info.appInfo.accessTokenId;
      const read: boolean = mgr.checkAccessTokenSync(token, 'ohos.permission.READ_CALENDAR') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      const write: boolean = mgr.checkAccessTokenSync(token, 'ohos.permission.WRITE_CALENDAR') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      return read && write;
    } catch (e) {
      return false;
    }
  }

  /** 申请日历读写权限；已经授过就直接返回 true，不弹窗。 */
  static async ensurePerm(ctx: common.UIAbilityContext): Promise<boolean> {
    if (PhoneCalendar.hasPerm()) {
      return true;
    }
    if (PhoneCalendar.permPending !== null) {
      return PhoneCalendar.permPending;
    }
    const p: Promise<boolean> = PhoneCalendar.askPerm(ctx);
    PhoneCalendar.permPending = p;
    try {
      return await p;
    } finally {
      PhoneCalendar.permPending = null;
    }
  }

  private static async askPerm(ctx: common.UIAbilityContext): Promise<boolean> {
    const perms: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
    try {
      const mgr: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const res = await mgr.requestPermissionsFromUser(ctx, perms);
      let ok: boolean = true;
      for (let i = 0; i < res.authResults.length; i++) {
        if (res.authResults[i] !== 0) {
          ok = false;
        }
      }
      log('calendar_perm', ok ? 'granted' : 'denied');
      return ok;
    } catch (e) {
      const err = e as BusinessError;
      log('calendar_perm_error', `${err.code}:${err.message}`);
      return false;
    }
  }

  /** 把一条待办写进默认日历，成功返回日程 id（同时记下对应关系）。 */
  static async add(ctx: common.UIAbilityContext, itemId: string, content: string, due: string, who: string): Promise<number> {
    return PhoneCalendar.enqueue(async (): Promise<number> => {
      try {
        const links = PhoneCalendar.load(ctx);
        if (links.events[itemId]) return links.events[itemId];
        const id = await PhoneCalendar.addDefault(ctx, content, due, who);
        if (!id) return 0;
        links.events[itemId] = id;
        try {
          PhoneCalendar.save(ctx, links);
        } catch (e) {
          const cal = await calendarManager.getCalendarManager(ctx).getCalendar();
          await cal.deleteEvent(id);
          throw new Error(String(e));
        }
        if (PhoneCalendar.strongEventOf(ctx, itemId)) {
          await PhoneCalendar.syncStrongInner(ctx, false, Reminders.cooling(ctx));
        }
        return id;
      } catch (e) {
        log('calendar_add_error', String(e));
        return 0;
      }
    });
  }

  private static async addDefault(ctx: common.UIAbilityContext, content: string, due: string,
    who: string): Promise<number> {
    const at: number = parseDueMs(due);
    if (at === 0) {
      return 0;
    }
    if (!(await PhoneCalendar.ensurePerm(ctx))) {
      return 0;
    }
    const allDay: boolean = !hasClock(due);
    // 全天日程：开始取当天 0 点、结束取次日 0 点（系统按 24:00 处理）。
    const start: number = allDay ? new Date(new Date(at).getFullYear(), new Date(at).getMonth(),
      new Date(at).getDate(), 0, 0, 0).getTime() : at;
    const end: number = allDay ? start + 24 * 3600 * 1000 : at + BLOCK_MS;
    const cal = await calendarManager.getCalendarManager(ctx).getCalendar();
    return cal.addEvent({
      type: calendarManager.EventType.NORMAL, title: content,
      description: who ? '涛声待办（' + who + '）' : '涛声待办',
      startTime: start, endTime: end, isAllDay: allDay
    });
  }

  static remove(ctx: common.UIAbilityContext, itemId: string): Promise<boolean> {
    return PhoneCalendar.enqueue(async (): Promise<boolean> => {
      try {
        const links = PhoneCalendar.load(ctx);
        const id = links.events[itemId];
        // 先把仍需保留的提醒迁出。无法确认新提醒已登记时，不删除原日程。
        const book = PhoneCalendar.loadStrong(ctx);
        if (book.inline[itemId] || book.events[itemId]) {
          const result = await PhoneCalendar.syncStrongInner(ctx, false, Reminders.cooling(ctx), itemId);
          if (result.error || !result.permission) return false;
        }
        if (id) {
          const cal = await calendarManager.getCalendarManager(ctx).getCalendar();
          const found = await cal.getEvents(calendarManager.EventFilter.filterById([id]));
          if (found.some((e: calendarManager.Event) => e.id === id)) await cal.deleteEvent(id);
          links.events = withoutKey(links.events, itemId);
          PhoneCalendar.save(ctx, links);
        }
        return true;
      } catch (e) {
        log('calendar_delete_error', String(e));
        return false;
      }
    });
  }

  /** 找独立强提醒日历；没有返回 undefined（不创建）。 */
  private static async findStrongCalendar(mgr: calendarManager.CalendarManager): Promise<calendarManager.Calendar | undefined> {
    const all: calendarManager.Calendar[] = await mgr.getAllCalendars();
    for (let i = 0; i < all.length; i++) {
      try {
        const acc: calendarManager.CalendarAccount = all[i].getAccount();
        if (acc.name === STRONG_ACCOUNT && acc.type === calendarManager.CalendarType.LOCAL) {
          return all[i];
        }
      } catch (e) {
        // 单个账户信息异常不影响继续找其它日历。
      }
    }
    return undefined;
  }

  /** 取得或创建独立强提醒日历，并确保该日历打开提醒开关。 */
  private static async ensureStrongCalendar(mgr: calendarManager.CalendarManager): Promise<calendarManager.Calendar> {
    let cal: calendarManager.Calendar | undefined = await PhoneCalendar.findStrongCalendar(mgr);
    if (cal === undefined) {
      const account: calendarManager.CalendarAccount = {
        name: STRONG_ACCOUNT,
        type: calendarManager.CalendarType.LOCAL,
        displayName: STRONG_DISPLAY,
      };
      try {
        cal = await mgr.createCalendar(account);
        log('strong_calendar_created', cal.id);
      } catch (e) {
        const err = e as BusinessError;
        // 可能被并发/上次失败残留创建了：再查一次，找到就复用。
        cal = await PhoneCalendar.findStrongCalendar(mgr);
        if (cal === undefined) {
          log('strong_calendar_create_error', `${err.code}:${err.message}`);
          throw new Error(`strong_calendar_create_failed:${err.code}`);
        }
      }
    }
    const config: calendarManager.CalendarConfig = cal.getConfig();
    if (config.enableReminder !== true) {
      await cal.setConfig({ enableReminder: true, color: '#6a1b9a' });
      log('strong_calendar_config', `${cal.id}:reminder_on`);
    }
    return cal;
  }

  static syncStrong(ctx: common.UIAbilityContext, allowPrompt: boolean, active: boolean): Promise<StrongCalendarSync> {
    return PhoneCalendar.enqueue(() => PhoneCalendar.syncStrongInner(ctx, allowPrompt, active));
  }

  /** 在队列内读取最新待办。先预约替代提醒，再撤旧项，每次写系统日历后单独记账。 */
  private static async syncStrongInner(ctx: common.UIAbilityContext, allowPrompt: boolean,
    active: boolean, removing?: string): Promise<StrongCalendarSync> {
    const st = resultOf(active);
    try {
      const links = PhoneCalendar.load(ctx);
      const book = PhoneCalendar.loadStrong(ctx);
      const todos = MemoryStore.listTodos(ctx, false, true);
      const desired = PhoneCalendar.plans(todos, active, book);
      st.wanted = Object.keys(desired).length;
      st.permission = PhoneCalendar.hasPerm();
      if (!st.wanted && !Object.keys(book.events).length && !Object.keys(book.inline).length) return st;
      if (!st.permission) {
        if (!allowPrompt || !await PhoneCalendar.ensurePerm(ctx)) return st;
        st.permission = true;
      }
      const mgr = calendarManager.getCalendarManager(ctx);
      const inline = new Set<string>();
      const keys = Object.keys(links.events).filter((key: string) => !!desired[key] || !!book.inline[key]);
      const defaults = keys.length ? await mgr.getCalendar() : undefined;
      const events = new Map<number, calendarManager.Event>();
      if (defaults) {
        const ids = keys.map((k: string) => links.events[k]);
        const list = await defaults.getEvents(calendarManager.EventFilter.filterById(ids));
        for (const event of list) {
          if (event.id) events.set(event.id, event);
        }
        if (defaults.getConfig().enableReminder === true) {
          for (const key of keys) {
            const want = desired[key];
            const event = events.get(links.events[key]);
            if (key === removing || !want || !event || event.isAllDay || event.startTime !== want.at) continue;
            await PhoneCalendar.attach(ctx, defaults, book, want, event, st);
            inline.add(key);
            st.linked++;
          }
        }
      }
      await PhoneCalendar.syncLocal(ctx, mgr, book, desired, inline, st);
      for (const key of Object.keys(book.inline)) {
        if (inline.has(key)) continue;
        const old = book.inline[key];
        const event = events.get(old.id);
        if (defaults && old.id === links.events[key] && old.addedZero && event?.reminderTime?.includes(0)) {
          event.reminderTime = event.reminderTime.filter((m: number) => m !== 0);
          await defaults.updateEvent(event);
          st.removed++;
        }
        book.inline = withoutKey(book.inline, key);
        PhoneCalendar.saveStrong(ctx, book);
      }
    } catch (e) {
      st.error = String(e);
      log('strong_calendar_sync_error', st.error);
    }
    return st;
  }

  /** 原有到点提醒归用户所有。只撤回自己添加的 0 分钟，保留其他提醒。 */
  private static async attach(ctx: common.Context, cal: calendarManager.Calendar, book: StrongBook,
    want: StrongPlan, event: calendarManager.Event, st: StrongCalendarSync): Promise<void> {
    if (!event.id) throw new Error('calendar_missing_id');
    const old = book.inline[want.id];
    const reminders = event.reminderTime ?? [];
    const add = !reminders.includes(0);
    if (add) {
      event.reminderTime = reminders.concat(0);
      await cal.updateEvent(event);
    } else if (old?.id === event.id && old.due === want.due) {
      return;
    }
    book.inline[want.id] = { id: event.id, due: want.due, content: want.content, who: want.who,
      addedZero: add || (old?.id === event.id && old.addedZero === true) };
    try {
      PhoneCalendar.saveStrong(ctx, book);
    } catch (e) {
      if (add) {
        event.reminderTime = reminders;
        await cal.updateEvent(event);
      }
      throw new Error(String(e));
    }
    if (add) st.added++;
  }

  private static plans(todos: TodoItem[], active: boolean, book: StrongBook): Record<string, StrongPlan> {
    const now = Date.now();
    const desired: Record<string, StrongPlan> = {};
    if (active) {
      for (let i = 0; i < todos.length; i++) {
        const it: TodoItem = todos[i];
        if (it.done || !it.strong) {
          continue;
        }
        const due: string = it.due.trim();
        if (!hasClock(due)) {
          continue;
        }
        const at: number = parseDueMs(due);
        // 已排上的提醒进入最后一分钟时也要保留，避免临近到点被后台同步取消。
        if (at <= now || (at - now < MIN_STRONG_LEAD_MS && (book.inline[it.id] ?? book.events[it.id])?.due !== due)) {
          continue;
        }
        desired[it.id] = { id: it.id, at: at, due: due, content: it.content, who: it.who };
      }
    }
    return desired;
  }

  private static async syncLocal(ctx: common.Context, mgr: calendarManager.CalendarManager,
    book: StrongBook, desired: Record<string, StrongPlan>, inline: Set<string>, st: StrongCalendarSync): Promise<void> {
    const local = Object.keys(desired).filter((key: string) => !inline.has(key));
    const existing = Object.keys(book.events);
    if (!local.length && !existing.length) return;
    const cal = local.length ? await PhoneCalendar.ensureStrongCalendar(mgr) :
      await PhoneCalendar.findStrongCalendar(mgr);
    if (!cal) {
      book.events = {};
      PhoneCalendar.saveStrong(ctx, book);
      return;
    }
    const ids = existing.map((key: string) => book.events[key].id);
    const present = new Set<number>();
    if (ids.length) {
      const events = await cal.getEvents(calendarManager.EventFilter.filterById(ids));
      for (const ev of events) {
        if (ev.id) present.add(ev.id);
      }
    }
    for (const key of existing) {
      const old = book.events[key];
      if (desired[key] && !inline.has(key) && present.has(old.id)) continue;
      if (present.has(old.id)) {
        await cal.deleteEvent(old.id);
        st.removed++;
      }
      book.events = withoutKey(book.events, key);
      PhoneCalendar.saveStrong(ctx, book);
    }
    for (const key of local) {
      const want = desired[key];
      const old = book.events[key];
      if (old && old.due === want.due && old.content === want.content && old.who === want.who) {
        st.linked++;
        continue;
      }
      const event: calendarManager.Event = {
        type: calendarManager.EventType.NORMAL, title: want.content,
        description: want.who ? '涛声强提醒（' + want.who + '）' : '涛声强提醒',
        startTime: want.at, endTime: want.at + BLOCK_MS, isAllDay: false, reminderTime: [0]
      };
      let id: number;
      if (old) {
        id = old.id;
        event.id = id;
        await cal.updateEvent(event);
      } else {
        id = await cal.addEvent(event);
        st.added++;
      }
      book.events[key] = { id, due: want.due, content: want.content, who: want.who };
      try {
        PhoneCalendar.saveStrong(ctx, book);
      } catch (e) {
        if (!old) await cal.deleteEvent(id);
        throw new Error(String(e));
      }
      st.linked++;
    }
  }
}
